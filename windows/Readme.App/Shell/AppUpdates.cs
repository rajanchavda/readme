using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Readme.App.Library;
using Readme.Core.Updates;

namespace Readme.App;

/// <summary>
/// Updates for a copy of Readme installed from GitHub (UpdateController.swift and Readme Updater on the
/// Mac). The check asks GitHub for the latest release, once a day if the reader agrees, and sends nothing
/// else. Download Update fetches the release's installer for this PC while the reader keeps reading,
/// checks it against the release's checksum, then asks to restart: Restart Now closes Readme, keeping
/// its place, and runs the installer, which opens Readme again; Later runs it when Readme next closes.
/// A copy from the Microsoft Store, or one run from a build, has none of this: the Store updates its
/// own, and a build isn't installed.
/// </summary>
sealed class AppUpdates
{
    readonly UpdateController _controller;
    readonly Func<XamlRoot?> _root;
    readonly HttpClient _client;
    readonly string _folder;
    readonly Func<string, string, Process?> _launch;
    ContentDialog? _dialog;
    ProgressBar? _bar;
    TextBlock? _barLine;
    Task? _downloading;
    /// <summary>The progress dialog, until it has closed, so what follows it waits its turn.</summary>
    Task _progressShown = Task.CompletedTask;
    Release? _release;
    string? _ready;

    /// <summary>Raised when Restart Now is chosen: the app closes, keeping everything, then <see cref="InstallOnClose"/> runs the installer.</summary>
    public event Action? RestartRequested;

    public AppUpdates(string settings, string folder, Func<XamlRoot?> root, HttpClient? client = null,
        Func<Uri, Task<byte[]>>? fetch = null, AppVersion? current = null, Func<string, string, Process?>? launch = null)
    {
        _root = root;
        _folder = folder;
        _client = client ?? MakeClient();
        _launch = launch ?? ((file, arguments) => Process.Start(new ProcessStartInfo(file, arguments) { UseShellExecute = false }));
        var checker = new UpdateChecker(current ?? Running, settings, fetch ?? (url => _client.GetByteArrayAsync(url)), Arch);
        _controller = new UpdateController(checker, ShowAsync, Install, () => IsUpdating, Reveal, () => DateTimeOffset.UtcNow);
    }

    public UpdateChecker Checker => _controller.Checker;
    public bool IsUpdating => _downloading != null || _ready != null;
    /// <summary>The checked installer waiting to run, for the self-checks.</summary>
    internal string? ReadyInstaller => _ready;
    internal ContentDialog? OpenDialog => _dialog;
    internal double Progress => _bar?.Value ?? 0;

    /// <summary>Whether this copy was installed by Readme's own installer, which can update it: one from the Store or a build can't.</summary>
    public static bool IsInstalledCopy =>
        File.Exists(Path.Combine(AppContext.BaseDirectory, "unins000.exe")) && !IsPackaged();

    static bool IsPackaged()
    {
        try { return Windows.ApplicationModel.Package.Current != null; }
        catch (InvalidOperationException) { return false; }
        catch (COMException) { return false; }
    }

    /// <summary>The version this copy is, as the installer stamped it: the Mac's MARKETING_VERSION.</summary>
    static AppVersion Running =>
        AppVersion.Parse(Assembly.GetEntryAssembly()?.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0])
        ?? AppVersion.Parse("0")!;

    static string Arch => RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "arm64" : "x64";

    /// <summary>No cookies, no cache; GitHub's API asks for a client name, so it gets the app's, and nothing else.</summary>
    static HttpClient MakeClient()
    {
        var client = new HttpClient(new HttpClientHandler { UseCookies = false }) { Timeout = TimeSpan.FromMinutes(10) };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Readme-for-Windows");
        client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return client;
    }

    /// <summary>The launch's turn a little after launch, so the window's up first, then a look every hour in case a day has passed.</summary>
    public async Task RunAsync()
    {
        await Task.Delay(TimeSpan.FromSeconds(5));
        await _controller.LaunchedAsync();
        while (true)
        {
            await Task.Delay(TimeSpan.FromHours(1));
            await _controller.CheckIfDueAsync();
        }
    }

    public Task CheckNowAsync() => _controller.CheckNowAsync();

    /// <summary>Turning automatic checks on checks at once if a day has passed, as the Mac does.</summary>
    public Task CheckNowIfDueAsync() => _controller.CheckIfDueAsync();

    /// <summary>An installer from an update that has run is no use: what's kept is a download that stopped part way, to carry on from.</summary>
    public void ClearFinished()
    {
        try
        {
            if (!Directory.Exists(_folder)) return;
            foreach (var file in Directory.GetFiles(_folder, "*.exe")) File.Delete(file);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>
    /// Shows a prompt, if no other dialog is up. One made on its own never interrupts; one the reader
    /// asked for waits its turn is never needed, as the menu can't be reached with a dialog up.
    /// </summary>
    async Task<int?> ShowAsync(UpdatePrompt prompt, bool asked)
    {
        if (_dialog != null || _root() is not { } root) return null;
        var dialog = new ContentDialog
        {
            Title = prompt.Message,
            Content = new TextBlock { Text = prompt.Informative, TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = prompt.Buttons[0],
            CloseButtonText = prompt.Buttons.Count > 1 ? prompt.Buttons[1] : "",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = root,
            RequestedTheme = ElementTheme.Dark,
        };
        if (prompt.Buttons.Count == 1) dialog.CloseButtonText = null;
        _dialog = dialog;
        try
        {
            return await dialog.ShowAsync() switch
            {
                ContentDialogResult.Primary => 0,
                ContentDialogResult.None when prompt.Buttons.Count > 1 => 1,
                _ => null,
            };
        }
        catch (Exception error) when (error is InvalidOperationException or COMException) { return null; }
        finally { _dialog = null; }
    }

    /// <summary>Download Update: fetched in the background, with its progress shown until the reader hides it.</summary>
    void Install(Release release)
    {
        if (IsUpdating) return;
        _release = release;
        var progress = new Progress<double>(value =>
        {
            if (_bar != null) _bar.Value = value * 100;
            if (_barLine != null) _barLine.Text = $"{Math.Round(value * 100)}%";
        });
        _downloading = DownloadAsync(release, progress);
        _progressShown = ShowProgressAsync();
    }

    async Task DownloadAsync(Release release, IProgress<double> progress)
    {
        string path;
        try { path = await UpdateDownload.DownloadAsync(release, _folder, _client, progress); }
        catch (UpdateException error)
        {
            _downloading = null;
            await CloseProgressAsync();
            await ShowAsync(new UpdatePrompt.DownloadFailed(error.Message), true);
            return;
        }
        _ready = path;
        _downloading = null;
        await CloseProgressAsync();
        await OfferRestartAsync();
    }

    async Task CloseProgressAsync()
    {
        if (_bar != null) _dialog?.Hide();
        await _progressShown;
    }

    async Task ShowProgressAsync()
    {
        if (_dialog != null || _root() is not { } root || _release is not { } release) return;
        _bar = new ProgressBar { Minimum = 0, Maximum = 100, Value = 0 };
        _barLine = new TextBlock { Text = "0%", Opacity = 0.7 };
        var content = new StackPanel { Spacing = 10, Width = 340 };
        content.Children.Add(new TextBlock { Text = "You can keep reading. Readme asks to restart once it's ready.", TextWrapping = TextWrapping.Wrap });
        content.Children.Add(_bar);
        content.Children.Add(_barLine);
        _dialog = new ContentDialog
        {
            Title = $"Downloading Readme {release.Version}",
            Content = content,
            CloseButtonText = "Hide",
            XamlRoot = root,
            RequestedTheme = ElementTheme.Dark,
        };
        try { await _dialog.ShowAsync(); }
        catch (Exception error) when (error is InvalidOperationException or COMException) { }
        finally
        {
            _dialog = null;
            _bar = null;
            _barLine = null;
        }
    }

    async Task OfferRestartAsync()
    {
        if (_release is not { } release || _ready == null) return;
        if (await ShowAsync(new UpdatePrompt.Ready(release), true) == 0) RestartRequested?.Invoke();
    }

    /// <summary>Check for Updates… with one under way brings it back: its progress, or the question to restart.</summary>
    void Reveal()
    {
        if (_downloading != null) _progressShown = ShowProgressAsync();
        else if (_ready != null) _ = OfferRestartAsync();
    }

    /// <summary>
    /// Runs the waiting installer, if there is one, as Readme closes: quietly, closing Readme if it's
    /// still running, and opening it again afterwards when <paramref name="reopen"/>. Answers whether it started.
    /// </summary>
    public bool InstallOnClose(bool reopen)
    {
        if (_ready is not { } installer || !File.Exists(installer)) return false;
        var arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /NOCANCEL" + (reopen ? " /RELAUNCH=1" : "");
        try { return _launch(installer, arguments) != null; }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            Log.Write($"updates: the installer couldn't be started: {error.Message}");
            return false;
        }
    }
}
