using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using Folio.Core;

namespace Folio.App;

/// <summary>
/// In-app updates for Windows, from GitHub Releases.
///
/// One release (tag v1.2.0) carries both apps: Folio-1.2.0-macOS.dmg with the appcast.xml installed Macs read, and an
/// installer per Windows architecture, Folio-1.2.0-Windows-x64-Setup.exe and Folio-1.2.0-Windows-ARM64-Setup.exe. Folio
/// downloads the one for this computer, checks it against the SHA-256 GitHub records for the file, and runs it quietly:
/// on "Restart now" (it closes Folio, installs and starts it again), or otherwise when Folio quits, as Sparkle does, but
/// never while Windows shuts down: then it waits, checked and kept in %TEMP%, for the next time.
/// </summary>
public sealed class Updater
{
    public const string Repository = "Alonemo-Nnqc/Folio";
    static readonly HttpClient Http = CreateClient();

    readonly AppModel _model;
    string? _installer;
    string? _pendingVersion;
    Release? _available;
    bool _downloading;
    long _received;
    long? _total;
    bool _sessionEnding;
    System.Windows.Forms.Timer? _timer;

    /// <summary>The 更新 button follows this: an update found, downloading, or downloaded and waiting for a restart.</summary>
    public event Action? StateChanged;

    public object State => new
    {
        available = _pendingVersion ?? _available?.Version,
        downloaded = _installer != null,
        downloading = _downloading,
        // 0…1 while the size is known, for the ring and the percentage on the 更新 button.
        progress = _downloading && _total is > 0 ? Math.Min(1.0, (double)_received / _total.Value) : (double?)null,
    };

    public Updater(AppModel model)
    {
        _model = model;
        // Windows asks every program before it logs off, restarts or shuts down: an installer started then would be ended
        // halfway, leaving Folio's folder part old and part new.
        Microsoft.Win32.SystemEvents.SessionEnding += (_, _) => _sessionEnding = true;
    }

    static string UpdateFolder => Path.Combine(Path.GetTempPath(), "Folio-Update");

    /// <summary>The update downloaded and checked earlier, waiting to be installed: Folio quit while Windows shut down, or
    /// was ended before it quit. Named in this file beside the installer, with the SHA-256 it was checked against.</summary>
    static string PendingFile => Path.Combine(UpdateFolder, "pending.json");

    public static string CurrentVersion =>
        typeof(Updater).Assembly.GetName().Version is { } v ? $"{v.Major}.{v.Minor}.{v.Build}" : "1.0.0";

    static bool IsArm64 => RuntimeInformation.ProcessArchitecture == Architecture.Arm64;

    /// <summary>win-x64 or win-arm64, shown in Settings beside the version.</summary>
    public static string Channel => IsArm64 ? "win-arm64" : "win-x64";

    /// <summary>The installer this computer takes from a release.</summary>
    static string InstallerName(string version) => $"Folio-{version}-Windows-{(IsArm64 ? "ARM64" : "x64")}-Setup.exe";

    /// <summary>Installed by Folio's installer (not run from a build folder): only then is there something to update.</summary>
    public bool IsInstalled => File.Exists(Path.Combine(AppContext.BaseDirectory, "unins000.exe"));

    static HttpClient CreateClient()
    {
        var http = new HttpClient { Timeout = TimeSpan.FromMinutes(10) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd($"Folio-Windows/{CurrentVersion}");
        http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return http;
    }

    DateTime _lastCheck = DateTime.MinValue;

    /// <summary>While Folio stays open (for days, often), updates are looked for as it is used, not only at launch: every
    /// quarter of an hour, and when coming back to Folio once the last look is that old (as the Mac app does).</summary>
    public void StartAutomaticChecks()
    {
        if (!IsInstalled) return;
        RestorePendingThenCheck().Fire();
        // Runs with automatic checks off too: each look asks for the setting, which may be turned on while Folio is open.
        _timer = new System.Windows.Forms.Timer { Interval = 15 * 60 * 1000 };
        _timer.Tick += (_, _) => CheckInBackgroundIfDue(TimeSpan.FromMinutes(12));
        _timer.Start();
    }

    async Task RestorePendingThenCheck()
    {
        try { await RestorePending(); }
        catch (Exception e) { CrashLog.Write(e); }
        CheckInBackgroundIfDue(TimeSpan.Zero);
    }

    /// <summary>An update downloaded in an earlier session comes back as the 重启 button (and installs when Folio quits), with
    /// no new download; one that is installed by now, or no longer intact, is cleared away.</summary>
    async Task RestorePending()
    {
        if (!File.Exists(PendingFile)) return;
        using (var doc = JsonDocument.Parse(await File.ReadAllTextAsync(PendingFile)))
        {
            var version = doc.RootElement.GetProperty("version").GetString() ?? "";
            var sha = doc.RootElement.GetProperty("sha256").GetString() ?? "";
            var path = Path.Combine(UpdateFolder, InstallerName(version));
            if (Version.TryParse(version, out var parsed) && Version.TryParse(CurrentVersion, out var current) && parsed > current
                && File.Exists(path) && await Matches(path, sha))
            {
                _installer = path;
                _pendingVersion = version;
                StateChanged?.Invoke();
                return;
            }
        }
        try { Directory.Delete(UpdateFolder, recursive: true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>A quiet check (the result shows in the sidebar, never as a dialog) when the last one is old enough.</summary>
    public void CheckInBackgroundIfDue(TimeSpan minimumInterval)
    {
        if (!_model.Settings.AutoCheckUpdates || !IsInstalled || _installer != null || _downloading) return;
        if (DateTime.UtcNow - _lastCheck < minimumInterval) return;
        Check(userInitiated: false).Fire();
    }

    public sealed record Release(string Version, Version Parsed, string Url, string? Sha256);

    /// <summary>The newest release with an installer for this computer (prereleases only when the user opted in).</summary>
    public static async Task<Release?> LatestRelease(bool includePrereleases, CancellationToken ct = default)
    {
        using var doc = JsonDocument.Parse(await Http.GetStringAsync($"https://api.github.com/repos/{Repository}/releases?per_page=30", ct));
        Release? best = null;
        foreach (var release in doc.RootElement.EnumerateArray())
        {
            if (release.GetProperty("draft").GetBoolean()) continue;
            if (release.GetProperty("prerelease").GetBoolean() && !includePrereleases) continue;
            var tag = release.GetProperty("tag_name").GetString() ?? "";
            if (!tag.StartsWith('v')) continue;
            var text = tag[1..];
            if (!Version.TryParse(text.Split('-')[0], out var parsed)) continue;
            foreach (var asset in release.GetProperty("assets").EnumerateArray())
            {
                if (asset.GetProperty("name").GetString() != InstallerName(text)) continue;
                string? sha = asset.TryGetProperty("digest", out var digest) && digest.GetString() is { } d && d.StartsWith("sha256:") ? d[7..] : null;
                if (best == null || parsed > best.Parsed)
                    best = new Release(text, parsed, asset.GetProperty("browser_download_url").GetString()!, sha);
            }
        }
        return best;
    }

    public async Task Check(bool userInitiated)
    {
        if (!IsInstalled)
        {
            if (userInitiated) await Dialogs.Message(Loc.S("检查更新"), Loc.S("从开发环境运行时无法自动更新。"));
            return;
        }
        if (_installer != null)
        {
            if (userInitiated) await OfferRestart();
            return;
        }
        _lastCheck = DateTime.UtcNow;
        try
        {
            var latest = await LatestRelease(_model.Settings.UpdatePrereleases);
            if (latest == null || !Version.TryParse(CurrentVersion, out var current) || latest.Parsed <= current)
            {
                if (userInitiated) await Dialogs.Message(Loc.S("已是最新版本"), Loc.S("Folio %@ 是目前最新的 Windows 版本。", CurrentVersion));
                return;
            }
            _available = latest;
            StateChanged?.Invoke();
            // A check of its own only shows the 更新 button (downloading first when the user chose so); asked, it goes on.
            if (userInitiated) await Install();
            else if (_model.Settings.AutoDownloadUpdates) await DownloadAvailable(userInitiated: false);
        }
        catch (Exception e)
        {
            if (userInitiated) await Dialogs.Message(Loc.S("检查更新"), Loc.S("无法检查更新：%@", e.Message));
        }
    }

    /// <summary>The 更新 button: downloads the update if needed, then offers to restart into it.</summary>
    public async Task Install()
    {
        if (_installer == null)
        {
            if (_available == null || _downloading) return;
            if (!await DownloadAvailable(userInitiated: true)) return;
        }
        await OfferRestart();
    }

    async Task<bool> DownloadAvailable(bool userInitiated)
    {
        if (_available is not { } release || _downloading) return false;
        _downloading = true;
        StateChanged?.Invoke();
        try
        {
            if (userInitiated) _model.Toasts.Show(Loc.S("正在下载 Folio %@…", release.Version), "download");
            _received = 0;
            _total = null;
            _installer = await Download(release);
            _pendingVersion = release.Version;
            return true;
        }
        catch (Exception e)
        {
            if (userInitiated) await Dialogs.Message(Loc.S("检查更新"), Loc.S("无法检查更新：%@", e.Message));
            return false;
        }
        finally
        {
            _downloading = false;
            StateChanged?.Invoke();
        }
    }

    /// <summary>The installer, saved under %TEMP% once its SHA-256 matches the one GitHub keeps for the file. It goes straight
    /// to disk, not through memory, and a connection that drops or stalls picks up where it stopped: a slow or patchy line
    /// gets there in the end instead of failing the whole download.</summary>
    async Task<string> Download(Release release)
    {
        if (release.Sha256 == null) throw new InvalidOperationException("the release does not say the installer's SHA-256");
        Directory.CreateDirectory(UpdateFolder);
        var path = Path.Combine(UpdateFolder, InstallerName(release.Version));
        // Downloaded before (Folio was closed before it installed): nothing to fetch again.
        if (!File.Exists(path) || !await Matches(path, release.Sha256))
        {
            var part = path + ".part";
            for (int attempt = 1, idle = 0; ; attempt++)
            {
                long before = File.Exists(part) ? new FileInfo(part).Length : 0;
                try
                {
                    await Task.Run(() => DownloadTo(release.Url, part));
                    break;
                }
                catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException)
                {
                    // Tries again as long as tries get somewhere; five in a row that bring nothing, or far too many, end it.
                    idle = File.Exists(part) && new FileInfo(part).Length > before ? 0 : idle + 1;
                    if (idle >= 5 || attempt >= 30) throw;
                    await Task.Delay(TimeSpan.FromSeconds(Math.Min(30, 2 * idle + 1)));
                }
            }
            if (!await Matches(part, release.Sha256))
            {
                File.Delete(part);
                throw new InvalidOperationException("the downloaded installer does not match its SHA-256");
            }
            File.Move(part, path, overwrite: true);
        }
        await File.WriteAllTextAsync(PendingFile, JsonSerializer.Serialize(new { version = release.Version, sha256 = release.Sha256 }));
        return path;
    }

    /// <summary>One pass at the installer: from where `part` ends (a range request), to its end. No data for a minute counts
    /// as a dropped connection.</summary>
    async Task DownloadTo(string url, string part)
    {
        long offset = File.Exists(part) ? new FileInfo(part).Length : 0;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        if (offset > 0) request.Headers.Range = new RangeHeaderValue(offset, null);
        using var response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead);
        if (response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable)
        {
            // What is there is already whole (or is not this file): the hash decides, or the next try starts afresh.
            if (response.Content.Headers.ContentRange?.Length == offset) return;
            File.Delete(part);
            throw new IOException("the partial download does not fit the file");
        }
        response.EnsureSuccessStatusCode();
        // A server that ignores the range sends the whole file: start again from nothing.
        if (response.StatusCode != HttpStatusCode.PartialContent) offset = 0;
        long? total = response.Content.Headers.ContentRange?.Length
                      ?? (response.Content.Headers.ContentLength is long length ? length + offset : null);
        _received = offset;
        _total = total;
        Report(force: true);
        await using var file = new FileStream(part, offset > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, useAsync: true);
        await using var stream = await response.Content.ReadAsStreamAsync();
        var buffer = new byte[1 << 16];
        while (true)
        {
            using var stall = new CancellationTokenSource(TimeSpan.FromMinutes(1));
            int read = await stream.ReadAsync(buffer, stall.Token);
            if (read == 0) break;
            await file.WriteAsync(buffer.AsMemory(0, read));
            _received += read;
            Report();
        }
        if (total is long expected && _received < expected) throw new IOException("the connection closed before the end of the file");
    }

    long _reportedAt;
    int _reportedPercent = -1;

    /// <summary>The button follows the download: at each new percent, at most a few times a second.</summary>
    void Report(bool force = false)
    {
        int percent = _total is > 0 ? (int)(_received * 100 / _total.Value) : 0;
        long now = Environment.TickCount64;
        if (!force && (percent == _reportedPercent || now - _reportedAt < 200)) return;
        _reportedPercent = percent;
        _reportedAt = now;
        StateChanged?.Invoke();
    }

    static async Task<bool> Matches(string path, string sha256)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, useAsync: true);
        return Convert.ToHexString(await SHA256.HashDataAsync(stream)).Equals(sha256, StringComparison.OrdinalIgnoreCase);
    }

    async Task OfferRestart()
    {
        if (_installer == null || _pendingVersion == null) return;
        if (!await Dialogs.Confirm(Loc.S("有新版本可用"), Loc.S("Folio %@ 已下载，重新启动即可完成安装。", _pendingVersion),
                                   Loc.S("立即重新启动"), Loc.S("稍后")))
            return;
        // The installer closes Folio, shows its progress, and starts Folio again (/RELAUNCH).
        if (Run("/SILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /RELAUNCH")) { _installer = null; App.Quit(); }
    }

    /// <summary>Folio is quitting with an update downloaded: it installs now, out of sight, for the next start. Not when
    /// Windows is shutting down or restarting, which would end the installer halfway: the update then waits for the next
    /// time Folio quits (or for 重启), with nothing to download again.</summary>
    public void InstallOnQuit(bool windowsEnding = false)
    {
        if (_installer == null) return;
        if (windowsEnding || _sessionEnding || GetSystemMetrics(SM_SHUTTINGDOWN) != 0) return;
        Run("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS");
    }

    const int SM_SHUTTINGDOWN = 0x2000;
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);

    bool Run(string arguments)
    {
        try
        {
            Process.Start(new ProcessStartInfo(_installer!, arguments) { UseShellExecute = false });
            return true;
        }
        catch (Exception e)
        {
            CrashLog.Write(e);
            _model.Toasts.Show(Loc.S("无法检查更新：%@", e.Message), "warning");
            return false;
        }
    }
}
