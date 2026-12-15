using System.Diagnostics;
using System.IO;
using System.Text.Json;
using NVDriverInstaller.Core.Config;
using NVDriverInstaller.Core.Models;

namespace NVDriverInstaller.Services;

public static class WorkflowCoordinator
{
    private static readonly string StateFilePath = Path.Combine(AppContext.BaseDirectory, "workflow_state.json");

    public static WorkflowState? LoadState()
    {
        try
        {
            if (File.Exists(StateFilePath))
            {
                var json = File.ReadAllText(StateFilePath);
                return JsonSerializer.Deserialize<WorkflowState>(json);
            }
        }
        catch
        {
            // Ignore
        }
        return null;
    }

    public static void SaveState(WorkflowState state)
    {
        try
        {
            var json = JsonSerializer.Serialize(state, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(StateFilePath, json);
        }
        catch
        {
            // Ignore
        }
    }

    public static void ClearState()
    {
        try
        {
            if (File.Exists(StateFilePath))
                File.Delete(StateFilePath);
        }
        catch
        {
            // Ignore
        }
    }

    public static string BuildResumeCommand()
    {
        var baseDir = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        var exePath = Environment.ProcessPath ?? Path.Combine(baseDir, "NVDriverInstaller.exe");
        CleanLegacyResumeScripts(baseDir);

        var resumeScript = Path.Combine(baseDir, "scripts", "Resume-Workflow.ps1");
        if (File.Exists(resumeScript))
        {
            // Use cmd /c start so RunOnce returns immediately (letting explorer.exe render the desktop)
            // while launching a guaranteed visible, foreground PowerShell progress console.
            return $"cmd.exe /c start \"NVDriver Installer - Resume\" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Normal -File \"{resumeScript}\"";
        }

        return $"cmd.exe /c start \"\" \"{exePath}\" --resume";
    }

    private static void CleanLegacyResumeScripts(string appDir)
    {
        try
        {
            var pathsToClean = new[]
            {
                Path.Combine(appDir, "resume.cmd"),
                Path.Combine(appDir, "resume-workflow.ps1"),
                Path.Combine(appDir, "scripts", "resume.cmd")
            };
            foreach (var p in pathsToClean)
            {
                if (File.Exists(p))
                {
                    try { File.Delete(p); } catch { }
                }
            }
        }
        catch
        {
            // Ignore script write errors if protected
        }
    }

    public static async Task<(bool success, string message)> StartCleanUpgradeWorkflowAsync(
        string packagePath,
        string packagingProfileId,
        string dduProfileId,
        bool? quarantineNetwork = null,
        bool? autoRebootToSafeMode = null,
        bool? autoRebootAfterInstall = null,
        bool? unattendedInstall = null,
        bool? installNvcplAppx = null)
    {
        if (!SystemInspector.IsElevated())
            return (false, "Administrator elevation required to configure Safe Mode and network adapters.");

        if (!DduManager.IsInstalled())
            return (false, "Cannot arm Safe Mode Clean Upgrade: Display Driver Uninstaller (DDU) is not installed. Please download DDU in Tools & Utilities.");

        if (!File.Exists(packagePath) && !Directory.Exists(packagePath))
            return (false, $"Driver package does not exist: {packagePath}");

        var dduProfile = ProfileManager.GetDduProfile(dduProfileId);
        var pkgProfile = ProfileManager.GetPackagingProfile(packagingProfileId);
        var settings = SettingsManager.Current;

        var effectiveQuarantine = quarantineNetwork ?? settings.QuarantineNetwork;
        var effectiveAutoRebootSafeMode = autoRebootToSafeMode ?? settings.AutoRebootToSafeMode;
        var effectiveAutoRebootAfterInstall = autoRebootAfterInstall ?? settings.AutoRebootAfterInstall;
        var effectiveUnattended = unattendedInstall ?? pkgProfile.Unattended;
        var effectiveInstallNvcpl = installNvcplAppx ?? pkgProfile.HasControlPanel;

        AppLogger.LogInstall($"Arming Safe Mode Clean Upgrade for '{packagePath}' (DDU='{dduProfile.Id}', Profile='{pkgProfile.Id}', Quarantine={effectiveQuarantine}, AutoRebootSafeMode={effectiveAutoRebootSafeMode}, AutoRebootAfterInstall={effectiveAutoRebootAfterInstall}, Unattended={effectiveUnattended}, Nvcpl={effectiveInstallNvcpl})");

        // 1. Sync DDU settings
        DduManager.ApplyProfileSettings(dduProfile);

        // 2. Network quarantine
        if (effectiveQuarantine)
        {
            var disabled = NetworkQuarantineService.DisableAllPhysical();
            AppLogger.LogInstall($"Quarantined {disabled.Count} physical network adapter(s): {(disabled.Count > 0 ? string.Join(", ", disabled) : "none")}");
        }

        // 3. Save state
        var state = new WorkflowState
        {
            Phase = WorkflowPhase.Prepared,
            PackagePath = packagePath,
            NetworkDisabled = effectiveQuarantine,
            DduProfile = dduProfile.Id,
            PackagingProfile = pkgProfile.Id,
            AutoRebootToSafeMode = effectiveAutoRebootSafeMode,
            AutoRebootAfterInstall = effectiveAutoRebootAfterInstall,
            UnattendedInstall = effectiveUnattended,
            InstallNvcplAppx = effectiveInstallNvcpl
        };
        SaveState(state);

        // 4. Register Safe Mode RunOnce
        var resumeCmd = BuildResumeCommand();
        var regOk = BcdBootManager.RegisterRunOnce(settings.SafeModeRunOnceName, resumeCmd, safeMode: true);
        if (!regOk)
        {
            CancelWorkflow();
            AppLogger.LogInstall("Failed to register Safe Mode RunOnce entry in registry.", "ERROR");
            return (false, "Failed to register Safe Mode RunOnce entry in registry.");
        }

        // 5. Enable BCD SafeBoot Minimal
        var bcdOk = BcdBootManager.EnableSafeMode();
        if (!bcdOk)
        {
            CancelWorkflow();
            AppLogger.LogInstall("Failed to configure Windows BCD for Safe Mode.", "ERROR");
            return (false, "Failed to configure Windows BCD for Safe Mode.");
        }

        // 6. Schedule restart into Safe Mode if enabled
        if (effectiveAutoRebootSafeMode)
        {
            BcdBootManager.ScheduleReboot(settings.RebootDelaySeconds, "NVDriver Installer: Safe Mode DDU Transition");
        }

        var resultMsg = effectiveAutoRebootSafeMode
            ? $"Safe Mode transition armed. System restarting in {settings.RebootDelaySeconds}s."
            : "Safe Mode transition armed. SafeBoot minimal configured; please restart manually to enter Safe Mode.";
        AppLogger.LogInstall(resultMsg);
        return (true, resultMsg);
    }

    public static async Task<(bool success, string message)> ResumeWorkflowAsync(
        IProgress<string>? statusCallback = null,
        CancellationToken ct = default)
    {
        var state = LoadState();
        if (state == null)
            return (false, "No active driver upgrade workflow found.");

        if (state.Phase == WorkflowPhase.Idle || state.Phase == WorkflowPhase.Completed || state.Phase == WorkflowPhase.Failed)
        {
            var reason = $"Workflow is in terminal phase '{state.Phase}'{(string.IsNullOrEmpty(state.Error) ? "" : $": {state.Error}")}.";
            AppLogger.LogInstall($"Skipping resume: {reason}", "WARN");
            return (false, reason);
        }

        var settings = SettingsManager.Current;
        var inSafeMode = SystemInspector.IsSafeMode();

        if (inSafeMode)
        {
            AppLogger.LogInstall("Resumed in Safe Mode. Clearing BCD SafeBoot and starting DDU cleanup...");
            statusCallback?.Report("Safe Mode detected. Resetting BCD SafeBoot to guarantee normal reboot...");
            // CRITICAL SAFETY: Always disable SafeBoot first upon entering Safe Mode
            BcdBootManager.DisableSafeMode();

            // Run DDU silently
            statusCallback?.Report("Executing silent Display Driver Uninstaller clean...");
            statusCallback?.Report("Please wait: DDU is purging GPU drivers, cache, and registry keys (~1-2 min)...");
            var dduProf = ProfileManager.GetDduProfile(state.DduProfile);
            AppLogger.LogInstall($"Executing DDU silent clean with profile '{dduProf.Id}'...");
            var (dduOk, dduMsg) = await DduManager.ExecuteSilentCleanAsync(dduProf, ct);

            if (!dduOk)
            {
                statusCallback?.Report($"[ERROR] DDU cleanup failed: {dduMsg}");
                AppLogger.LogInstall($"DDU silent clean failed: {dduMsg}", "ERROR");
                state.Phase = WorkflowPhase.Failed;
                state.Error = dduMsg;
                SaveState(state);

                if (state.NetworkDisabled)
                {
                    statusCallback?.Report("Restoring physical network adapters...");
                    var restoredOnErr = NetworkQuarantineService.RestoreAllAdapters();
                    AppLogger.LogInstall($"Restored {restoredOnErr.Count} physical network adapter(s) after DDU failure.");
                }

                return (false, $"DDU cleanup failed: {dduMsg}");
            }

            AppLogger.LogInstall($"DDU silent clean succeeded: {dduMsg}");
            statusCallback?.Report("DDU cleanup finished successfully!");

            // Register Normal Mode RunOnce
            BcdBootManager.UnregisterRunOnce(settings.SafeModeRunOnceName);
            var resumeCmd = BuildResumeCommand();
            BcdBootManager.RegisterRunOnce(settings.NormalModeRunOnceName, resumeCmd, safeMode: false);

            // Update state
            state.Phase = WorkflowPhase.SafeModeDdu;
            state.Error = null;
            SaveState(state);

            // Schedule return reboot
            if (state.AutoReboot)
            {
                AppLogger.LogInstall($"Scheduling return reboot to Normal Mode in {settings.RebootDelaySeconds}s.");
                statusCallback?.Report($"DDU cleanup finished. Returning to Normal Mode in {settings.RebootDelaySeconds}s...");
                BcdBootManager.ScheduleReboot(settings.RebootDelaySeconds, "NVDriver Installer: Returning to Normal Mode for driver install");
            }
            else
            {
                AppLogger.LogInstall("DDU cleanup finished. Auto-reboot disabled; waiting for manual reboot.");
                statusCallback?.Report("DDU cleanup finished. SafeBoot cleared. Please reboot back to normal Windows manually.");
            }

            return (true, "DDU cleanup completed. System scheduled to return to Normal Mode.");
        }

        // Resumed in Normal Mode
        AppLogger.LogInstall($"Resumed in Normal Mode for package '{state.PackagePath}' (Unattended={state.UnattendedInstall}, Nvcpl={state.InstallNvcplAppx}).");
        statusCallback?.Report("Resumed in Normal Mode. Finalizing driver installation...");

        // Clear all RunOnce entries and safety-clear BCD
        BcdBootManager.UnregisterRunOnce(settings.SafeModeRunOnceName);
        BcdBootManager.UnregisterRunOnce(settings.NormalModeRunOnceName);
        BcdBootManager.DisableSafeMode();

        // Execute driver installation (handles extracting .exe or directory package, and offline NVCPL AppX)
        var (installOk, installMsg) = await DriverInstaller.InstallDriverAsync(
            state.PackagePath,
            state.UnattendedInstall,
            state.InstallNvcplAppx,
            statusCallback,
            ct);

        if (!installOk)
        {
            statusCallback?.Report($"[ERROR] Driver installation failed: {installMsg}");
            AppLogger.LogInstall($"Workflow resume installer failed: {installMsg}", "ERROR");

            if (state.NetworkDisabled)
            {
                statusCallback?.Report("Restoring physical network adapters...");
                NetworkQuarantineService.RestoreAllAdapters();
            }

            state.Phase = WorkflowPhase.Failed;
            state.Error = installMsg;
            SaveState(state);

            return (false, $"Driver installation failed: {installMsg}");
        }

        // Restore network adapters
        if (state.NetworkDisabled)
        {
            statusCallback?.Report("Restoring physical network adapters...");
            NetworkQuarantineService.RestoreAllAdapters();
        }

        ClearState();
        statusCallback?.Report("NVIDIA clean driver upgrade finished successfully!");

        // 7. Normal reboot after driver install if enabled
        if (state.AutoRebootAfterInstall)
        {
            statusCallback?.Report($"Scheduling normal system reboot in {settings.RebootDelaySeconds}s to finalize installation...");
            BcdBootManager.ScheduleReboot(settings.RebootDelaySeconds, "NVDriver Installer: Finalizing driver installation");
        }
        else
        {
            statusCallback?.Report("Normal reboot after install is disabled. System ready.");
        }

        return (true, "Driver upgrade pipeline completed.");
    }

    public static (bool success, string message) CancelWorkflow()
    {
        var settings = SettingsManager.Current;

        BcdBootManager.AbortReboot();
        BcdBootManager.DisableSafeMode();
        BcdBootManager.UnregisterRunOnce(settings.SafeModeRunOnceName);
        BcdBootManager.UnregisterRunOnce(settings.NormalModeRunOnceName);

        var restored = NetworkQuarantineService.RestoreAllAdapters();
        ClearState();

        return (true, $"Workflow aborted. SafeBoot cleared and {restored.Count} adapter(s) restored.");
    }
}
