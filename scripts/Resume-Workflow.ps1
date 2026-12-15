<#
.SYNOPSIS
    Visible interactive resume handler for NVDriver Installer multi-boot Clean Upgrade workflows.

.DESCRIPTION
    Launched asynchronously via Windows RunOnce after rebooting into Safe Mode (for DDU cleanup)
    or returning to Normal Mode (for clean NVIDIA driver installation). Running detached from
    RunOnce allows explorer.exe to load the desktop immediately (preventing blank screens)
    while displaying a visible foreground progress console.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = "Continue"

# 1. Resolve Application Root and Executable
$appDir = (Resolve-Path (Join-Path $PSScriptRoot "..") -ErrorAction SilentlyContinue).Path
if (-not $appDir) { $appDir = Split-Path -Parent $PSScriptRoot }
$exePath = Join-Path $appDir "NVDriverInstaller.exe"

if (-not (Test-Path -LiteralPath $exePath)) {
    Write-Host "[!] Fatal Error: NVDriverInstaller.exe not found at: $exePath" -ForegroundColor Red
    try { Read-Host "Press Enter to close this window..." } catch { }
    exit 1
}

# 2. Ensure Administrator Elevation
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "[*] Requesting Administrator privileges to resume driver upgrade workflow..." -ForegroundColor Yellow
    $elevArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Normal -File `"$($MyInvocation.MyCommand.Path)`""
    try {
        $proc = Start-Process -FilePath "powershell.exe" -ArgumentList $elevArgs -Verb RunAs -PassThru -Wait
        exit $proc.ExitCode
    } catch {
        Write-Host "[!] Administrator elevation was denied or failed: $_" -ForegroundColor Red
        try { Read-Host "Press Enter to close this window..." } catch { }
        exit 1
    }
}

# 3. Bring Console Window to Foreground
try {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ConsoleWin {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@ -ErrorAction SilentlyContinue
    $hwnd = [ConsoleWin]::GetConsoleWindow()
    if ($hwnd -ne [IntPtr]::Zero) {
        [void][ConsoleWin]::ShowWindow($hwnd, 5)
        [void][ConsoleWin]::SetForegroundWindow($hwnd)
    }
} catch { }

Set-Location -LiteralPath $appDir

# 4. Detect Safe Mode vs Normal Mode
$isSafeMode = [bool]$env:SAFEBOOT_OPTION
if (-not $isSafeMode) {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        if ([System.Windows.Forms.SystemInformation]::BootMode -ne [System.Windows.Forms.BootMode]::Normal) {
            $isSafeMode = $true
        }
    } catch { }
}

if ($isSafeMode) {
    try { $host.UI.RawUI.WindowTitle = "NVDriver Installer - Safe Mode DDU Cleanup" } catch { }
} else {
    try { $host.UI.RawUI.WindowTitle = "NVDriver Installer - Driver Installation Phase" } catch { }
    # Give Windows desktop shell a moment to finish initializing before launching setup GUI
    Start-Sleep -Seconds 2
}

# 5. Execute NVDriverInstaller.exe --resume and stream output live
& "$exePath" --resume 2>&1 | Out-Host
$exitCode = $LASTEXITCODE
if ($null -eq $exitCode) { $exitCode = 0 }

if ($exitCode -ne 0) {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host " [!] Resume phase ended with errors (Exit code: $exitCode)." -ForegroundColor Red
    Write-Host "     Check logs\install.log for details." -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host ""
    try { Read-Host "Press Enter to close this window..." } catch { }
    exit $exitCode
}

if ($isSafeMode) {
    Start-Sleep -Seconds 5
} else {
    Start-Sleep -Seconds 3
}

exit 0
