<#
.SYNOPSIS
    Configures and executes a silent Display Driver Uninstaller (DDU) driver cleanup.

.DESCRIPTION
    Applies cleanup preferences from a profile preset to DDU's Settings.xml, optionally
    quarantines physical network adapters, and launches DDU with silent automation flags.

.PARAMETER Profile
    Name of the DDU cleanup profile ("standard", "deep", "minimal", "notebook") or full path to a profile TOML.

.PARAMETER DduPath
    Path to Display Driver Uninstaller.exe. Defaults to tools/ddu/ relative to application root.

.PARAMETER QuarantineNetwork
    Temporarily disables physical network adapters during cleanup to block Windows Update interference.

.PARAMETER DryRun
    Simulates cleanup parameters and logs planned settings without launching DDU.

.EXAMPLE
    .\Invoke-DduWipe.ps1 -Profile standard
    .\Invoke-DduWipe.ps1 -Profile deep -QuarantineNetwork
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Profile = "standard",

    [Parameter()]
    [string]$DduPath = "",

    [Parameter()]
    [switch]$QuarantineNetwork,

    [Parameter()]
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

# 1. Resolve Application Root and DDU Path
$appDir = Resolve-Path (Join-Path $PSScriptRoot "..\..") -ErrorAction SilentlyContinue
if (-not $appDir) { $appDir = (Get-Location).Path }

if ([string]::IsNullOrWhiteSpace($DduPath)) {
    $DduPath = Join-Path $appDir "tools\ddu\Display Driver Uninstaller.exe"
}

if (-not (Test-Path $DduPath)) {
    Write-Error "Display Driver Uninstaller executable not found at: $DduPath`nPlease download DDU using Update-Tooling.ps1 first."
    exit 1
}

# 2. Resolve Profile TOML
$profilePath = $Profile
if (-not (Test-Path $profilePath)) {
    $candidate = Join-Path $appDir "profiles\ddu\$Profile.toml"
    if (Test-Path $candidate) {
        $profilePath = $candidate
    }
}

Write-Host "`n================================================================" -ForegroundColor Cyan
Write-Host "       Display Driver Uninstaller (DDU) Silent Execution        " -ForegroundColor Cyan
Write-Host "================================================================`n" -ForegroundColor Cyan
Write-Host "  Profile:      $Profile $(if (Test-Path $profilePath) { "($profilePath)" })" -ForegroundColor Yellow
Write-Host "  Executable:   $DduPath" -ForegroundColor DarkGray
Write-Host "  Simulation:   $(if ($DryRun) { "YES (Dry Run)" } else { "NO (Live Wipe)" })" -ForegroundColor DarkGray
Write-Host ""

# 2.5 Verify Administrator Elevation for live wipe
if (-not $DryRun) {
    $currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Error "Administrator elevation is required to execute Display Driver Uninstaller."
        exit 1
    }
}

# 3. Parse DDU TOML cliFlags & settings -> DDU's canonical Settings.xml schema
$dduRoot = Split-Path -Parent $DduPath
$settingsDir = Join-Path $dduRoot "settings"
if (-not (Test-Path $settingsDir)) { New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null }
$settingsXmlPath = Join-Path $settingsDir "Settings.xml"

# Default DDU Flags
$cliFlags = @("-Silent", "-NoRestorePoint", "-PreventWinUpdate", "-CleanNvidia")

$canonicalMap = @{
    "removenavidiadirs"    = "RemoveNvidiaDirs"
    "removenidiadirs"      = "RemoveNvidiaDirs"
    "removenvidiadirs"     = "RemoveNvidiaDirs"
    "remove3dtvplay"       = "Remove3DTVPlay"
    "removegfe"            = "RemoveGFE"
    "removenvbroadcast"    = "RemoveNVBROADCAST"
    "removenvcp"           = "RemoveNVCP"
    "removenvidiacache"    = "RemoveNvidiaCache"
    "removephysx"          = "RemovePhysX"
    "removeaudiobus"       = "RemoveAudioBus"
    "removemonitors"       = "RemoveMonitors"
    "removevulkan"         = "RemoveVulkan"
    "savelogs"             = "SaveLogs"
    "preventwinupdate"     = "PreventWinUpdate"
    "createrestorepoint"   = "CreateRestorePoint"
    "showoffer"            = "ShowOffer"
    "enablesafemodedialog" = "EnableSafeModeDialog"
}

if (Test-Path $profilePath) {
    try {
        $tomlLines = Get-Content -Path $profilePath
        $inSettings = $false
        $inCliFlags = $false
        $parsedFlags = [System.Collections.Generic.List[string]]::new()
        $xmlPairs = @{}

        foreach ($line in $tomlLines) {
            $trimmed = $line.Trim()
            if ($trimmed.StartsWith("#") -or [string]::IsNullOrWhiteSpace($trimmed)) { continue }

            if ($trimmed -match '^(?:cliFlags|cli_flags)\s*=\s*\[(.*)') {
                $rest = $Matches[1]
                foreach ($m in [regex]::Matches($rest, '["'']([^"'']+)["'']')) {
                    $parsedFlags.Add($m.Groups[1].Value)
                }
                if (-not $rest.Contains(']')) { $inCliFlags = $true }
                continue
            }
            if ($inCliFlags) {
                foreach ($m in [regex]::Matches($trimmed, '["'']([^"'']+)["'']')) {
                    $parsedFlags.Add($m.Groups[1].Value)
                }
                if ($trimmed.Contains(']')) { $inCliFlags = $false }
                continue
            }

            if ($trimmed -match "^\[settings\]") { $inSettings = $true; continue }
            if ($trimmed.StartsWith("[")) { $inSettings = $false; continue }

            if ($inSettings -and $trimmed -match "^([a-zA-Z0-9_]+)\s*=\s*(.+)$") {
                $rawKey = $Matches[1]
                $lookup = $rawKey.Replace("_", "").ToLowerInvariant()
                $k = if ($canonicalMap.ContainsKey($lookup)) { $canonicalMap[$lookup] } else { $rawKey }
                $v = $Matches[2].Trim().Trim('"').Trim("'")
                if ($v -eq "true") { $v = "True" }
                elseif ($v -eq "false") { $v = "False" }
                $xmlPairs[$k] = $v
            }
        }

        if ($parsedFlags.Count -gt 0) {
            $cliFlags = $parsedFlags.ToArray()
        }

        if ($xmlPairs.Count -gt 0 -and -not $DryRun) {
            [xml]$doc = if (Test-Path -LiteralPath $settingsXmlPath) {
                Get-Content -LiteralPath $settingsXmlPath -Encoding UTF8 -Raw
            } else {
                '<?xml version="1.0" encoding="utf-8"?><DisplayDriverUninstaller Version="18.1.6.2"><Settings /></DisplayDriverUninstaller>'
            }

            $root = $doc.DocumentElement
            $settingsNode = $root.SelectSingleNode("Settings")
            if (-not $settingsNode) {
                $settingsNode = $doc.CreateElement("Settings")
                [void]$root.AppendChild($settingsNode)
            }

            foreach ($entry in $xmlPairs.GetEnumerator()) {
                $existing = $null
                foreach ($child in $settingsNode.ChildNodes) {
                    if ($child.NodeType -eq [System.Xml.XmlNodeType]::Element -and $child.LocalName.Equals($entry.Key, [StringComparison]::OrdinalIgnoreCase)) {
                        $existing = $child
                        break
                    }
                }
                if (-not $existing) {
                    $existing = $doc.CreateElement($entry.Key)
                    [void]$settingsNode.AppendChild($existing)
                }
                $existing.InnerText = $entry.Value
            }

            $doc.Save($settingsXmlPath)
            Write-Host "[+] Configured DDU Settings.xml ($($xmlPairs.Count) settings applied)." -ForegroundColor Green
        }
    } catch {
        Write-Warning "Could not parse TOML profile settings: $_. Proceeding with existing Settings.xml."
    }
}

if ($DryRun) {
    Write-Host "[Dry-Run] Would execute: `"$DduPath`" $($cliFlags -join ' ')" -ForegroundColor Yellow
    exit 0
}

# 4. Quarantine Network if requested
$quarantined = $false
if ($QuarantineNetwork) {
    $quarantineScript = Join-Path $PSScriptRoot "Set-NetworkQuarantine.ps1"
    if (Test-Path $quarantineScript) {
        Write-Host "[*] Quarantining physical network adapters..." -ForegroundColor Cyan
        & "$quarantineScript" Quarantine
        $quarantined = $true
    }
}

try {
    Write-Host "[*] Executing Display Driver Uninstaller (Profile: $Profile)..." -ForegroundColor Cyan
    Write-Host "    Display may flicker during driver removal. Please wait..." -ForegroundColor DarkGray
    $proc = Start-Process -FilePath $DduPath -ArgumentList ($cliFlags -join " ") -Wait -PassThru -NoNewWindow
    if ($proc.ExitCode -eq 0) {
        Write-Host "[+] DDU completed driver cleanup successfully!" -ForegroundColor Green
    } else {
        Write-Warning "DDU exited with non-zero exit code: $($proc.ExitCode)"
    }
} finally {
    if ($quarantined) {
        $quarantineScript = Join-Path $PSScriptRoot "Set-NetworkQuarantine.ps1"
        if (Test-Path $quarantineScript) {
            Write-Host "[*] Restoring physical network adapters..." -ForegroundColor Cyan
            & "$quarantineScript" Restore
        }
    }
}

exit 0
