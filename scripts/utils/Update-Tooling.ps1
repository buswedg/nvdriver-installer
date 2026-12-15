<#
.SYNOPSIS
    Downloads, installs, or updates portable tooling (DDU and 7-Zip) for NVDriver Installer.

.DESCRIPTION
    Provides automated downloading and staging of Display Driver Uninstaller (DDU) and 7-Zip CLI/SFX
    modules into the local tools/ directory without requiring system-wide installation.

.PARAMETER Tool
    Which tool to target: 'All', 'Ddu', or 'SevenZip'. Default is 'All'.

.PARAMETER Action
    Operation to perform: 'Install' (download and stage) or 'CheckUpdate' (query latest versions). Default is 'Install'.

.PARAMETER ToolsDir
    Root directory for portable tooling. Defaults to 'tools' relative to application root.

.PARAMETER ResultFile
    Optional file path to output structured JSON result (used by the GUI to detect update availability).

.EXAMPLE
    .\Update-Tooling.ps1 -Tool All
    .\Update-Tooling.ps1 -Tool Ddu -Action CheckUpdate
    .\Update-Tooling.ps1 -Tool SevenZip -Action Install
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("All", "Ddu", "SevenZip")]
    [string]$Tool = "All",

    [Parameter()]
    [ValidateSet("Install", "CheckUpdate")]
    [string]$Action = "Install",

    [Parameter()]
    [string]$ToolsDir = "",

    [Parameter()]
    [string]$ResultFile = ""
)

$ErrorActionPreference = "Stop"

# Force TLS 1.2 / TLS 1.3 safely across .NET Framework & Core
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor 3072 -bor 12288
} catch {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
}

# 1. Resolve Tools Directory
if ([string]::IsNullOrWhiteSpace($ToolsDir)) {
    $appDir = Resolve-Path (Join-Path $PSScriptRoot "..\..") -ErrorAction SilentlyContinue
    if (-not $appDir) { $appDir = (Get-Location).Path }
    $ToolsDir = Join-Path $appDir "tools"
}

$dduDir = Join-Path $ToolsDir "ddu"
$sevenZipDir = Join-Path $ToolsDir "7z"

function Get-DduLocalVersion {
    $exe = Join-Path $dduDir "Display Driver Uninstaller.exe"
    if (Test-Path $exe) {
        try {
            $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
            return ($info.ProductVersion, $info.FileVersion | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1).Trim()
        } catch { }
    }
    return $null
}

function Get-SevenZipLocalVersion {
    $exe = Join-Path $sevenZipDir "7z.exe"
    if (Test-Path $exe) {
        try {
            $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
            return ($info.ProductVersion, $info.FileVersion | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1).Trim()
        } catch { }
    }
    return $null
}

function Invoke-DduUpdateCheck {
    Write-Host "[*] Checking latest Display Driver Uninstaller (DDU) release from Wagnardsoft..." -ForegroundColor Cyan
    $localVer = Get-DduLocalVersion
    $remoteVer = $null
    try {
        $txt = (Invoke-RestMethod -Uri "https://www.wagnardsoft.com/DDU/currentversion2.txt" -UserAgent "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -TimeoutSec 10).Trim()
        if ($txt -match '^\d+(\.\d+)+$') { $remoteVer = $txt }
    } catch {
        Write-Warning "Could not reach Wagnardsoft version endpoint: $_"
    }

    $isNewer = $false
    if ($remoteVer) {
        Write-Host "    Current Local Version:   $(if ($localVer) { "v$localVer" } else { "Not installed" })" -ForegroundColor Gray
        Write-Host "    Latest Remote Version:  v$remoteVer" -ForegroundColor Gray

        if (-not $localVer) {
            $isNewer = $true
        } else {
            try {
                $vLocal = [version]($localVer -replace '[^\d.]', '')
                $vRemote = [version]($remoteVer -replace '[^\d.]', '')
                if ($vRemote -gt $vLocal) { $isNewer = $true }
            } catch {
                if ($remoteVer -ne $localVer) { $isNewer = $true }
            }
        }

        if ($isNewer) {
            Write-Host "    [!] Update available for DDU: v$remoteVer" -ForegroundColor Yellow
        } else {
            Write-Host "    [+] DDU is up to date (v$localVer)." -ForegroundColor Green
        }
    }

    return [PSCustomObject]@{
        tool = "Ddu"
        localVersion = $localVer
        remoteVersion = $remoteVer
        isUpdateAvailable = $isNewer
    }
}

function Invoke-SevenZipUpdateCheck {
    Write-Host "[*] Checking latest 7-Zip release from GitHub..." -ForegroundColor Cyan
    $localVer = Get-SevenZipLocalVersion
    $remoteVer = $null
    try {
        $headers = @{ "User-Agent" = "NVDriverInstaller/1.0" }
        $resp = Invoke-RestMethod -Uri "https://api.github.com/repos/ip7z/7zip/releases/latest" -Headers $headers -TimeoutSec 10
        if ($resp.tag_name -match '\d+(\.\d+)+') {
            $remoteVer = $Matches[0]
        }
    } catch {
        Write-Warning "Could not reach GitHub 7-Zip release endpoint: $_"
    }

    $isNewer = $false
    if ($remoteVer) {
        Write-Host "    Current Local Version:   $(if ($localVer) { "v$localVer" } else { "Not installed" })" -ForegroundColor Gray
        Write-Host "    Latest Remote Version:  v$remoteVer" -ForegroundColor Gray

        if (-not $localVer) {
            $isNewer = $true
        } else {
            try {
                $vLocal = [version]($localVer -replace '[^\d.]', '')
                $vRemote = [version]($remoteVer -replace '[^\d.]', '')
                if ($vRemote -gt $vLocal) { $isNewer = $true }
            } catch {
                if ($remoteVer -ne $localVer) { $isNewer = $true }
            }
        }

        if ($isNewer) {
            Write-Host "    [!] Update available for 7-Zip: v$remoteVer" -ForegroundColor Yellow
        } else {
            Write-Host "    [+] 7-Zip is up to date (v$localVer)." -ForegroundColor Green
        }
    }

    return [PSCustomObject]@{
        tool = "SevenZip"
        localVersion = $localVer
        remoteVersion = $remoteVer
        isUpdateAvailable = $isNewer
    }
}

function Install-DduTool {
    Write-Host "`n================================================================" -ForegroundColor Cyan
    Write-Host "     Installing Display Driver Uninstaller (DDU) Portable       " -ForegroundColor Cyan
    Write-Host "================================================================`n" -ForegroundColor Cyan

    $version = "18.1.6.2"
    try {
        $remote = (Invoke-RestMethod -Uri "https://www.wagnardsoft.com/DDU/currentversion2.txt" -UserAgent "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -TimeoutSec 10).Trim()
        if ($remote -match '^\d+(\.\d+)+$') { $version = $remote }
    } catch { }

    $downloadUrl = "https://download.wagnardsoft.com/DDU/DDU%20v$version.exe"
    $tempSfx = Join-Path ([System.IO.Path]::GetTempPath()) "DDU_v$version.exe"

    Write-Host "[1/3] Downloading DDU v$version..." -ForegroundColor Yellow
    Write-Host "      URL: $downloadUrl" -ForegroundColor DarkGray
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    $dlSuccess = $false
    if ($curlCmd) {
        try {
            & $curlCmd.Source -fL -s -S -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" --retry 2 -o $tempSfx $downloadUrl
            if ($LASTEXITCODE -eq 0 -and (Test-Path $tempSfx) -and (Get-Item $tempSfx).Length -gt 0) {
                $dlSuccess = $true
            }
        } catch { }
    }
    if (-not $dlSuccess) {
        $prevProgress = $global:ProgressPreference
        $global:ProgressPreference = 'SilentlyContinue'
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $tempSfx -UserAgent "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -UseBasicParsing
        } finally {
            $global:ProgressPreference = $prevProgress
        }
    }

    Write-Host "[2/3] Extracting portable DDU package..." -ForegroundColor Yellow
    $tempExtract = Join-Path ([System.IO.Path]::GetTempPath()) ("ddu_unpack_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempExtract -Force | Out-Null

    try {
        $sfxProc = Start-Process -FilePath $tempSfx -ArgumentList "-y -o`"$tempExtract`"" -Wait -PassThru -WindowStyle Hidden
        if ($sfxProc.ExitCode -ne 0) { throw "SFX extraction failed with code $($sfxProc.ExitCode)" }

        $extractedFolder = Get-ChildItem -Path $tempExtract -Directory | Select-Object -First 1
        $sourceDir = if ($extractedFolder) { $extractedFolder.FullName } else { $tempExtract }

        Write-Host "[3/3] Staging into '$dduDir'..." -ForegroundColor Yellow
        if (-not (Test-Path $dduDir)) { New-Item -ItemType Directory -Path $dduDir -Force | Out-Null }
        Copy-Item -Path (Join-Path $sourceDir "*") -Destination $dduDir -Recurse -Force

        Write-Host "[+] DDU v$version installed successfully in '$dduDir'." -ForegroundColor Green
    } finally {
        Remove-Item -Path $tempSfx -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Install-SevenZipTool {
    Write-Host "`n================================================================" -ForegroundColor Cyan
    Write-Host "       Installing 7-Zip CLI & SFX Portable Tooling              " -ForegroundColor Cyan
    Write-Host "================================================================`n" -ForegroundColor Cyan

    $version = "26.05"
    try {
        $headers = @{ "User-Agent" = "NVDriverInstaller/1.0" }
        $resp = Invoke-RestMethod -Uri "https://api.github.com/repos/ip7z/7zip/releases/latest" -Headers $headers -TimeoutSec 10
        if ($resp.tag_name -match '\d+(\.\d+)+') { $version = $Matches[0] }
    } catch { }

    $verDigits = $version -replace '\.', ''
    $downloadUrl = "https://github.com/ip7z/7zip/releases/download/$version/7z$verDigits-x64.exe"
    $tempInstaller = Join-Path ([System.IO.Path]::GetTempPath()) "7z$verDigits-x64.exe"

    Write-Host "[1/3] Downloading 7-Zip v$version official package..." -ForegroundColor Yellow
    Write-Host "      URL: $downloadUrl" -ForegroundColor DarkGray
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    $dlSuccess = $false
    if ($curlCmd) {
        try {
            & $curlCmd.Source -fL -s -S -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" --retry 2 -o $tempInstaller $downloadUrl
            if ($LASTEXITCODE -eq 0 -and (Test-Path $tempInstaller) -and (Get-Item $tempInstaller).Length -gt 0) {
                $dlSuccess = $true
            }
        } catch { }
    }
    if (-not $dlSuccess) {
        $prevProgress = $global:ProgressPreference
        $global:ProgressPreference = 'SilentlyContinue'
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $tempInstaller -UserAgent "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -UseBasicParsing
        } finally {
            $global:ProgressPreference = $prevProgress
        }
    }

    Write-Host "[2/3] Extracting CLI and SFX modules..." -ForegroundColor Yellow
    if (-not (Test-Path $sevenZipDir)) { New-Item -ItemType Directory -Path $sevenZipDir -Force | Out-Null }

    $tarExe = Join-Path $env:SystemRoot "System32\tar.exe"
    $extracted = $false

    if (Test-Path $tarExe) {
        $tarProc = Start-Process -FilePath $tarExe -ArgumentList "-xf `"$tempInstaller`" -C `"$sevenZipDir`" 7z.exe 7z.dll 7z.sfx 7zCon.sfx" -Wait -PassThru -WindowStyle Hidden
        if ($tarProc.ExitCode -eq 0 -and (Test-Path (Join-Path $sevenZipDir "7z.exe"))) {
            $extracted = $true
        }
    }

    if (-not $extracted) {
        Write-Host "  -> Running silent extraction fallback..." -ForegroundColor DarkGray
        $proc = Start-Process -FilePath $tempInstaller -ArgumentList "/S /D=$sevenZipDir" -Wait -PassThru -NoNewWindow
        if ($proc.ExitCode -ne 0) { throw "7-Zip installation exited with code $($proc.ExitCode)" }
    }

    Remove-Item -Path $tempInstaller -Force -ErrorAction SilentlyContinue
    Write-Host "[+] 7-Zip v$version CLI & SFX tooling staged cleanly in '$sevenZipDir'." -ForegroundColor Green
}

# Main Execution Flow
try {
    if ($Action -eq "CheckUpdate") {
        $results = @()
        if ($Tool -in @("All", "Ddu")) { $results += (Invoke-DduUpdateCheck) }
        if ($Tool -in @("All", "SevenZip")) { $results += (Invoke-SevenZipUpdateCheck) }

        if (-not [string]::IsNullOrWhiteSpace($ResultFile)) {
            $primary = if ($results.Count -eq 1) { $results[0] } else { $results }
            $primary | ConvertTo-Json -Depth 3 | Set-Content -Path $ResultFile -Force -Encoding UTF8
        }
        exit 0
    } else {
        # Install
        if ($Tool -in @("All", "Ddu")) { Install-DduTool }
        if ($Tool -in @("All", "SevenZip")) { Install-SevenZipTool }
        exit 0
    }
} catch {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host " [!] Tooling operation failed: $_" -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red
    if ([Environment]::UserInteractive) {
        try { Read-Host "Press Enter to close this window..." } catch { }
    }
    exit 1
}
