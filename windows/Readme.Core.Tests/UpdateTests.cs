using System.Net;
using System.Security.Cryptography;
using System.Text;
using Readme.Core.Updates;

namespace Readme.Core.Tests;

/// <summary>Answers the checker's request with what a test gives it, and counts the requests (FakeGitHub in UpdateCheckerTests.swift).</summary>
sealed class FakeGitHub(Func<byte[]>? reply = null)
{
    public Func<byte[]> Reply = reply ?? (() => throw new HttpRequestException("offline"));
    public readonly List<Uri> Asked = [];

    public Task<byte[]> Fetch(Uri url)
    {
        Asked.Add(url);
        return Task.FromResult(Reply());
    }

    public static Func<byte[]> Release(string tag, bool draft = false, bool prerelease = false, string assets = "") => () => Encoding.UTF8.GetBytes($$"""
        {"tag_name": "{{tag}}", "html_url": "https://github.com/rajanchavda/readme/releases/tag/{{tag}}",
         "draft": {{(draft ? "true" : "false")}}, "prerelease": {{(prerelease ? "true" : "false")}}, "body": "notes", "assets": [{{assets}}]}
        """);

    public static string Asset(string name, string url) => $$"""{"name": "{{name}}", "browser_download_url": "{{url}}"}""";

    public static Func<byte[]> Offline => () => throw new HttpRequestException("offline");
}

/// <summary>Ported from UpdateCheckerTests.swift, with the Windows installer's assets.</summary>
[TestClass]
public sealed class UpdateCheckerTests
{
    static readonly DateTimeOffset Start = Samples.At(1_000_000);

    static UpdateChecker Checker(TempFolder folder, FakeGitHub github, string current = "1.1") =>
        new(AppVersion.Parse(current)!, folder["updates.json"], github.Fetch, "x64");

    static Uri Page(string tag) => new($"https://github.com/rajanchavda/readme/releases/tag/{tag}");

    [TestMethod]
    public void VersionsCompareByNumberNotText()
    {
        Assert.IsTrue(AppVersion.Parse("1.10")! > AppVersion.Parse("1.9")!);
        Assert.IsTrue(AppVersion.Parse("v1.2")! > AppVersion.Parse("1.1")!);
        Assert.AreEqual(AppVersion.Parse("1.1"), AppVersion.Parse("v1.1.0"));
        Assert.IsTrue(AppVersion.Parse("2")! > AppVersion.Parse("1.9.9")!);
        Assert.AreEqual("1.1", AppVersion.Parse("v1.1")!.ToString());
    }

    [TestMethod]
    public void NonsenseIsNotAVersion()
    {
        Assert.IsNull(AppVersion.Parse(""));
        Assert.IsNull(AppVersion.Parse("latest"));
        Assert.IsNull(AppVersion.Parse("1..2"));
        Assert.IsNull(AppVersion.Parse("1.2-beta"));
    }

    [TestMethod]
    public async Task ANewerReleaseIsFound()
    {
        using var folder = new TempFolder();
        var github = new FakeGitHub(FakeGitHub.Release("v1.2"));
        var result = await Checker(folder, github).CheckAsync(Start);
        Assert.AreEqual(new UpdateCheck.Newer(new Release(AppVersion.Parse("1.2")!, Page("v1.2"))), result);
        CollectionAssert.AreEqual(new[] { LatestRelease.Api }, github.Asked);
    }

    [TestMethod]
    public async Task TheSameOrOlderReleaseIsUpToDate()
    {
        using var folder = new TempFolder();
        Assert.AreEqual(UpdateCheck.UpToDate, await Checker(folder, new FakeGitHub(FakeGitHub.Release("v1.1"))).CheckAsync(Start));
        Assert.AreEqual(UpdateCheck.UpToDate, await Checker(folder, new FakeGitHub(FakeGitHub.Release("v1.0"))).CheckAsync(Start));
    }

    [TestMethod]
    public async Task DraftsAndPrereleasesAreIgnored()
    {
        using var folder = new TempFolder();
        Assert.AreEqual(UpdateCheck.UpToDate, await Checker(folder, new FakeGitHub(FakeGitHub.Release("v2.0", prerelease: true))).CheckAsync(Start));
        Assert.AreEqual(UpdateCheck.UpToDate, await Checker(folder, new FakeGitHub(FakeGitHub.Release("v2.0", draft: true))).CheckAsync(Start));
    }

    [TestMethod]
    public async Task NoAnswerOrAStrangeOneFails()
    {
        using var folder = new TempFolder();
        Assert.AreEqual(UpdateCheck.Failed, await Checker(folder, new FakeGitHub(FakeGitHub.Offline)).CheckAsync(Start));
        Assert.AreEqual(UpdateCheck.Failed, await Checker(folder, new FakeGitHub(() => "<html>"u8.ToArray())).CheckAsync(Start));
        Assert.AreEqual(UpdateCheck.Failed, await Checker(folder, new FakeGitHub(FakeGitHub.Release("nightly"))).CheckAsync(Start));
    }

    /// <summary>The release's installer for this PC and its checksum, only from Readme's own downloads on github.com.</summary>
    [TestMethod]
    public void TheInstallerIsTakenOnlyFromReadmesOwnDownloads()
    {
        const string base_ = "https://github.com/rajanchavda/readme/releases/download/v1.9/";
        var assets = string.Join(",",
            FakeGitHub.Asset("Readme-1.9.dmg", base_ + "Readme-1.9.dmg"),
            FakeGitHub.Asset("Readme-Setup-1.9-x64.exe", base_ + "Readme-Setup-1.9-x64.exe"),
            FakeGitHub.Asset("Readme-Setup-1.9-x64.exe.sha256", base_ + "Readme-Setup-1.9-x64.exe.sha256"),
            FakeGitHub.Asset("Readme-Setup-1.9-arm64.exe", "https://example.com/Readme-Setup-1.9-arm64.exe"),
            FakeGitHub.Asset("Readme-Setup-1.9-arm64.exe.sha256", base_ + "Readme-Setup-1.9-arm64.exe.sha256"));
        var json = FakeGitHub.Release("v1.9", assets: assets)();
        var x64 = LatestRelease.Decode(json, "x64")!;
        Assert.AreEqual(new Uri(base_ + "Readme-Setup-1.9-x64.exe"), x64.Installer);
        Assert.AreEqual(new Uri(base_ + "Readme-Setup-1.9-x64.exe.sha256"), x64.Checksum);
        var arm = LatestRelease.Decode(json, "arm64")!;
        Assert.IsNull(arm.Installer, "a download from anywhere else is never taken");
    }

    [TestMethod]
    public void TheQuestionComesOnTheSecondLaunch()
    {
        using var folder = new TempFolder();
        var updates = Checker(folder, new FakeGitHub());
        updates.NoteLaunch();
        Assert.IsFalse(updates.ShouldAskAboutAutomatic);
        updates.NoteLaunch();
        Assert.IsTrue(updates.ShouldAskAboutAutomatic);
        updates.Automatic = false;
        Assert.IsFalse(updates.ShouldAskAboutAutomatic);
        updates.NoteLaunch();
        Assert.IsFalse(updates.ShouldAskAboutAutomatic);
    }

    [TestMethod]
    public void TheAnswerIsRemembered()
    {
        using var folder = new TempFolder();
        Checker(folder, new FakeGitHub()).Automatic = true;
        Assert.AreEqual(true, Checker(folder, new FakeGitHub()).Automatic);
    }

    [TestMethod]
    public async Task AutomaticChecksAreDueOnceADay()
    {
        using var folder = new TempFolder();
        var updates = Checker(folder, new FakeGitHub(FakeGitHub.Release("v1.1")));
        Assert.IsFalse(updates.IsDue(Start));
        updates.Automatic = true;
        Assert.IsTrue(updates.IsDue(Start));
        await updates.CheckAsync(Start);
        Assert.IsFalse(updates.IsDue(Start.AddHours(23)));
        Assert.IsTrue(updates.IsDue(Start.AddHours(24)));
        updates.Automatic = false;
        Assert.IsFalse(updates.IsDue(Start.AddHours(48)));
    }

    [TestMethod]
    public async Task AFailedCheckIsTriedAgainSoon()
    {
        using var folder = new TempFolder();
        var updates = Checker(folder, new FakeGitHub());
        updates.Automatic = true;
        await updates.CheckAsync(Start);
        Assert.IsTrue(updates.IsDue(Start.AddHours(1)));
    }

    [TestMethod]
    public void ADeclinedVersionIsOnlyShownWhenAsked()
    {
        using var folder = new TempFolder();
        var updates = Checker(folder, new FakeGitHub());
        var release = new Release(AppVersion.Parse("1.2")!, new Uri("https://example.com"));
        Assert.IsTrue(updates.ShouldShow(release, automatically: true));
        updates.Decline(release);
        Assert.IsFalse(updates.ShouldShow(release, automatically: true));
        Assert.IsTrue(updates.ShouldShow(release, automatically: false));
        var later = new Release(AppVersion.Parse("1.3")!, new Uri("https://example.com"));
        Assert.IsTrue(updates.ShouldShow(later, automatically: true));
    }

    [TestMethod]
    public void AnUnreadableSettingsFileIsAsGoodAsNone()
    {
        using var folder = new TempFolder();
        File.WriteAllText(folder["updates.json"], "not json");
        var updates = Checker(folder, new FakeGitHub());
        Assert.IsNull(updates.Automatic);
        updates.Automatic = true;
        Assert.AreEqual(true, Checker(folder, new FakeGitHub()).Automatic);
    }
}

/// <summary>Ported from UpdateControllerTests.swift: what GitHub says, what the reader clicks, and what the controller showed and installed.</summary>
[TestClass]
public sealed class UpdateControllerTests
{
    sealed class Scene
    {
        public string Latest = "v1.1";
        public bool Online = true;
        public readonly Queue<int?> Clicks = new();
        public readonly List<UpdatePrompt> Shown = [];
        public readonly List<Release> Installed = [];
        public bool Updating;
        public int Revealed;
    }

    static readonly DateTimeOffset Now = Samples.At(1_000_000);
    static readonly Release Newer = new(AppVersion.Parse("1.2")!, new Uri("https://github.com/rajanchavda/readme/releases/tag/v1.2"));
    static readonly AppVersion Current = AppVersion.Parse("1.1")!;

    static UpdateController Controller(TempFolder folder, Scene scene)
    {
        var github = new FakeGitHub(() => scene.Online ? FakeGitHub.Release(scene.Latest)() : throw new HttpRequestException("offline"));
        var checker = new UpdateChecker(Current, folder["updates.json"], github.Fetch, "x64");
        return new UpdateController(
            checker,
            (prompt, _) =>
            {
                scene.Shown.Add(prompt);
                return Task.FromResult(scene.Clicks.Count > 0 ? scene.Clicks.Dequeue() : null);
            },
            release => scene.Installed.Add(release),
            () => scene.Updating,
            () => scene.Revealed++,
            () => Now);
    }

    [TestMethod]
    public async Task AskingShowsANewerVersionAndUpdateInstallsIt()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2" };
        scene.Clicks.Enqueue(0);
        await Controller(folder, scene).CheckNowAsync();
        CollectionAssert.AreEqual(new UpdatePrompt[] { new UpdatePrompt.NewerVersion(Newer, Current) }, scene.Shown);
        CollectionAssert.AreEqual(new[] { Newer }, scene.Installed);
    }

    [TestMethod]
    public async Task NotNowRemembersTheVersion()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2" };
        scene.Clicks.Enqueue(1);
        var updates = Controller(folder, scene);
        await updates.CheckNowAsync();
        Assert.AreEqual(0, scene.Installed.Count);
        Assert.IsFalse(updates.Checker.ShouldShow(Newer, automatically: true));
    }

    [TestMethod]
    public async Task AskingSaysWhenItsUpToDate()
    {
        using var folder = new TempFolder();
        var scene = new Scene();
        await Controller(folder, scene).CheckNowAsync();
        CollectionAssert.AreEqual(new UpdatePrompt[] { new UpdatePrompt.UpToDate(Current) }, scene.Shown);
    }

    [TestMethod]
    public async Task AskingSaysWhenGitHubCantBeReached()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Online = false };
        await Controller(folder, scene).CheckNowAsync();
        CollectionAssert.AreEqual(new UpdatePrompt[] { UpdatePrompt.Failed }, scene.Shown);
    }

    /// <summary>Asking again while an update downloads or waits for a restart brings it forward.</summary>
    [TestMethod]
    public async Task AskingDuringAnUpdateShowsIt()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2", Updating = true };
        await Controller(folder, scene).CheckNowAsync();
        Assert.AreEqual(1, scene.Revealed);
        Assert.AreEqual(0, scene.Shown.Count);
        Assert.AreEqual(0, scene.Installed.Count);
    }

    [TestMethod]
    public async Task AutomaticChecksWaitWhileAnUpdateIsUnderWay()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2", Updating = true };
        var updates = Controller(folder, scene);
        updates.Checker.Automatic = true;
        await updates.CheckIfDueAsync();
        Assert.AreEqual(0, scene.Shown.Count);
        Assert.AreEqual(0, scene.Revealed);
    }

    [TestMethod]
    public async Task AutomaticChecksStayQuietUnlessThereIsSomethingNew()
    {
        using var folder = new TempFolder();
        var scene = new Scene();
        var updates = Controller(folder, scene);
        updates.Checker.Automatic = true;
        await updates.CheckIfDueAsync();
        scene.Online = false;
        await updates.CheckIfDueAsync();
        Assert.AreEqual(0, scene.Shown.Count);
    }

    [TestMethod]
    public async Task AutomaticChecksShowANewVersionOnce()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2" };
        scene.Clicks.Enqueue(1);
        var updates = Controller(folder, scene);
        updates.Checker.Automatic = true;
        await updates.CheckIfDueAsync();
        Assert.AreEqual(1, scene.Shown.Count);
        updates.Checker.ForgetLastCheck();
        await updates.CheckIfDueAsync();
        Assert.AreEqual(1, scene.Shown.Count);
    }

    [TestMethod]
    public async Task NothingIsCheckedUntilTheReaderSaysSo()
    {
        using var folder = new TempFolder();
        var scene = new Scene();
        await Controller(folder, scene).CheckIfDueAsync();
        Assert.AreEqual(0, scene.Shown.Count);
    }

    [TestMethod]
    public async Task TheFirstLaunchAsksNothing()
    {
        using var folder = new TempFolder();
        var scene = new Scene();
        await Controller(folder, scene).LaunchedAsync();
        Assert.AreEqual(0, scene.Shown.Count);
    }

    [TestMethod]
    public async Task TheSecondLaunchAsksAndYesChecksRightAway()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2" };
        scene.Clicks.Enqueue(0);
        scene.Clicks.Enqueue(1);
        await Controller(folder, scene).LaunchedAsync();
        var updates = Controller(folder, scene);
        await updates.LaunchedAsync();
        CollectionAssert.AreEqual(new UpdatePrompt[] { UpdatePrompt.AskAutomatic, new UpdatePrompt.NewerVersion(Newer, Current) }, scene.Shown);
        Assert.AreEqual(true, updates.Checker.Automatic);
    }

    [TestMethod]
    public async Task NoMeansNoChecks()
    {
        using var folder = new TempFolder();
        var scene = new Scene { Latest = "v1.2" };
        scene.Clicks.Enqueue(1);
        await Controller(folder, scene).LaunchedAsync();
        var updates = Controller(folder, scene);
        await updates.LaunchedAsync();
        CollectionAssert.AreEqual(new UpdatePrompt[] { UpdatePrompt.AskAutomatic }, scene.Shown);
        Assert.AreEqual(false, updates.Checker.Automatic);
    }

    [TestMethod]
    public async Task AnUnshownQuestionIsAskedLater()
    {
        using var folder = new TempFolder();
        var scene = new Scene();
        await Controller(folder, scene).LaunchedAsync();
        var updates = Controller(folder, scene);
        await updates.LaunchedAsync();
        Assert.IsNull(updates.Checker.Automatic);
        Assert.IsTrue(updates.Checker.ShouldAskAboutAutomatic);
    }

    [TestMethod]
    public void TheNewVersionAlert()
    {
        var prompt = new UpdatePrompt.NewerVersion(Newer, Current);
        Assert.AreEqual("Readme 1.2 is available", prompt.Message);
        Assert.AreEqual("You have 1.1. The update downloads while you keep reading, then Readme asks to restart to finish. Your place and notes are saved first.", prompt.Informative);
        CollectionAssert.AreEqual(new[] { "Download Update", "Not Now" }, prompt.Buttons.ToArray());
    }

    [TestMethod]
    public void TheOtherAlerts()
    {
        Assert.AreEqual("Readme is up to date", new UpdatePrompt.UpToDate(Current).Message);
        Assert.AreEqual("You have the latest version, 1.1.", new UpdatePrompt.UpToDate(Current).Informative);
        Assert.AreEqual("Couldn't check for updates", UpdatePrompt.Failed.Message);
        Assert.AreEqual("Check for updates automatically?", UpdatePrompt.AskAutomatic.Message);
        StringAssert.Contains(UpdatePrompt.AskAutomatic.Informative, "the … menu at the top right of the shelf");
        CollectionAssert.AreEqual(new[] { "Check Automatically", "Don't Check" }, UpdatePrompt.AskAutomatic.Buttons.ToArray());
        var ready = new UpdatePrompt.Ready(Newer);
        Assert.AreEqual("Readme 1.2 is ready to install", ready.Message);
        CollectionAssert.AreEqual(new[] { "Restart Now", "Later" }, ready.Buttons.ToArray());
    }
}

/// <summary>The download (UpdateInstallerTests.swift's checks, for the Windows installer): checked against the release's checksum, and resumed after a dropped connection.</summary>
[TestClass]
public sealed class UpdateDownloadTests
{
    static readonly byte[] Installer = Enumerable.Range(0, 300_000).Select(i => (byte)(i * 7)).ToArray();
    static readonly Uri InstallerUrl = new("https://github.com/rajanchavda/readme/releases/download/v1.9/Readme-Setup-1.9-x64.exe");
    static readonly Uri ChecksumUrl = new("https://github.com/rajanchavda/readme/releases/download/v1.9/Readme-Setup-1.9-x64.exe.sha256");

    static Release Release() => new(AppVersion.Parse("1.9")!, new Uri("https://github.com/rajanchavda/readme/releases/tag/v1.9"), InstallerUrl, ChecksumUrl);

    static string Hash(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));

    /// <summary>Serves the installer and its checksum; can drop the connection after some bytes, and honours Range.</summary>
    sealed class FakeServer(string checksum) : HttpMessageHandler
    {
        public int DropAfter = -1;
        public readonly List<string?> Ranges = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            if (request.RequestUri == ChecksumUrl)
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(checksum + "  Readme-Setup-1.9-x64.exe\n") });
            var from = (int)(request.Headers.Range?.Ranges.First().From ?? 0);
            Ranges.Add(request.Headers.Range?.ToString());
            var body = Installer[from..];
            Stream stream = DropAfter >= 0 ? new Dropping(body, DropAfter) : new MemoryStream(body);
            DropAfter = -1;
            var response = new HttpResponseMessage(from > 0 ? HttpStatusCode.PartialContent : HttpStatusCode.OK) { Content = new StreamContent(stream) };
            response.Content.Headers.ContentLength = body.Length;
            return Task.FromResult(response);
        }
    }

    /// <summary>A stream that breaks after <c>after</c> bytes, as a dropped connection does.</summary>
    sealed class Dropping(byte[] data, int after) : MemoryStream(data)
    {
        public override int Read(byte[] buffer, int offset, int count)
        {
            if (Position >= after) throw new IOException("The connection was dropped");
            return base.Read(buffer, offset, (int)Math.Min(count, after - Position));
        }

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (Position >= after) throw new IOException("The connection was dropped");
            return base.ReadAsync(buffer[..(int)Math.Min(buffer.Length, after - Position)], cancellationToken);
        }
    }

    [TestMethod]
    public void AChecksumFileGivesItsHash()
    {
        Assert.AreEqual(new string('a', 64), UpdateDownload.ParseChecksum(new string('A', 64) + "  Readme-Setup-1.9-x64.exe\n"));
        Assert.IsNull(UpdateDownload.ParseChecksum("not a hash"));
        Assert.IsNull(UpdateDownload.ParseChecksum(""));
    }

    [TestMethod]
    public async Task DownloadsAndChecksTheInstaller()
    {
        using var folder = new TempFolder();
        var progress = new List<double>();
        var path = await UpdateDownload.DownloadAsync(Release(), folder.Path, new HttpClient(new FakeServer(Hash(Installer))), new Progress(progress));
        CollectionAssert.AreEqual(Installer, File.ReadAllBytes(path));
        Assert.AreEqual("Readme-Setup-1.9-x64.exe", Path.GetFileName(path));
        Assert.AreEqual(1.0, progress[^1]);
    }

    [TestMethod]
    public async Task AWrongChecksumLeavesNothingBehind()
    {
        using var folder = new TempFolder();
        var error = await Assert.ThrowsExactlyAsync<UpdateException>(() =>
            UpdateDownload.DownloadAsync(Release(), folder.Path, new HttpClient(new FakeServer(new string('0', 64)))));
        StringAssert.Contains(error.Message, "checksum");
        Assert.AreEqual(0, Directory.GetFiles(folder.Path).Length);
    }

    [TestMethod]
    public async Task ADroppedConnectionResumesWhereItStopped()
    {
        using var folder = new TempFolder();
        var server = new FakeServer(Hash(Installer)) { DropAfter = 100_000 };
        var client = new HttpClient(server);
        await Assert.ThrowsExactlyAsync<UpdateException>(() => UpdateDownload.DownloadAsync(Release(), folder.Path, client));
        var path = await UpdateDownload.DownloadAsync(Release(), folder.Path, client);
        CollectionAssert.AreEqual(Installer, File.ReadAllBytes(path));
        Assert.AreEqual("bytes=100000-", server.Ranges[^1]);
    }

    [TestMethod]
    public async Task AReleaseWithNoInstallerForThisPcCantBeDownloaded()
    {
        using var folder = new TempFolder();
        var release = Release() with { Installer = null };
        var error = await Assert.ThrowsExactlyAsync<UpdateException>(() =>
            UpdateDownload.DownloadAsync(release, folder.Path, new HttpClient(new FakeServer(Hash(Installer)))));
        StringAssert.Contains(error.Message, "installer");
    }

    sealed class Progress(List<double> seen) : IProgress<double>
    {
        public void Report(double value) => seen.Add(value);
    }
}
