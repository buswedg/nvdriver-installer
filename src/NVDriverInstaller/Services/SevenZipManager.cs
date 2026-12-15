using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;
using NVDriverInstaller.Core.Config;

namespace NVDriverInstaller.Services;

public enum SevenZipInstallState
{
    NotInstalled,
    Installed,
    UpdateAvailable,
    MissingSfxStub
}

public class SevenZipStatusInfo
{
    public SevenZipInstallState State { get; set; } = SevenZipInstallState.NotInstalled;
    public string? LocalVersion { get; set; }
    public string? RemoteVersion { get; set; }
    public bool IsInstalled => State == SevenZipInstallState.Installed || State == SevenZipInstallState.UpdateAvailable || State == SevenZipInstallState.MissingSfxStub;
    public bool HasSfxStub => State != SevenZipInstallState.MissingSfxStub && State != SevenZipInstallState.NotInstalled;
    public bool IsUpdateAvailable => State == SevenZipInstallState.UpdateAvailable;
    public string BadgeText { get; set; } = "Not Installed";
    public string BadgeBackground { get; set; } = "#2D1518";
    public string BadgeBorderBrush { get; set; } = "#5C2229";
    public string BadgeForeground { get; set; } = "#EF4444";
}

public static class SevenZipManager
{
    private const string GitHubApiLatest = "https://api.github.com/repos/ip7z/7zip/releases/latest";
    private const string SevenZipDownloadPage = "https://www.7-zip.org/download.html";

    private static string? _cachedRemoteVersion;

    public static string? CachedRemoteVersion => _cachedRemoteVersion;

    public static string GetExecutablePath()
    {
        return SettingsManager.Resolve7ZipPath();
    }

    public static string? GetSfxPath()
    {
        return SettingsManager.Resolve7zSfxPath();
    }

    public static bool IsInstalled()
    {
        var exe = GetExecutablePath();
        return !string.IsNullOrEmpty(exe) && File.Exists(exe);
    }

    public static bool HasSfxStub()
    {
        var sfx = GetSfxPath();
        return !string.IsNullOrEmpty(sfx) && File.Exists(sfx);
    }

    public static string? GetLocalVersion()
    {
        var exe = GetExecutablePath();
        if (string.IsNullOrEmpty(exe) || !File.Exists(exe))
            return null;

        try
        {
            var info = FileVersionInfo.GetVersionInfo(exe);
            var ver = info.ProductVersion?.Trim() ?? info.FileVersion?.Trim();
            if (!string.IsNullOrEmpty(ver))
            {
                var match = Regex.Match(ver, @"\d+(\.\d+)+");
                if (match.Success)
                    return match.Value;
                return ver;
            }
        }
        catch
        {
            // Ignore
        }
        return null;
    }

    public static async Task<string?> CheckRemoteVersionAsync(bool forceRefresh = false, CancellationToken ct = default)
    {
        if (!forceRefresh && !string.IsNullOrEmpty(_cachedRemoteVersion))
            return _cachedRemoteVersion;

        // 1. Try 7-zip.org scraping (official primary canonical source, zero rate limits)
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(6) };
            client.DefaultRequestHeaders.Add("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)");

            var html = await client.GetStringAsync(SevenZipDownloadPage, ct);
            var match = Regex.Match(html, @"Download 7-Zip (\d+\.\d+)");
            if (match.Success)
            {
                _cachedRemoteVersion = match.Groups[1].Value;
                return _cachedRemoteVersion;
            }
        }
        catch
        {
            // Fall through to GitHub releases API
        }

        // 2. Fallback to GitHub releases API
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(6) };
            client.DefaultRequestHeaders.Add("User-Agent", "NVDriverInstaller/1.0");

            var json = await client.GetStringAsync(GitHubApiLatest, ct);
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.TryGetProperty("tag_name", out var tagElem))
            {
                var tag = tagElem.GetString();
                if (!string.IsNullOrEmpty(tag))
                {
                    var match = Regex.Match(tag, @"\d+(\.\d+)+");
                    if (match.Success)
                    {
                        _cachedRemoteVersion = match.Value;
                        return _cachedRemoteVersion;
                    }
                }
            }
        }
        catch
        {
            // Remote check failed
        }

        return _cachedRemoteVersion;
    }

    public static bool IsVersionNewer(string localVersion, string remoteVersion)
    {
        if (string.IsNullOrWhiteSpace(remoteVersion) || string.IsNullOrWhiteSpace(localVersion))
            return false;

        var cleanLocal = Regex.Match(localVersion, @"\d+(\.\d+)+").Value;
        var cleanRemote = Regex.Match(remoteVersion, @"\d+(\.\d+)+").Value;

        if (string.IsNullOrEmpty(cleanLocal) || string.IsNullOrEmpty(cleanRemote))
            return false;

        if (Version.TryParse(cleanLocal, out var local) && Version.TryParse(cleanRemote, out var remote))
            return remote > local;

        var localParts = cleanLocal.Split('.').Select(p => int.TryParse(p, out var v) ? v : 0).ToArray();
        var remoteParts = cleanRemote.Split('.').Select(p => int.TryParse(p, out var v) ? v : 0).ToArray();
        var len = Math.Max(localParts.Length, remoteParts.Length);

        for (var i = 0; i < len; i++)
        {
            var l = i < localParts.Length ? localParts[i] : 0;
            var r = i < remoteParts.Length ? remoteParts[i] : 0;
            if (r > l) return true;
            if (r < l) return false;
        }

        return false;
    }

    public static bool IsUpdateAvailable()
    {
        if (!IsInstalled()) return false;
        var local = GetLocalVersion();
        var remote = _cachedRemoteVersion;
        if (string.IsNullOrEmpty(local) || string.IsNullOrEmpty(remote)) return false;
        return IsVersionNewer(local, remote);
    }

    public static SevenZipStatusInfo GetStatusInfo(bool updateAvailable = false, string? availableVersion = null)
    {
        var info = new SevenZipStatusInfo();
        if (!IsInstalled())
        {
            info.State = SevenZipInstallState.NotInstalled;
            info.BadgeText = "Not Installed";
            info.BadgeBackground = "#2D1518";
            info.BadgeBorderBrush = "#5C2229";
            info.BadgeForeground = "#EF4444";
            return info;
        }

        var local = GetLocalVersion();
        info.LocalVersion = local;

        if (!HasSfxStub())
        {
            info.State = SevenZipInstallState.MissingSfxStub;
            info.BadgeText = string.IsNullOrEmpty(local) ? "Missing SFX Stub" : $"v{local} (Missing SFX Stub)";
            info.BadgeBackground = "#2D2214";
            info.BadgeBorderBrush = "#5C3B11";
            info.BadgeForeground = "#FBBF24";
            return info;
        }

        if (updateAvailable && !string.IsNullOrEmpty(availableVersion))
        {
            info.State = SevenZipInstallState.UpdateAvailable;
            info.RemoteVersion = availableVersion;
            info.BadgeText = $"Update Available: v{availableVersion}";
            info.BadgeBackground = "#2D2214";
            info.BadgeBorderBrush = "#5C3B11";
            info.BadgeForeground = "#FBBF24";
        }
        else
        {
            info.State = SevenZipInstallState.Installed;
            info.BadgeText = string.IsNullOrEmpty(local) ? "Installed" : $"Installed: v{local}";
            info.BadgeBackground = "#14261C";
            info.BadgeBorderBrush = "#1E472D";
            info.BadgeForeground = "#4ADE80";
        }

        return info;
    }

    private static string ResolveUpdateToolingScript()
    {
        var baseDir = AppContext.BaseDirectory;
        var scriptPath = Path.Combine(baseDir, "scripts", "utils", "Update-Tooling.ps1");
        if (!File.Exists(scriptPath))
        {
            var devScript = Path.Combine(baseDir, "..", "..", "scripts", "utils", "Update-Tooling.ps1");
            if (File.Exists(devScript)) scriptPath = Path.GetFullPath(devScript);
        }
        return scriptPath;
    }

    /// <summary>
    /// Launches a visible PowerShell prompt to check for 7-Zip updates and return comparison results.
    /// </summary>
    public static (bool success, string? remoteVersion, bool isUpdateAvailable) CheckForUpdatesViaPowerShellPrompt()
    {
        var resultFile = Path.Combine(Path.GetTempPath(), $"7z_check_result_{Guid.NewGuid():N}.json");
        var scriptPath = ResolveUpdateToolingScript();

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -File \"{scriptPath}\" -Tool SevenZip -Action CheckUpdate -ResultFile \"{resultFile}\"",
                UseShellExecute = true,
                CreateNoWindow = false,
                WindowStyle = ProcessWindowStyle.Normal
            };

            using var p = Process.Start(psi);
            if (p != null)
            {
                p.WaitForExit();
                if (p.ExitCode == 0 && File.Exists(resultFile))
                {
                    var json = File.ReadAllText(resultFile);
                    using var doc = JsonDocument.Parse(json);
                    var root = doc.RootElement;
                    var remote = root.TryGetProperty("remoteVersion", out var rElem) ? rElem.GetString() : null;
                    var isNewer = root.TryGetProperty("isUpdateAvailable", out var uElem) && uElem.GetBoolean();

                    if (!string.IsNullOrEmpty(remote))
                    {
                        _cachedRemoteVersion = remote;
                    }

                    return (true, remote, isNewer);
                }
            }
        }
        catch
        {
            // Ignore
        }
        finally
        {
            try { if (File.Exists(resultFile)) File.Delete(resultFile); } catch { }
        }

        return (false, null, false);
    }

    /// <summary>
    /// Launches a visible PowerShell prompt to download, extract, and configure 7-Zip & SFX modules.
    /// </summary>
    public static bool InstallSevenZipViaPowerShellPrompt(string targetDir)
    {
        var scriptPath = ResolveUpdateToolingScript();
        var toolsRoot = Directory.GetParent(targetDir)?.FullName ?? targetDir;

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -File \"{scriptPath}\" -Tool SevenZip -Action Install -ToolsDir \"{toolsRoot}\"",
                UseShellExecute = true,
                CreateNoWindow = false,
                WindowStyle = ProcessWindowStyle.Normal
            };

            using var p = Process.Start(psi);
            if (p != null)
            {
                p.WaitForExit();
                if (p.ExitCode == 0)
                {
                    _ = CheckRemoteVersionAsync(forceRefresh: true);
                    return true;
                }
            }
        }
        catch
        {
            return false;
        }

        return false;
    }

    /// <summary>
    /// Launches an interactive PowerShell console with 7z.exe executed and ready for commands.
    /// </summary>
    public static void OpenSevenZip()
    {
        var exe = GetExecutablePath();
        if (!File.Exists(exe)) return;

        var dir = Path.GetDirectoryName(exe) ?? AppContext.BaseDirectory;
        var escapedExe = exe.Replace("'", "''");
        var escapedDir = dir.Replace("'", "''");

        var psi = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoExit -ExecutionPolicy Bypass -Command \"$host.UI.RawUI.WindowTitle = 'NVDriver Installer - 7-Zip CLI Console'; Set-Alias 7z '{escapedExe}' -Scope Global -Force; $env:PATH = '{escapedDir};' + $env:PATH; & '{escapedExe}'; Write-Host '`n[7-Zip Interactive PowerShell Ready] Type 7z commands below (e.g. 7z --help, 7z l <archive>, 7z x <archive>):' -ForegroundColor Cyan\"",
            WorkingDirectory = dir,
            UseShellExecute = true,
            WindowStyle = ProcessWindowStyle.Normal
        };

        try
        {
            Process.Start(psi);
        }
        catch { }
    }

    public static void OpenToolsFolder()
    {
        var exe = GetExecutablePath();
        var dir = File.Exists(exe) ? Path.GetDirectoryName(exe) : Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "tools", "7z"));
        if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
        {
            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = dir,
                    UseShellExecute = true
                });
            }
            catch { }
        }
    }
}
