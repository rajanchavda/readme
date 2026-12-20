using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Readme.Core.Storage;

namespace Readme.Core.Updates;

/// <summary>
/// A release number such as <c>1.1</c> or <c>v1.2.3</c>, compared number by number, so 1.10 comes after
/// 1.9 (AppVersion.swift). Missing places count as zero: 1.1 and 1.1.0 are the same.
/// </summary>
public sealed class AppVersion : IComparable<AppVersion>, IEquatable<AppVersion>
{
    readonly int[] _parts;

    AppVersion(int[] parts) => _parts = parts;

    public static AppVersion? Parse(string? text)
    {
        if (string.IsNullOrEmpty(text)) return null;
        var digits = text.StartsWith('v') ? text[1..] : text;
        var pieces = digits.Split('.');
        var parts = new int[pieces.Length];
        for (var i = 0; i < pieces.Length; i++)
        {
            if (pieces[i].Length == 0 || !pieces[i].All(char.IsAsciiDigit) || !int.TryParse(pieces[i], NumberStyles.None, CultureInfo.InvariantCulture, out parts[i]))
                return null;
        }
        return new AppVersion(parts);
    }

    int[] Trimmed
    {
        get
        {
            var count = _parts.Length;
            while (count > 1 && _parts[count - 1] == 0) count--;
            return _parts[..count];
        }
    }

    public override string ToString() => string.Join('.', Trimmed);

    public int CompareTo(AppVersion? other)
    {
        if (other is null) return 1;
        for (var i = 0; i < Math.Max(_parts.Length, other._parts.Length); i++)
        {
            var x = i < _parts.Length ? _parts[i] : 0;
            var y = i < other._parts.Length ? other._parts[i] : 0;
            if (x != y) return x.CompareTo(y);
        }
        return 0;
    }

    public bool Equals(AppVersion? other) => other is not null && Trimmed.SequenceEqual(other.Trimmed);
    public override bool Equals(object? obj) => Equals(obj as AppVersion);
    public override int GetHashCode() => Trimmed.Aggregate(17, (hash, part) => hash * 31 + part);
    public static bool operator >(AppVersion a, AppVersion b) => a.CompareTo(b) > 0;
    public static bool operator <(AppVersion a, AppVersion b) => a.CompareTo(b) < 0;
    public static bool operator ==(AppVersion? a, AppVersion? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(AppVersion? a, AppVersion? b) => !(a == b);
}

/// <summary>A published release, its page, and the installer for this PC with its checksum, when it has one.</summary>
public sealed record Release(AppVersion Version, Uri Page, Uri? Installer = null, Uri? Checksum = null);

public abstract record UpdateCheck
{
    public sealed record Newer(Release Release) : UpdateCheck;
    public static readonly UpdateCheck UpToDate = new UpToDateCheck();
    public static readonly UpdateCheck Failed = new FailedCheck();

    sealed record UpToDateCheck : UpdateCheck;
    sealed record FailedCheck : UpdateCheck;
}

/// <summary>
/// Readme's latest release, as GitHub's API describes it (LatestRelease.swift): its version, its page,
/// and the Windows installer and checksum attached to it for this PC. Assets are only taken from
/// Readme's own release downloads on github.com, so a changed answer can't point the update anywhere else.
/// </summary>
public sealed record LatestRelease(AppVersion Version, Uri Page, bool IsPublished, Uri? Installer, Uri? Checksum)
{
    public static readonly Uri Api = new("https://api.github.com/repos/rajanchavda/readme/releases/latest");
    const string Downloads = "/rajanchavda/readme/releases/download/";

    sealed record Asset([property: JsonPropertyName("name")] string Name, [property: JsonPropertyName("browser_download_url")] string Url);

    sealed record Answer(
        [property: JsonPropertyName("tag_name")] string? Tag,
        [property: JsonPropertyName("html_url")] string? Page,
        [property: JsonPropertyName("draft")] bool? Draft,
        [property: JsonPropertyName("prerelease")] bool? Prerelease,
        [property: JsonPropertyName("assets")] List<Asset>? Assets);

    /// <summary>The installer the release workflow names for <paramref name="arch"/>: <c>Readme-Setup-1.9-x64.exe</c>.</summary>
    public static string InstallerName(AppVersion version, string arch) => $"Readme-Setup-{version}-{arch}.exe";

    public static LatestRelease? Decode(byte[] json, string arch)
    {
        Answer? answer;
        try { answer = JsonSerializer.Deserialize<Answer>(json); }
        catch (JsonException) { return null; }
        if (answer?.Tag is null || AppVersion.Parse(answer.Tag) is not { } version
            || !Uri.TryCreate(answer.Page, UriKind.Absolute, out var page)) return null;
        Uri? AssetUrl(string name)
        {
            var url = answer.Assets?.FirstOrDefault(a => a.Name == name)?.Url;
            return Uri.TryCreate(url, UriKind.Absolute, out var uri)
                && uri.Scheme == Uri.UriSchemeHttps && uri.Host == "github.com" && uri.AbsolutePath.StartsWith(Downloads, StringComparison.Ordinal)
                ? uri : null;
        }
        var installer = InstallerName(version, arch);
        return new LatestRelease(version, page, answer.Draft != true && answer.Prerelease != true, AssetUrl(installer), AssetUrl(installer + ".sha256"));
    }
}

public sealed class UpdateException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>
/// Asks GitHub for Readme's latest release and says whether it's newer than this copy
/// (UpdateChecker.swift). It asks for nothing else and sends nothing about the reader or their books.
/// It also keeps, in a small file, whether to check on its own about once a day, how many launches
/// there have been, and which version the reader has already said "Not Now" to.
/// </summary>
public sealed class UpdateChecker
{
    public static readonly TimeSpan Interval = TimeSpan.FromHours(24);

    sealed class Saved
    {
        public bool? Automatic { get; set; }
        public int Launches { get; set; }
        public DateTimeOffset? LastChecked { get; set; }
        public string? Declined { get; set; }
    }

    static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    readonly string _path;
    readonly Func<Uri, Task<byte[]>> _fetch;
    readonly string _arch;
    readonly Saved _saved;

    public AppVersion Current { get; }

    public UpdateChecker(AppVersion current, string path, Func<Uri, Task<byte[]>> fetch, string arch)
    {
        Current = current;
        _path = path;
        _fetch = fetch;
        _arch = arch;
        _saved = Files.ReadJson<Saved>(path, Options) ?? new Saved();
    }

    /// <summary>Whether to check on its own. Null until the reader has been asked, or has chosen in the menu.</summary>
    public bool? Automatic
    {
        get => _saved.Automatic;
        set
        {
            _saved.Automatic = value;
            Save();
        }
    }

    public void NoteLaunch()
    {
        _saved.Launches++;
        Save();
    }

    /// <summary>Asked on the second launch rather than the first, so a new reader meets their books first.</summary>
    public bool ShouldAskAboutAutomatic => Automatic == null && _saved.Launches >= 2;

    /// <summary>
    /// Whether an automatic check is due: they're on, and the last one that got an answer was a day ago
    /// or more. A check that failed doesn't count, so it's tried again at the next chance.
    /// </summary>
    public bool IsDue(DateTimeOffset now) => Automatic == true && (_saved.LastChecked is not { } last || now - last >= Interval);

    public async Task<UpdateCheck> CheckAsync(DateTimeOffset now)
    {
        byte[] data;
        try { data = await _fetch(LatestRelease.Api); }
        catch (Exception error) when (error is HttpRequestException or IOException or TaskCanceledException or UpdateException) { return UpdateCheck.Failed; }
        if (LatestRelease.Decode(data, _arch) is not { } latest) return UpdateCheck.Failed;
        _saved.LastChecked = now;
        Save();
        if (!latest.IsPublished || !(latest.Version > Current)) return UpdateCheck.UpToDate;
        return new UpdateCheck.Newer(new Release(latest.Version, latest.Page, latest.Installer, latest.Checksum));
    }

    /// <summary>An automatic check stays quiet about a version the reader turned down. Asking always shows it.</summary>
    public bool ShouldShow(Release release, bool automatically) => !automatically || _saved.Declined != release.Version.ToString();

    public void Decline(Release release)
    {
        _saved.Declined = release.Version.ToString();
        Save();
    }

    /// <summary>For tests: as if no check had ever got an answer.</summary>
    public void ForgetLastCheck()
    {
        _saved.LastChecked = null;
        Save();
    }

    void Save()
    {
        try { Files.WriteJson(_path, _saved, Options); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>A question or note about updates, and its words (UpdatePrompt in UpdateController.swift).</summary>
public abstract record UpdatePrompt
{
    public abstract string Message { get; }
    public abstract string Informative { get; }
    public abstract IReadOnlyList<string> Buttons { get; }

    public sealed record NewerVersion(Release Release, AppVersion Current) : UpdatePrompt
    {
        public override string Message => $"Readme {Release.Version} is available";
        public override string Informative =>
            $"You have {Current}. The update downloads while you keep reading, then Readme asks to restart to finish. Your place and notes are saved first.";
        public override IReadOnlyList<string> Buttons => ["Download Update", "Not Now"];
    }

    public sealed record UpToDate(AppVersion Current) : UpdatePrompt
    {
        public override string Message => "Readme is up to date";
        public override string Informative => $"You have the latest version, {Current}.";
        public override IReadOnlyList<string> Buttons => ["OK"];
    }

    /// <summary>The update is downloaded and checked: Restart Now installs it at once, Later when Readme next closes.</summary>
    public sealed record Ready(Release Release) : UpdatePrompt
    {
        public override string Message => $"Readme {Release.Version} is ready to install";
        public override string Informative =>
            "Readme will close, install it and open again where you were. Later installs it the next time you close Readme.";
        public override IReadOnlyList<string> Buttons => ["Restart Now", "Later"];
    }

    public sealed record DownloadFailed(string Reason) : UpdatePrompt
    {
        public override string Message => "The update couldn't be downloaded";
        public override string Informative => Reason;
        public override IReadOnlyList<string> Buttons => ["OK"];
    }

    public static readonly UpdatePrompt Failed = new FailedCheck();
    public static readonly UpdatePrompt AskAutomatic = new AskAutomaticChecks();

    sealed record FailedCheck : UpdatePrompt
    {
        public override string Message => "Couldn't check for updates";
        public override string Informative => "GitHub couldn't be reached. Check your internet connection and try again.";
        public override IReadOnlyList<string> Buttons => ["OK"];
    }

    sealed record AskAutomaticChecks : UpdatePrompt
    {
        public override string Message => "Check for updates automatically?";
        public override string Informative =>
            "Readme can check GitHub once a day and tell you when a new version is out. Nothing about you or your books is sent. You can change this later in the … menu at the top right of the shelf.";
        public override IReadOnlyList<string> Buttons => ["Check Automatically", "Don't Check"];
    }
}

/// <summary>
/// When to check for updates and what to tell the reader (UpdateController.swift). A check the reader
/// asks for always answers; one made on its own speaks only when there's a new version they haven't
/// turned down. <c>show</c> puts up a prompt and gives the index of the button clicked, or null if it
/// couldn't be shown; its flag says the reader asked.
/// </summary>
public sealed class UpdateController(
    UpdateChecker checker,
    Func<UpdatePrompt, bool, Task<int?>> show,
    Action<Release> install,
    Func<bool> isUpdating,
    Action reveal,
    Func<DateTimeOffset> now)
{
    bool _isChecking;

    public UpdateChecker Checker => checker;

    /// <summary>Once per launch: from the second launch on, asks whether to check automatically until the reader has answered, then checks if a check is due.</summary>
    public async Task LaunchedAsync()
    {
        checker.NoteLaunch();
        if (checker.ShouldAskAboutAutomatic)
        {
            switch (await show(UpdatePrompt.AskAutomatic, false))
            {
                case 0: checker.Automatic = true; break;
                case 1: checker.Automatic = false; break;
            }
        }
        await CheckIfDueAsync();
    }

    /// <summary>Check for Updates…: with an update already under way, it's shown instead.</summary>
    public async Task CheckNowAsync()
    {
        if (isUpdating())
        {
            reveal();
            return;
        }
        if (_isChecking) return;
        _isChecking = true;
        try
        {
            switch (await checker.CheckAsync(now()))
            {
                case UpdateCheck.Newer newer: await OfferAsync(newer.Release, asked: true); break;
                case var result when result == UpdateCheck.UpToDate: await show(new UpdatePrompt.UpToDate(checker.Current), true); break;
                default: await show(UpdatePrompt.Failed, true); break;
            }
        }
        finally { _isChecking = false; }
    }

    public async Task CheckIfDueAsync()
    {
        if (_isChecking || isUpdating() || !checker.IsDue(now())) return;
        _isChecking = true;
        try
        {
            if (await checker.CheckAsync(now()) is UpdateCheck.Newer newer && checker.ShouldShow(newer.Release, automatically: true))
                await OfferAsync(newer.Release, asked: false);
        }
        finally { _isChecking = false; }
    }

    async Task OfferAsync(Release release, bool asked)
    {
        switch (await show(new UpdatePrompt.NewerVersion(release, checker.Current), asked))
        {
            case 0: install(release); break;
            case 1: checker.Decline(release); break;
        }
    }
}

/// <summary>
/// Downloads a release's installer and checks it against the checksum published beside it, the way the
/// Mac's updater checks its disk image. A download cut off part way, as when the PC sleeps, carries on
/// from where it stopped the next time. A download that doesn't match its checksum is deleted.
/// </summary>
public static class UpdateDownload
{
    /// <summary>The hash at the start of a <c>.sha256</c> file, in lower case, or null if it doesn't start with one.</summary>
    public static string? ParseChecksum(string text)
    {
        var first = text.Trim().Split((char[]?)null, 2, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        return first is { Length: 64 } && first.All(Uri.IsHexDigit) ? first.ToLowerInvariant() : null;
    }

    /// <summary>The installer, downloaded into <paramref name="folder"/> and checked, ready to run. Throws an <see cref="UpdateException"/> saying why not.</summary>
    public static async Task<string> DownloadAsync(Release release, string folder, HttpClient client, IProgress<double>? progress = null, CancellationToken cancellation = default)
    {
        if (release.Installer is not { } installer || release.Checksum is not { } checksumUrl)
            throw new UpdateException("This release has no installer for this PC on GitHub.");
        Directory.CreateDirectory(folder);
        var name = Path.GetFileName(installer.AbsolutePath);
        var path = Path.Combine(folder, name);
        var partial = path + ".partial";
        string expected;
        try { expected = ParseChecksum(await client.GetStringAsync(checksumUrl, cancellation)) ?? throw new UpdateException("The release's checksum couldn't be read."); }
        catch (HttpRequestException error) { throw new UpdateException("GitHub couldn't be reached. Check your internet connection and try again.", error); }

        // A finished download from before needs no second one.
        if (File.Exists(path) && await Sha256Async(path, cancellation) == expected)
        {
            progress?.Report(1);
            return path;
        }
        Files.DeleteIfPresent(path);
        try
        {
            var have = File.Exists(partial) ? new FileInfo(partial).Length : 0;
            using var request = new HttpRequestMessage(HttpMethod.Get, installer);
            if (have > 0) request.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(have, null);
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellation);
            if (have > 0 && response.StatusCode != System.Net.HttpStatusCode.PartialContent) have = 0;
            response.EnsureSuccessStatusCode();
            var total = have + (response.Content.Headers.ContentLength ?? 0);
            await using (var output = new FileStream(partial, have > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None))
            await using (var input = await response.Content.ReadAsStreamAsync(cancellation))
            {
                var buffer = new byte[1 << 16];
                var done = have;
                for (int read; (read = await input.ReadAsync(buffer, cancellation)) > 0;)
                {
                    await output.WriteAsync(buffer.AsMemory(0, read), cancellation);
                    done += read;
                    if (total > 0) progress?.Report(Math.Min(1, (double)done / total));
                }
            }
        }
        catch (Exception error) when (error is HttpRequestException or IOException)
        {
            // What came is kept, so the next try carries on from it.
            throw new UpdateException("The download stopped before it finished. Try again to carry on from where it stopped.", error);
        }
        if (await Sha256Async(partial, cancellation) != expected)
        {
            Files.DeleteIfPresent(partial);
            throw new UpdateException("The download didn't match the release's checksum, so nothing was changed.");
        }
        File.Move(partial, path, overwrite: true);
        progress?.Report(1);
        return path;
    }

    static async Task<string> Sha256Async(string path, CancellationToken cancellation)
    {
        await using var stream = File.OpenRead(path);
        return Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, cancellation));
    }
}
