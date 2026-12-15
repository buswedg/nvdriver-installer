<#
.SYNOPSIS
    Installs an NVIDIA driver package using either direct in-place setup or automated Safe Mode clean upgrade.

.DESCRIPTION
    Provides automated deployment for debloated NVIDIA packages. Supports:
    1. Standard in-place installation with optional network quarantine and offline NVCPL provisioning.
    2. Full multi-boot Clean Upgrade: isolates network, reboots to Safe Mode, runs silent DDU,
       reboots to normal Windows, installs clean driver, provisions Control Panel, and restores network.

.PARAMETER PackagePath
    Path to the driver package (.exe standalone installer or extracted folder).

.PARAMETER Pathway
    Installation pathway: 'Standard' (in-place) or 'CleanUpgrade' (Safe Mode DDU). Default is 'Standard'.

.PARAMETER DduProfile
    Profile preset used for DDU cleanup if Pathway is 'CleanUpgrade'. Default is 'standard'.

.PARAMETER QuarantineNetwork
    Temporarily disables physical network adapters during driver replacement. Default is $true.

.PARAMETER Unattended
    Runs NVIDIA setup silently (-s -noreboot) without wizard dialogs. Default is $true.

.PARAMETER InstallNvcpl
    Locates and provisions offline NVIDIA Control Panel (AppX) package. Default is $true.

.PARAMETER AutoReboot
    Automatically reboots system when required by the workflow. Default is $true.

.PARAMETER DryRun
    Simulates all installation actions and prerequisite validation without applying changes.

.EXAMPLE
    .\Install-DriverPackage.ps1 -PackagePath "packages\clean\Clean_NVIDIA_560.94_Desktop_standard_Setup.exe"
    .\Install-DriverPackage.ps1 -PackagePath "packages\clean\Clean_NVIDIA_560.94_Desktop_standard_Setup.exe" -Pathway CleanUpgrade
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$PackagePath,

    [Parameter()]
    [ValidateSet("Standard", "CleanUpgrade")]
    [string]$Pathway = "Standard",

    [Parameter()]
    [string]$DduProfile = "standard",

    [Parameter()]
    [string]$PackagingProfile = "",

    [Parameter()]
    [switch]$QuarantineNetwork = $true,

    [Parameter()]
    [switch]$NoQuarantineNetwork,

    [Parameter()]
    [switch]$SafeMode = $true,

    [Parameter()]
    [switch]$NoSafeMode,

    [Parameter()]
    [switch]$Unattended = $true,

    [Parameter()]
    [switch]$NoUnattended,

    [Parameter()]
    [switch]$InstallNvcpl = $true,

    [Parameter()]
    [switch]$NoInstallNvcpl,

    [Parameter()]
    [switch]$AutoReboot = $true,

    [Parameter()]
    [switch]$NoAutoReboot,

    [Parameter()]
    [switch]$DryRun,

    [Parameter()]
    [switch]$PauseOnExit
)

$ErrorActionPreference = "Stop"

# Resolve effective boolean options (supports both interactive -Switch:$false and -File -NoSwitch)
$effectiveQuarantine   = [bool]$QuarantineNetwork -and -not $NoQuarantineNetwork
$effectiveSafeMode     = [bool]$SafeMode -and -not $NoSafeMode
$effectiveUnattended   = [bool]$Unattended -and -not $NoUnattended
$effectiveInstallNvcpl = [bool]$InstallNvcpl -and -not $NoInstallNvcpl
$effectiveAutoReboot   = [bool]$AutoReboot -and -not $NoAutoReboot

# 1. Resolve Application and Package Paths
$appDir = (Resolve-Path (Join-Path $PSScriptRoot "..") -ErrorAction SilentlyContinue).Path
if (-not $appDir) { $appDir = (Get-Location).Path }

$logDir = Join-Path $appDir "logs"
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$installLog = Join-Path $logDir "install.log"

function Write-InstallLog {
    param(
        [string]$Message,
        [string]$Level = "INFO"
    )
    $ts = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss")
    Add-Content -Path $installLog -Value "[$ts] [$Level] $Message" -ErrorAction SilentlyContinue
}

function Complete-Script {
    param(
        [int]$ExitCode,
        [string]$ErrorMessage = ""
    )

    if (-not [string]::IsNullOrWhiteSpace($ErrorMessage)) {
        Write-Host ""
        Write-Host "================================================================" -ForegroundColor Red
        Write-Host " [!] $ErrorMessage" -ForegroundColor Red
        Write-Host "================================================================" -ForegroundColor Red
        Write-InstallLog $ErrorMessage "ERROR"
    }

    if ($PauseOnExit) {
        if ($ExitCode -ne 0) {
            Write-Host ""
            try { Read-Host "Press Enter to close this window..." } catch { }
        } elseif ($DryRun) {
            Write-Host ""
            try { Read-Host "Press Enter to return to application..." } catch { }
        } else {
            Start-Sleep -Seconds 3
        }
    }

    exit $ExitCode
}

$resolvedPackage = $PackagePath
if (-not (Test-Path $resolvedPackage)) {
    $candidate = Join-Path $appDir $PackagePath
    if (Test-Path $candidate) { $resolvedPackage = $candidate }
    else {
        $cleanCandidate = Join-Path $appDir "packages\clean\$PackagePath"
        if (Test-Path $cleanCandidate) { $resolvedPackage = $cleanCandidate }
    }
}

if (-not (Test-Path $resolvedPackage)) {
    Complete-Script -ExitCode 1 -ErrorMessage "Target driver package not found at: $PackagePath"
}

$exePath = Join-Path $appDir "NVDriverInstaller.exe"
$quarantineScript = Join-Path $PSScriptRoot "utils\Set-NetworkQuarantine.ps1"
$sevenZip = Join-Path $appDir "tools\7z\7z.exe"
if (-not (Test-Path $sevenZip)) {
    $which7z = (Get-Command 7z.exe -ErrorAction SilentlyContinue)
    if ($which7z) { $sevenZip = $which7z.Source }
}

# 2. Elevation Verification
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isElevated = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isElevated -and -not $DryRun) {
    Write-Host "[*] Requesting Administrator elevation to execute driver installation..." -ForegroundColor Yellow
    $myArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`" -PackagePath `"$resolvedPackage`" -Pathway `"$Pathway`" -DduProfile `"$DduProfile`""
    if (-not [string]::IsNullOrWhiteSpace($PackagingProfile)) { $myArgs += " -PackagingProfile `"$PackagingProfile`"" }
    if ($effectiveQuarantine) { $myArgs += " -QuarantineNetwork" } else { $myArgs += " -NoQuarantineNetwork" }
    if ($effectiveSafeMode) { $myArgs += " -SafeMode" } else { $myArgs += " -NoSafeMode" }
    if ($effectiveUnattended) { $myArgs += " -Unattended" } else { $myArgs += " -NoUnattended" }
    if ($effectiveInstallNvcpl) { $myArgs += " -InstallNvcpl" } else { $myArgs += " -NoInstallNvcpl" }
    if ($effectiveAutoReboot) { $myArgs += " -AutoReboot" } else { $myArgs += " -NoAutoReboot" }
    if ($PauseOnExit) { $myArgs += " -PauseOnExit" }

    try {
        $elevated = Start-Process -FilePath "powershell.exe" -ArgumentList $myArgs -Verb RunAs -PassThru -Wait
        exit $elevated.ExitCode
    } catch {
        Complete-Script -ExitCode 1 -ErrorMessage "Administrator elevation was cancelled or failed: $_"
    }
}

try {
    $title = if ($DryRun) { "NVDriver Installer - Pre-Flight Simulation" } else { "NVDriver Installer - Driver Deployment" }
    try { $host.UI.RawUI.WindowTitle = $title } catch { }

    Write-Host "`n================================================================" -ForegroundColor Cyan
    Write-Host "            NVDriver Installer - Driver Deployment              " -ForegroundColor Cyan
    Write-Host "================================================================`n" -ForegroundColor Cyan
    Write-Host "  Package:       $resolvedPackage" -ForegroundColor Yellow
    Write-Host "  Pathway:       $Pathway $(if ($Pathway -eq 'CleanUpgrade') { if ($effectiveSafeMode) { '(Safe Mode DDU + Reboot)' } else { '(Current Session DDU)' } } else { '(In-Place)' })" -ForegroundColor Yellow
    Write-Host "  Quarantine:    $effectiveQuarantine" -ForegroundColor DarkGray
    if ($Pathway -eq "CleanUpgrade") {
        Write-Host "  Safe Mode:     $effectiveSafeMode" -ForegroundColor DarkGray
        Write-Host "  DDU Profile:   $DduProfile" -ForegroundColor DarkGray
    }
    Write-Host "  Unattended:    $effectiveUnattended" -ForegroundColor DarkGray
    Write-Host "  Install NVCPL: $effectiveInstallNvcpl" -ForegroundColor DarkGray
    Write-Host "  Auto Reboot:   $effectiveAutoReboot" -ForegroundColor DarkGray
    Write-Host "  Simulation:    $DryRun`n" -ForegroundColor DarkGray

    Write-InstallLog "Launching Install-DriverPackage.ps1 (Pathway=$Pathway, Package=$resolvedPackage, DryRun=$DryRun, SafeMode=$effectiveSafeMode, Quarantine=$effectiveQuarantine, Unattended=$effectiveUnattended, AutoReboot=$effectiveAutoReboot)"

    # 3. Execution by Pathway
    if ($Pathway -eq "CleanUpgrade" -or ($DryRun -and (Test-Path $exePath))) {
        # Coordinate Clean Upgrade (or full simulation plan) via the core engine
        if (Test-Path $exePath) {
            $cliArgs = @("install", "--package", $resolvedPackage)
            if ($Pathway -eq "CleanUpgrade") {
                $cliArgs += @("--clean", "--ddu-profile", $DduProfile)
                if ($effectiveSafeMode) { $cliArgs += "--safe-mode" } else { $cliArgs += "--no-safe-mode" }
            }
            if (-not [string]::IsNullOrWhiteSpace($PackagingProfile)) {
                $cliArgs += @("--profile", $PackagingProfile)
            }
            if ($effectiveQuarantine) { $cliArgs += "--quarantine" } else { $cliArgs += "--no-quarantine" }
            if ($effectiveAutoReboot) { $cliArgs += "--auto-reboot" } else { $cliArgs += "--no-auto-reboot" }
            if ($effectiveUnattended) { $cliArgs += "--unattended" } else { $cliArgs += "--interactive" }
            if ($effectiveInstallNvcpl) { $cliArgs += "--nvcpl" } else { $cliArgs += "--no-nvcpl" }
            if ($DryRun) { $cliArgs += "--dry-run" }

            Write-Host "[*] Handing off to core engine..." -ForegroundColor Cyan
            # Pipe to Out-Host so PowerShell waits for WinExe termination and streams stdout synchronously
            & "$exePath" @cliArgs 2>&1 | Out-Host
            $engineExit = $LASTEXITCODE
            if ($null -eq $engineExit) { $engineExit = 0 }

            if ($engineExit -ne 0) {
                Complete-Script -ExitCode $engineExit -ErrorMessage "Engine exited with error code $engineExit."
            }

            Write-Host ""
            Write-Host "================================================================" -ForegroundColor Green
            Write-Host " [+] $(if ($DryRun) { 'Simulation completed successfully!' } else { 'Operation completed successfully!' })" -ForegroundColor Green
            Write-Host "================================================================" -ForegroundColor Green
            Complete-Script -ExitCode 0
        } else {
            Complete-Script -ExitCode 1 -ErrorMessage "NVDriverInstaller.exe not found at: $exePath. Required for Safe Mode coordination."
        }
    } else {
        # Standard In-Place Installation
        if ($DryRun) {
            Write-Host "[Dry-Run] Simulating standard in-place driver installation:" -ForegroundColor Yellow
            Write-Host "  1. Would disable physical network adapters (Quarantine = $effectiveQuarantine)"
            Write-Host "  2. Would unpack and run setup.exe $(if ($effectiveUnattended) { '-s -noreboot' } else { '(Interactive)' })"
            Write-Host "  3. Would locate and provision offline NVIDIA Control Panel (AppX = $effectiveInstallNvcpl)"
            Write-Host "  4. Would re-enable physical network adapters"
            Write-Host "  5. Would restart computer (AutoReboot = $effectiveAutoReboot)"
            Complete-Script -ExitCode 0
        }

        $isTempDir = $false
        $workingDir = $resolvedPackage

        # Extract standalone .exe to temporary staging if needed
        if ((Test-Path $resolvedPackage -PathType Leaf) -and $resolvedPackage.EndsWith(".exe", [StringComparison]::OrdinalIgnoreCase)) {
            if (-not (Test-Path $sevenZip)) {
                Complete-Script -ExitCode 1 -ErrorMessage "7-Zip executable not found at: $sevenZip. Required to extract standalone .exe packages."
            }

            $isTempDir = $true
            $workingDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nv_inst_" + [guid]::NewGuid().ToString("N"))
            Write-Host "[*] Extracting standalone driver package payload..." -ForegroundColor Cyan
            Write-InstallLog "Extracting '$resolvedPackage' to '$workingDir'..."
            New-Item -ItemType Directory -Path $workingDir -Force | Out-Null

            $extractProc = Start-Process -FilePath $sevenZip -ArgumentList "x -y -bso0 -bd `"-o$workingDir`" `"$resolvedPackage`"" -Wait -PassThru -NoNewWindow
            if ($extractProc.ExitCode -ne 0 -or -not (Test-Path (Join-Path $workingDir "setup.exe"))) {
                Remove-Item -Path $workingDir -Recurse -Force -ErrorAction SilentlyContinue
                Complete-Script -ExitCode 1 -ErrorMessage "Failed to extract package payload or setup.exe was not found."
            }
            Write-Host "    -> Payload unpacked cleanly." -ForegroundColor Green
        }

        $targetExe = Join-Path $workingDir "setup.exe"
        if (-not (Test-Path $targetExe)) {
            Complete-Script -ExitCode 1 -ErrorMessage "Driver installer setup.exe not found at: $targetExe"
        }

        # Quarantine Network
        $quarantined = $false
        if ($effectiveQuarantine -and (Test-Path $quarantineScript)) {
            Write-Host "[*] Quarantining physical network adapters..." -ForegroundColor Cyan
            & "$quarantineScript" Quarantine
            $quarantined = $true
        }

        try {
            # Launch setup.exe
            $setupArgs = if ($effectiveUnattended) { "-s -noreboot" } else { "" }
            Write-Host "[*] Executing driver installer: $targetExe $setupArgs..." -ForegroundColor Yellow
            Write-Host "    Display may flicker during driver setup. Please wait..." -ForegroundColor DarkGray
            Write-InstallLog "Executing '$targetExe' with arguments: '$setupArgs'"

            if (-not [string]::IsNullOrWhiteSpace($setupArgs)) {
                $installProc = Start-Process -FilePath $targetExe -ArgumentList $setupArgs -WorkingDirectory $workingDir -Wait -PassThru
            } else {
                $installProc = Start-Process -FilePath $targetExe -WorkingDirectory $workingDir -Wait -PassThru
            }

            if ($installProc.ExitCode -eq 0 -or $installProc.ExitCode -eq 3010) {
                Write-Host "[+] NVIDIA driver setup completed successfully! (Exit code: $($installProc.ExitCode))" -ForegroundColor Green
                Write-InstallLog "NVIDIA setup process completed successfully with exit code $($installProc.ExitCode)."

                # Offline NVCPL (AppX) Provisioning
                if ($effectiveInstallNvcpl) {
                    Write-Host "[*] Searching for offline NVIDIA Control Panel (AppX)..." -ForegroundColor Cyan
                    $appxFiles = @(Get-ChildItem -Path $workingDir -Filter "*.appx" -Recurse -File -ErrorAction SilentlyContinue)
                    $appxFiles += @(Get-ChildItem -Path $workingDir -Filter "*.appxbundle" -Recurse -File -ErrorAction SilentlyContinue)

                    if ($appxFiles.Count -gt 0) {
                        $appxTarget = $appxFiles[0].FullName
                        Write-Host "  -> Found Control Panel: $($appxFiles[0].Name)" -ForegroundColor Yellow
                        try {
                            Add-AppxPackage -Path $appxTarget -ErrorAction SilentlyContinue
                            Write-Host "[+] Offline NVIDIA Control Panel installed successfully." -ForegroundColor Green
                        } catch {
                            Write-Warning "Control Panel AppX installation notice: $_"
                        }
                    } else {
                        Write-Host "  -> No offline AppX found in package (skipped)." -ForegroundColor DarkGray
                    }
                }
            } else {
                $script:lastSetupExitCode = $installProc.ExitCode
                throw "NVIDIA setup exited with error code: $($installProc.ExitCode)"
            }
        } finally {
            # Clean temporary staging
            if ($isTempDir -and (Test-Path $workingDir)) {
                Remove-Item -Path $workingDir -Recurse -Force -ErrorAction SilentlyContinue
            }

            # Restore Network
            if ($quarantined -and (Test-Path $quarantineScript)) {
                Write-Host "[*] Restoring physical network adapters..." -ForegroundColor Cyan
                & "$quarantineScript" Restore
            }
        }

        # Reboot if requested
        if ($effectiveAutoReboot) {
            Write-Host "[*] Restarting system in 10 seconds to finalize driver installation..." -ForegroundColor Yellow
            & shutdown.exe /r /t 10 /c "NVDriver Installer: Restarting after clean driver installation" /f
        }

        Write-Host ""
        Write-Host "================================================================" -ForegroundColor Green
        Write-Host " [+] Standard driver installation completed successfully!" -ForegroundColor Green
        Write-Host "================================================================" -ForegroundColor Green
        Complete-Script -ExitCode 0
    }
} catch {
    $errExit = if ($script:lastSetupExitCode) { $script:lastSetupExitCode } else { 1 }
    Complete-Script -ExitCode $errExit -ErrorMessage "$_"
}
