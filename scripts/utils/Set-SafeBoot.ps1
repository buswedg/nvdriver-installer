<#
.SYNOPSIS
    Manages Windows BCD SafeBoot Minimal configuration and timed reboots.

.DESCRIPTION
    Configures or clears Windows Boot Configuration Data (BCD) SafeBoot Minimal state,
    queries active boot flags, and coordinates scheduled system restarts.

.PARAMETER Action
    Operation to perform: 'Status', 'Enable', 'Disable', 'Reboot', or 'AbortReboot'. Default is 'Status'.

.PARAMETER DelaySeconds
    Countdown timer (in seconds) before system restarts when Action is 'Reboot'. Default is 5.

.PARAMETER Reason
    Message displayed during system reboot countdown.

.EXAMPLE
    .\Set-SafeBoot.ps1 Status
    .\Set-SafeBoot.ps1 Enable
    .\Set-SafeBoot.ps1 Disable
    .\Set-SafeBoot.ps1 Reboot -DelaySeconds 10
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("Status", "Enable", "Disable", "Reboot", "AbortReboot")]
    [string]$Action = "Status",

    [Parameter()]
    [int]$DelaySeconds = 5,

    [Parameter()]
    [string]$Reason = "NVDriver Installer: Transitioning to Safe Mode"
)

$ErrorActionPreference = "Stop"

# Elevation verification for mutating actions
$isElevated = $false
try {
    $currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $isElevated = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {
    $isElevated = $false
}

function Test-SafeBootConfigured {
    try {
        $output = & bcdedit.exe /enum '{current}' 2>$null
        foreach ($line in $output) {
            if ($line.Trim() -match "^safeboot\s+") {
                return $true
            }
        }
    } catch { }
    return $false
}

switch ($Action) {
    "Status" {
        $isArmed = Test-SafeBootConfigured
        Write-Host "`n[*] Windows BCD SafeBoot Status:" -ForegroundColor Cyan
        if ($isArmed) {
            Write-Host "  [!] SafeBoot Minimal is currently ARMED on {current}." -ForegroundColor Yellow
            Write-Host "      Next system reboot will enter Windows Safe Mode." -ForegroundColor Yellow
        } else {
            Write-Host "  [+] SafeBoot is NOT configured. System will reboot into Normal Windows." -ForegroundColor Green
        }
        exit $(if ($isArmed) { 0 } else { 0 })
    }

    "Enable" {
        if (-not $isElevated) {
            Write-Error "Administrator elevation required to modify BCD SafeBoot configuration."
            exit 1
        }

        Write-Host "[*] Configuring BCD: Setting {current} safeboot Minimal..." -ForegroundColor Cyan
        & bcdedit.exe /set '{current}' safeboot Minimal | Out-Null

        if (Test-SafeBootConfigured) {
            Write-Host "[+] BCD SafeBoot Minimal successfully armed." -ForegroundColor Green
            exit 0
        } else {
            Write-Error "Failed to verify BCD SafeBoot configuration."
            exit 1
        }
    }

    "Disable" {
        if (-not $isElevated) {
            Write-Error "Administrator elevation required to modify BCD SafeBoot configuration."
            exit 1
        }

        Write-Host "[*] Clearing BCD SafeBoot configuration..." -ForegroundColor Cyan
        & bcdedit.exe /deletevalue '{current}' safeboot 2>$null | Out-Null
        & bcdedit.exe /deletevalue '{default}' safeboot 2>$null | Out-Null
        & bcdedit.exe /deletevalue safeboot 2>$null | Out-Null

        if (-not (Test-SafeBootConfigured)) {
            Write-Host "[+] BCD SafeBoot successfully cleared. Normal boot restored." -ForegroundColor Green
            exit 0
        } else {
            Write-Warning "SafeBoot entry could not be completely removed or was not present."
            exit 0
        }
    }

    "Reboot" {
        if (-not $isElevated) {
            Write-Error "Administrator elevation required to initiate system restart."
            exit 1
        }

        Write-Host "[*] Scheduling system restart in $DelaySeconds second(s)..." -ForegroundColor Yellow
        Write-Host "    Reason: $Reason" -ForegroundColor DarkGray
        & shutdown.exe /r /t $DelaySeconds /c "$Reason" /f
        exit 0
    }

    "AbortReboot" {
        Write-Host "[*] Aborting scheduled restart..." -ForegroundColor Cyan
        & shutdown.exe /a 2>$null
        Write-Host "[+] Restart aborted." -ForegroundColor Green
        exit 0
    }
}
