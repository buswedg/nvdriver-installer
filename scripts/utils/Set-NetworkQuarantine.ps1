<#
.SYNOPSIS
    Isolates or restores physical network adapters to prevent Windows Update driver interference.

.DESCRIPTION
    Snapshots active physical network interfaces, disables them during display driver replacement
    to block Windows Update from automatically downloading generic display drivers, and restores
    them cleanly upon completion.

.PARAMETER Action
    Operation to perform: 'Quarantine', 'Restore', or 'Status'. Default is 'Status'.

.PARAMETER StateFile
    Path to the JSON snapshot file storing adapter state. Defaults to 'network_state.json' in app root.

.PARAMETER PassThru
    Outputs raw adapter objects or structured JSON for consumption by parent applications.

.EXAMPLE
    .\Set-NetworkQuarantine.ps1 Quarantine
    .\Set-NetworkQuarantine.ps1 Restore
    .\Set-NetworkQuarantine.ps1 Status
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("Quarantine", "Restore", "Status")]
    [string]$Action = "Status",

    [Parameter()]
    [string]$StateFile = "",

    [Parameter()]
    [switch]$PassThru
)

$ErrorActionPreference = "Stop"

# 1. Resolve State File Path (default: app root network_state.json)
if ([string]::IsNullOrWhiteSpace($StateFile)) {
    $appDir = Resolve-Path (Join-Path $PSScriptRoot "..\..") -ErrorAction SilentlyContinue
    if (-not $appDir) { $appDir = (Get-Location).Path }
    $StateFile = Join-Path $appDir "network_state.json"
}

# 2. Elevation Verification for mutating actions
$isElevated = $false
try {
    $currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $isElevated = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {
    $isElevated = $false
}

if ($Action -in @("Quarantine", "Restore") -and -not $isElevated) {
    Write-Error "Administrator elevation is required to enable or disable network adapters. Please run in an elevated terminal."
    exit 1
}

# 3. Helper to query physical adapters
function Get-PhysicalAdapters {
    try {
        return @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object Name, InterfaceDescription, Status, InterfaceAdminStatus, MacAddress)
    } catch {
        # Fallback via WMI if NetAdapter module is restricted
        $list = @()
        try {
            $wmi = Get-CimInstance -Namespace "root\StandardCimv2" -ClassName "MSFT_NetAdapter" -Filter "HardwareInterface = True" -ErrorAction SilentlyContinue
            foreach ($item in $wmi) {
                $adminStatus = if ($item.InterfaceAdminStatus -eq 1) { "Up" } else { "Down" }
                $opStatus = if ($item.InterfaceOperationalStatus -eq 1) { "Up" } else { "Disconnected" }
                $list += [PSCustomObject]@{
                    Name = $item.Name
                    InterfaceDescription = $item.InterfaceDescription
                    Status = $opStatus
                    InterfaceAdminStatus = $adminStatus
                    MacAddress = $item.PermanentAddress
                }
            }
        } catch { }
        return $list
    }
}

# 4. Action Execution
switch ($Action) {
    "Status" {
        $adapters = @(Get-PhysicalAdapters)
        if ($PassThru) {
            $adapters
        } else {
            Write-Host "`n[*] Physical Network Adapters ($($adapters.Count) detected):" -ForegroundColor Cyan
            if ($adapters.Count -eq 0) {
                Write-Host "  No physical network adapters found." -ForegroundColor Yellow
            } else {
                $adapters | Format-Table -Property Name, Status, InterfaceAdminStatus, InterfaceDescription -AutoSize
            }
            if (Test-Path $StateFile) {
                Write-Host "  [!] Active quarantine snapshot file detected: $StateFile" -ForegroundColor Yellow
            }
        }
        exit 0
    }

    "Quarantine" {
        $adapters = Get-PhysicalAdapters
        $active = @($adapters | Where-Object { $_.InterfaceAdminStatus -eq 1 -or $_.InterfaceAdminStatus -eq "Up" -or $_.Status -eq "Up" })

        if ($active.Count -eq 0) {
            Write-Host "[*] No active physical network adapters to quarantine." -ForegroundColor Yellow
            exit 0
        }

        $snapshotEntries = @($active | ForEach-Object {
            [PSCustomObject]@{
                Name                 = $_.Name
                InterfaceDescription = $_.InterfaceDescription
                MacAddress           = $_.MacAddress
                AdminStatus          = "Up"
                Status               = "$($_.Status)"
                IsPhysical           = $true
            }
        })
        $snapshotJson = ConvertTo-Json -InputObject $snapshotEntries -Depth 3
        [System.IO.File]::WriteAllText($StateFile, $snapshotJson, [System.Text.Encoding]::UTF8)

        $quarantined = @()
        foreach ($adapter in $active) {
            try {
                Disable-NetAdapter -Name $adapter.Name -Confirm:$false -ErrorAction Stop
                $quarantined += $adapter.Name
            } catch {
                Write-Warning "Failed to disable adapter '$($adapter.Name)': $_"
            }
        }

        $namesList = $quarantined -join ", "
        Write-Host "[-] Quarantined $($quarantined.Count) physical adapter(s): $namesList" -ForegroundColor Yellow
        if ($PassThru) { $quarantined }
        exit 0
    }

    "Restore" {
        $targetNames = @()

        if (Test-Path $StateFile) {
            try {
                $raw = @(Get-Content -Path $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json)
                $targetNames = @($raw | Where-Object {
                    $null -eq $_.AdminStatus -or $_.AdminStatus -eq "Up"
                } | ForEach-Object { $_.Name } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            } catch {
                Write-Warning "Could not read snapshot file ($StateFile): $_. Falling back to all disabled physical adapters."
            }
        }

        if ($targetNames.Count -eq 0) {
            $current = Get-PhysicalAdapters
            $targetNames = @($current | Where-Object { $_.InterfaceAdminStatus -ne 1 -and $_.InterfaceAdminStatus -ne "Up" } | ForEach-Object { $_.Name })
        }

        if ($targetNames.Count -eq 0) {
            Write-Host "[*] No quarantined adapters need restoration." -ForegroundColor Yellow
            if (Test-Path $StateFile) { Remove-Item -Path $StateFile -Force -ErrorAction SilentlyContinue }
            exit 0
        }

        $restored = @()
        foreach ($name in $targetNames) {
            try {
                Enable-NetAdapter -Name $name -Confirm:$false -ErrorAction Stop
                $restored += $name
            } catch {
                Write-Warning "Failed to enable adapter '$name': $_"
            }
        }

        if (Test-Path $StateFile) {
            Remove-Item -Path $StateFile -Force -ErrorAction SilentlyContinue
        }

        $namesList = $restored -join ", "
        Write-Host "[+] Restored $($restored.Count) physical adapter(s): $namesList" -ForegroundColor Green
        if ($PassThru) { $restored }
        exit 0
    }
}
