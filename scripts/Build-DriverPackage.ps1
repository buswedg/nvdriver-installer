<#
.SYNOPSIS
    Downloads, debloats, and packages NVIDIA graphics drivers into clean standalone executables or directories.

.DESCRIPTION
    Extracts official NVIDIA DCH installer packages, strips telemetry endpoints, telemetry plugins,
    GeForce Experience, and unselected subcomponents according to a packaging profile TOML, sanitizes
    the installer manifests (setup.cfg), and compiles a clean standalone SFX installer.

.PARAMETER SourcePackage
    Path to an existing raw NVIDIA installer executable, or a direct download URL.

.PARAMETER Profile
    Name of the packaging profile ("standard", "notebook", "minimal", "deep") or path to a profile TOML.

.PARAMETER OutputDir
    Destination folder for clean packages. Defaults to 'packages/clean' in application root.

.PARAMETER OutputFormat
    Format of the generated package: 'SfxExecutable' (standalone .exe) or 'Directory' (unpacked folder). Default is 'SfxExecutable'.

.PARAMETER ForceCleanInstall
    Forces clean installation flag inside setup.cfg manifest regardless of profile default.

.PARAMETER DisableTelemetry
    Removes telemetry plugins from Display.NvContainer. Default is $true.

.PARAMETER SevenZipPath
    Path to 7z.exe. Auto-resolved to tools/7z/7z.exe if omitted.

.PARAMETER SfxStubPath
    Path to 7z.sfx stub module. Auto-resolved to tools/7z/7z.sfx if omitted.

.EXAMPLE
    .\Build-DriverPackage.ps1 -SourcePackage "packages\raw\NVIDIA_560.94_Setup.exe" -Profile "standard"
    .\Build-DriverPackage.ps1 -SourcePackage "packages\raw\NVIDIA_560.94_Setup.exe" -Profile "minimal" -OutputFormat Directory
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$SourcePackage,

    [Parameter()]
    [string]$Profile = "standard",

    [Parameter()]
    [string]$OutputDir = "",

    [Parameter()]
    [ValidateSet("SfxExecutable", "Directory")]
    [string]$OutputFormat = "SfxExecutable",

    [Parameter()]
    [switch]$ForceCleanInstall,

    [Parameter()]
    [switch]$DisableTelemetry = $true,

    [Parameter()]
    [switch]$NoDisableTelemetry,

    [Parameter()]
    [string]$DriverType = "",

    [Parameter()]
    [string]$SevenZipPath = "",

    [Parameter()]
    [string]$SfxStubPath = "",

    [Parameter()]
    [switch]$PauseOnExit
)

$ErrorActionPreference = "Stop"
$effectiveDisableTelemetry = [bool]$DisableTelemetry -and -not $NoDisableTelemetry

# 1. Resolve Application and Tool Directories
$appDir = Resolve-Path (Join-Path $PSScriptRoot "..") -ErrorAction SilentlyContinue
if (-not $appDir) { $appDir = (Get-Location).Path }

$logDir = Join-Path $appDir "logs"
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$buildLog = Join-Path $logDir "build.log"

function Write-BuildLog {
    param([string]$Message)
    $ts = [DateTime]::UtcNow.ToString("yyyy-MM-dd HH:mm:ss")
    Add-Content -Path $buildLog -Value "[$ts] $Message" -ErrorAction SilentlyContinue
}

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $appDir "packages\clean"
}
if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

if ([string]::IsNullOrWhiteSpace($SevenZipPath)) {
    $SevenZipPath = Join-Path $appDir "tools\7z\7z.exe"
}
if (-not (Test-Path $SevenZipPath)) {
    # System PATH fallback
    $which7z = (Get-Command 7z.exe -ErrorAction SilentlyContinue)
    if ($which7z) { $SevenZipPath = $which7z.Source }
    else {
        Write-Error "7-Zip CLI (7z.exe) not found at: $SevenZipPath`nPlease run .\scripts\utils\Update-Tooling.ps1 -Tool SevenZip first."
        exit 1
    }
}

if ([string]::IsNullOrWhiteSpace($SfxStubPath)) {
    $SfxStubPath = Join-Path $appDir "tools\7z\7z.sfx"
}

# 2. Resolve Profile TOML
$profilePath = $Profile
if (-not (Test-Path $profilePath)) {
    $candidate = Join-Path $appDir "profiles\packaging\$Profile.toml"
    if (Test-Path $candidate) {
        $profilePath = $candidate
    }
}

# Read Profile TOML properties
$hasControlPanel = $true
$hasPhysX = $true
$hasAudio = $true
$hasPlatform = $false
$cleanInstall = $ForceCleanInstall.IsPresent
$profileDisplayName = $Profile

if (Test-Path $profilePath) {
    $tomlLines = Get-Content -Path $profilePath
    foreach ($line in $tomlLines) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('#') -or [string]::IsNullOrWhiteSpace($trimmed)) { continue }
        if ($trimmed -match '^name\s*=\s*["''](.*)["'']') { $profileDisplayName = $Matches[1] }
        if ($trimmed -match '^(?:controlPanel|control_panel)\s*=\s*(true|false)') { $hasControlPanel = [bool]::Parse($Matches[1]) }
        if ($trimmed -match '^(?:physX|physx)\s*=\s*(true|false)') { $hasPhysX = [bool]::Parse($Matches[1]) }
        if ($trimmed -match '^(?:hdAudio|hd_audio)\s*=\s*(true|false)') { $hasAudio = [bool]::Parse($Matches[1]) }
        if ($trimmed -match '^(?:platformControllers|platform_controllers)\s*=\s*(true|false)') { $hasPlatform = [bool]::Parse($Matches[1]) }
        if ($trimmed -match '^(?:cleanInstall|clean_install)\s*=\s*(true|false)' -and -not $ForceCleanInstall) { $cleanInstall = [bool]::Parse($Matches[1]) }
        if ($trimmed -match '^(?:disableTelemetry|disable_telemetry)\s*=\s*(true|false)' -and -not $PSBoundParameters.ContainsKey('DisableTelemetry') -and -not $NoDisableTelemetry) {
            $effectiveDisableTelemetry = [bool]::Parse($Matches[1])
        }
    }
}

# 3. Locate or Download Source Package
$rawPackagePath = $SourcePackage
if ($SourcePackage -match '^https?://') {
    $rawDir = Join-Path $appDir "packages\raw"
    if (-not (Test-Path $rawDir)) { New-Item -ItemType Directory -Path $rawDir -Force | Out-Null }
    $fileName = [System.IO.Path]::GetFileName($SourcePackage.Split('?')[0])
    if ([string]::IsNullOrWhiteSpace($fileName) -or -not $fileName.EndsWith(".exe", [StringComparison]::OrdinalIgnoreCase)) {
        $fileName = "NVIDIA_Driver_Setup.exe"
    }
    $rawPackagePath = Join-Path $rawDir $fileName
    $needDownload = $true
    if (Test-Path $rawPackagePath) {
        # Verify package integrity using 7-Zip test
        & $SevenZipPath t $rawPackagePath > $null 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[+] Found verified source driver package: $rawPackagePath" -ForegroundColor Green
            $needDownload = $false
        } else {
            Write-Warning "Existing package at '$rawPackagePath' is incomplete or corrupted. Re-downloading..."
            Remove-Item $rawPackagePath -Force -ErrorAction SilentlyContinue
        }
    }

    if ($needDownload) {
        Write-Host "[*] Downloading official NVIDIA driver installer..." -ForegroundColor Cyan
        Write-Host "    URL:  $SourcePackage" -ForegroundColor DarkGray
        Write-Host "    Dest: $rawPackagePath`n" -ForegroundColor DarkGray

        $partPath = "$rawPackagePath.part"
        if (Test-Path $partPath) { Remove-Item $partPath -Force -ErrorAction SilentlyContinue }

        # Enable modern TLS protocols across .NET Framework & Core
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor 3072 -bor 12288
        } catch { }

        $downloadSuccess = $false

        # Method 1 (Primary - OS Native & Maximum Throughput): Windows bundled curl.exe
        $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
        if ($curlCmd) {
            try {
                & $curlCmd.Source -fL --progress-bar -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) NVDriverInstaller/1.0" --retry 3 --retry-delay 2 -o $partPath $SourcePackage
                if ($LASTEXITCODE -eq 0 -and (Test-Path $partPath) -and (Get-Item $partPath).Length -gt 0) {
                    Move-Item -Path $partPath -Destination $rawPackagePath -Force
                    $downloadSuccess = $true
                }
            } catch { }
        }

        # Method 2 (Fallback - Universal .NET Stream): System.Net.WebClient with 1MB memory buffer & throttled progress
        if (-not $downloadSuccess) {
            if (Test-Path $partPath) { Remove-Item $partPath -Force -ErrorAction SilentlyContinue }

            $prevProgress = $global:ProgressPreference
            $global:ProgressPreference = 'SilentlyContinue'

            $wc = $null
            $inStream = $null
            $outStream = $null

            try {
                $wc = [System.Net.WebClient]::new()
                $wc.Headers.Add("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) NVDriverInstaller/1.0")

                $inStream = $wc.OpenRead($SourcePackage)
                $totalBytes = 0
                if ($wc.ResponseHeaders["Content-Length"]) {
                    $totalBytes = [int64]$wc.ResponseHeaders["Content-Length"]
                }

                $outStream = [System.IO.File]::Create($partPath)
                $buffer = [byte[]]::new(1048576) # 1 MB memory buffer for high throughput
                $totalRead = 0
                $lastReport = [System.Diagnostics.Stopwatch]::StartNew()
                $sw = [System.Diagnostics.Stopwatch]::StartNew()

                while ($true) {
                    $bytesRead = $inStream.Read($buffer, 0, $buffer.Length)
                    if ($bytesRead -le 0) { break }
                    $outStream.Write($buffer, 0, $bytesRead)
                    $totalRead += $bytesRead

                    # Throttle console repainting to max once every 400ms
                    if ($lastReport.ElapsedMilliseconds -ge 400) {
                        $mbRead = [math]::Round($totalRead / 1MB, 1)
                        $elapsedSec = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
                        $mbSec = [math]::Round(($totalRead / 1MB) / $elapsedSec, 1)
                        if ($totalBytes -gt 0) {
                            $pct = [math]::Round(($totalRead / $totalBytes) * 100)
                            $totalMb = [math]::Round($totalBytes / 1MB, 1)
                            Write-Host -NoNewline ("`r[*] Progress: {0,5} MB / {1,5} MB ({2,3}%) at {3,4} MB/s...   " -f $mbRead, $totalMb, $pct, $mbSec) -ForegroundColor Cyan
                        } else {
                            Write-Host -NoNewline ("`r[*] Progress: {0,5} MB at {1,4} MB/s...   " -f $mbRead, $mbSec) -ForegroundColor Cyan
                        }
                        $lastReport.Restart()
                    }
                }
                Write-Host ""

                $outStream.Dispose()
                $inStream.Dispose()
                $wc.Dispose()

                if ((Test-Path $partPath) -and (Get-Item $partPath).Length -gt 0) {
                    Move-Item -Path $partPath -Destination $rawPackagePath -Force
                    $downloadSuccess = $true
                }
            } catch {
                Write-Warning ".NET streaming fallback: $_. Falling back to Invoke-WebRequest..."
                if (Test-Path $partPath) { Remove-Item $partPath -Force -ErrorAction SilentlyContinue }
                Invoke-WebRequest -Uri $SourcePackage -OutFile $rawPackagePath -UserAgent "Mozilla/5.0 (Windows NT 10.0; Win64; x64) NVDriverInstaller/1.0" -UseBasicParsing
                if (Test-Path $rawPackagePath) { $downloadSuccess = $true }
            } finally {
                if ($outStream) { $outStream.Dispose() }
                if ($inStream) { $inStream.Dispose() }
                if ($wc) { $wc.Dispose() }
                $global:ProgressPreference = $prevProgress
            }
        }

        if (-not $downloadSuccess -or -not (Test-Path $rawPackagePath)) {
            Write-Error "Failed to download installer package from '$SourcePackage'."
            exit 1
        }

        Write-Host "[+] Download complete: $rawPackagePath`n" -ForegroundColor Green
    }
}

if (-not (Test-Path $rawPackagePath)) {
    Write-Error "Source driver package not found at: $rawPackagePath"
    exit 1
}

# Extract version from filename or binary info
$version = "560.94"
$rawName = [System.IO.Path]::GetFileNameWithoutExtension($rawPackagePath)
if ($rawName -match '(\d{3}\.\d{2})') {
    $version = $Matches[1]
}
$driverType = if (-not [string]::IsNullOrWhiteSpace($DriverType)) {
    if ($DriverType -match 'notebook|mobile') { "Notebook" } else { "Desktop" }
} elseif ($rawName -match 'notebook|mobile' -or $profilePath -match 'notebook') {
    "Notebook"
} else {
    "Desktop"
}

Write-Host "`n================================================================" -ForegroundColor Cyan
Write-Host "             NVDriver Installer - Package Builder               " -ForegroundColor Cyan
Write-Host "================================================================`n" -ForegroundColor Cyan
Write-Host "  Source Package:  $rawPackagePath" -ForegroundColor Yellow
Write-Host "  Driver Version:  v$version ($driverType)" -ForegroundColor Yellow
Write-Host "  Profile:         $profileDisplayName ($Profile)" -ForegroundColor Yellow
Write-Host "  Output Format:   $OutputFormat" -ForegroundColor Yellow
Write-Host "  Destination:     $OutputDir`n" -ForegroundColor DarkGray

# 4. Extract Package to Staging Directory
$stageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nv_stage_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

try {
    Write-Host "[1/4] Extracting driver archive via 7-Zip..." -ForegroundColor Cyan
    $swExtract = [System.Diagnostics.Stopwatch]::StartNew()
    $extractArgs = "x -y -bso0 -bd `"-o$stageDir`" `"$rawPackagePath`""
    Write-BuildLog "Extracting $rawPackagePath -> $stageDir"

    $extractProc = Start-Process -FilePath $SevenZipPath -ArgumentList $extractArgs -Wait -PassThru -NoNewWindow
    $swExtract.Stop()

    if ($extractProc.ExitCode -ne 0 -or -not (Test-Path (Join-Path $stageDir "setup.exe"))) {
        Write-BuildLog "Extraction failed with exit code $($extractProc.ExitCode)"
        throw "Extraction failed or setup.exe was not found in raw package. Check logs/build.log for details."
    }

    $extractedFiles = @(Get-ChildItem -Path $stageDir -Recurse -File)
    $extractedBytes = ($extractedFiles | Measure-Object -Property Length -Sum).Sum
    $extractedGb = [math]::Round($extractedBytes / 1GB, 2)
    $extractSec = [math]::Max([math]::Round($swExtract.Elapsed.TotalSeconds, 1), 0.1)
    Write-Host "      -> Extracted $($extractedFiles.Count) files ($extractedGb GB) in ${extractSec}s." -ForegroundColor Green
    Write-BuildLog "Extracted $($extractedFiles.Count) files ($extractedGb GB) in ${extractSec}s."

    # 5. Prune Unselected Components
    Write-Host "[2/4] Debloating package (Profile: $profileDisplayName)..." -ForegroundColor Cyan

    $keepDirs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    [void]$keepDirs.Add("Display.Driver")
    [void]$keepDirs.Add("NVI2")
    if ($hasControlPanel) { [void]$keepDirs.Add("NvCpl") }
    if ($hasPhysX)        { [void]$keepDirs.Add("PhysX") }
    if ($hasAudio)        { [void]$keepDirs.Add("HDAudio") }
    if ($hasPlatform)     { [void]$keepDirs.Add("NVPCF"); [void]$keepDirs.Add("PPC") }

    $purgeTargets = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in @("NvTelemetry", "GFExperience", "GeForceExperience", "ShadowPlay", "ShieldWirelessController",
                       "FrameViewSDK", "NView", "NVWMI", "Ansel", "VirtualAudio", "VirtualAudio.Driver")) {
        [void]$purgeTargets.Add($item)
    }
    if (-not $hasControlPanel) { [void]$purgeTargets.Add("NvCpl") }
    if (-not $hasPhysX)        { [void]$purgeTargets.Add("PhysX") }
    if (-not $hasAudio)        { [void]$purgeTargets.Add("HDAudio") }
    if (-not $hasPlatform)     { [void]$purgeTargets.Add("NVPCF"); [void]$purgeTargets.Add("PPC") }

    $removedDirs = [System.Collections.Generic.List[string]]::new()
    foreach ($subDir in (Get-ChildItem -Path $stageDir -Directory)) {
        if ($purgeTargets.Contains($subDir.Name) -or -not $keepDirs.Contains($subDir.Name)) {
            Write-Host "      - [-] Removing component: $($subDir.Name)" -ForegroundColor DarkYellow
            Write-BuildLog "Pruned component: $($subDir.Name)"
            Remove-Item -Path $subDir.FullName -Recurse -Force -ErrorAction SilentlyContinue
            $removedDirs.Add($subDir.Name)
        }
    }

    # Strip telemetry plugins in Display.Driver/Display.NvContainer/plugins
    $pluginCount = 0
    if ($effectiveDisableTelemetry) {
        $pluginsDir = Join-Path $stageDir "Display.Driver\Display.NvContainer\plugins"
        if (Test-Path $pluginsDir) {
            $telemetryPlugins = Get-ChildItem -Path $pluginsDir -Filter "*telemetry*" -Recurse -File -ErrorAction SilentlyContinue
            foreach ($tp in $telemetryPlugins) {
                Write-Host "      - [-] Removing telemetry plugin: $($tp.Name)" -ForegroundColor DarkYellow
                Write-BuildLog "Removed plugin: $($tp.FullName)"
                Remove-Item -Path $tp.FullName -Force -ErrorAction SilentlyContinue
                $pluginCount++
            }
        }
    }

    Write-Host "      -> Pruned $($removedDirs.Count) component directory(s)." -ForegroundColor Green

    # 6. Patch setup.cfg and presentations.cfg Manifests
    Write-Host "[3/4] Patching setup.cfg and presentations.cfg manifests..." -ForegroundColor Cyan
    $setupCfgPath = Join-Path $stageDir "setup.cfg"
    if (Test-Path $setupCfgPath) {
        try {
            [xml]$xmlDoc = Get-Content -Path $setupCfgPath -Encoding UTF8 -Raw

            # Clean Install attribute
            if ($cleanInstall) {
                $optionsNode = $xmlDoc.SelectSingleNode("/setup/options")
                if ($optionsNode) {
                    $cleanElem = $optionsNode.SelectSingleNode("bool[@name='clean']")
                    if ($cleanElem) {
                        $cleanElem.SetAttribute("value", "true")
                    } else {
                        $newElem = $xmlDoc.CreateElement("bool")
                        $newElem.SetAttribute("name", "clean")
                        $newElem.SetAttribute("value", "true")
                        [void]$optionsNode.AppendChild($newElem)
                    }
                }
            }

            # Manifest file sanitizer: expand NVIDIA installer variables before checking disk existence
            # and deduplicate resolved paths so NVI2 CopyOrCheck never fails with ERROR_FILE_EXISTS (0x80070050).
            $manifestNode = $xmlDoc.SelectSingleNode("/setup/manifest")
            if ($manifestNode) {
                $seenManifestPaths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                $fileNodes = @($manifestNode.SelectNodes("file"))
                foreach ($f in $fileNodes) {
                    $rawName = $f.GetAttribute("name")
                    if ([string]::IsNullOrWhiteSpace($rawName)) {
                        [void]$manifestNode.RemoveChild($f)
                        continue
                    }

                    if ($effectiveDisableTelemetry -and $rawName -match "telemetry") {
                        [void]$manifestNode.RemoveChild($f)
                        continue
                    }

                    # Expand NVIDIA manifest variables identically to PackageBuilder.cs
                    $expanded = $rawName
                    $expanded = $expanded.Replace('${{InstallerDllDirectory}}', 'NVI2')
                    $expanded = $expanded.Replace('${{ResourcesDirectory}}', 'NVI2')
                    $expanded = $expanded.Replace('${PrivacyPolicyFile}', 'EULA.txt')
                    $expanded = $expanded.Replace('${{PrivacyPolicyFile}}', 'EULA.txt')
                    $expanded = $expanded.Replace('${{EulaHtmlFile}}', 'EULA.txt')
                    $expanded = $expanded.Replace('${{FunctionalConsentFile}}', 'EULA.txt')

                    $normalizedKey = $expanded.Replace('/', '\').TrimStart('.').TrimStart('\')
                    if (-not $seenManifestPaths.Add($normalizedKey)) {
                        [void]$manifestNode.RemoveChild($f)
                        continue
                    }

                    if ($expanded.Contains('*')) {
                        $dirPart = [System.IO.Path]::GetDirectoryName($expanded)
                        $searchPattern = [System.IO.Path]::GetFileName($expanded)
                        $resolvedDir = if ([string]::IsNullOrWhiteSpace($dirPart)) { $stageDir } else { Join-Path $stageDir $dirPart }
                        $hasMatches = (Test-Path -LiteralPath $resolvedDir) -and (@(Get-ChildItem -LiteralPath $resolvedDir -Filter $searchPattern -File -ErrorAction SilentlyContinue).Count -gt 0)
                        if (-not $hasMatches) {
                            [void]$manifestNode.RemoveChild($f)
                        }
                    } else {
                        $fullCheck = Join-Path $stageDir $expanded
                        if (-not (Test-Path -LiteralPath $fullCheck)) {
                            [void]$manifestNode.RemoveChild($f)
                        }
                    }
                }
            }

            # Ensure EULA/Privacy/Consent string references point to an existing file after NvApp pruning
            $docStringNodes = @($xmlDoc.SelectNodes("//string[@name='EulaHtmlFile' or @name='FunctionalConsentFile' or @name='PrivacyPolicyFile']"))
            foreach ($s in $docStringNodes) {
                $val = $s.GetAttribute("value")
                $checkPath = if ([string]::IsNullOrWhiteSpace($val)) { "" } else { Join-Path $stageDir $val }
                if ([string]::IsNullOrWhiteSpace($checkPath) -or -not (Test-Path -LiteralPath $checkPath)) {
                    $s.SetAttribute("value", "EULA.txt")
                }
            }

            $xmlDoc.Save($setupCfgPath)
            Write-Host "      -> setup.cfg patched and sanitized cleanly." -ForegroundColor Green
            Write-BuildLog "setup.cfg manifests patched and sanitized cleanly."
        } catch {
            Write-Warning "Manifest patching notice: $_"
            Write-BuildLog "Manifest warning: $_"
        }
    }

    # Patch NVI2/presentations.cfg to clear anti-tracking presentation URLs
    $presCfgPath = Join-Path $stageDir "NVI2\presentations.cfg"
    if ($effectiveDisableTelemetry -and (Test-Path -LiteralPath $presCfgPath)) {
        try {
            [xml]$presDoc = Get-Content -Path $presCfgPath -Encoding UTF8 -Raw
            $urlNodes = @($presDoc.SelectNodes("/presentations/properties/string[@name='ProgressPresentationUrl' or @name='ProgressPresentationSelectedPackageUrl']"))
            foreach ($u in $urlNodes) {
                $u.SetAttribute("value", "")
            }
            $presDoc.Save($presCfgPath)
            Write-Host "      -> presentations.cfg tracking URLs stripped." -ForegroundColor Green
            Write-BuildLog "presentations.cfg tracking URLs stripped."
        } catch {
            Write-Warning "presentations.cfg patching notice: $_"
            Write-BuildLog "presentations.cfg warning: $_"
        }
    }

    # 7. Package Compilation / Destination Staging
    Write-Host "[4/4] Generating destination package ($OutputFormat)..." -ForegroundColor Cyan
    $cleanExeName = "Clean_NVIDIA_${version}_${driverType}_${Profile}_Setup.exe"
    $cleanExePath = Join-Path $OutputDir $cleanExeName
    $cleanDirName = "Clean_NVIDIA_${version}_${driverType}_${Profile}"
    $cleanDirPath = Join-Path $OutputDir $cleanDirName

    if ($OutputFormat -eq "SfxExecutable" -and (Test-Path $SfxStubPath)) {
        $tempPayload = Join-Path ([System.IO.Path]::GetTempPath()) ("nv_payload_" + [guid]::NewGuid().ToString("N") + ".7z")
        $tempExe = $cleanExePath + ".tmp"

        try {
            Write-Host "      -> Compressing payload with 7-Zip (LZMA2)..." -ForegroundColor DarkGray
            $compressProc = Start-Process -FilePath $SevenZipPath -ArgumentList "a -mx=5 -mmt=on -bso0 -bsp1 `"$tempPayload`" *" -WorkingDirectory $stageDir -Wait -PassThru -NoNewWindow
            if ($compressProc.ExitCode -ne 0 -or -not (Test-Path $tempPayload)) {
                throw "7-Zip payload compression failed with code $($compressProc.ExitCode)"
            }

            Write-Host "      -> Attaching SFX stub module..." -ForegroundColor DarkGray
            $title = "NVIDIA Graphics Driver v$version ($profileDisplayName)"
            $configText = ";!@Install@!UTF-8!`r`nTitle=`"$title`"`r`nRunProgram=`"setup.exe`"`r`n;!@InstallEnd@!`r`n"
            $configBytes = [System.Text.Encoding]::UTF8.GetBytes($configText)

            if (Test-Path $tempExe) { Remove-Item -Path $tempExe -Force }
            $outStream = [System.IO.File]::Create($tempExe)
            try {
                # 1. 7z.sfx stub (streamed)
                $sfxStream = [System.IO.File]::OpenRead($SfxStubPath)
                try { $sfxStream.CopyTo($outStream) } finally { $sfxStream.Dispose() }

                # 2. SFX config
                $outStream.Write($configBytes, 0, $configBytes.Length)

                # 3. 7z archive payload (streamed to avoid ~850 MB RAM spike)
                $payloadStream = [System.IO.File]::OpenRead($tempPayload)
                try { $payloadStream.CopyTo($outStream) } finally { $payloadStream.Dispose() }
            } finally {
                $outStream.Dispose()
            }

            if (Test-Path $cleanExePath) { Remove-Item -Path $cleanExePath -Force }
            Move-Item -Path $tempExe -Destination $cleanExePath -Force

            $mb = [math]::Round((Get-Item $cleanExePath).Length / 1MB, 1)
            Write-Host "`n================================================================" -ForegroundColor Green
            Write-Host " [+] Standalone Clean SFX Package Built Cleanly!" -ForegroundColor Green
            Write-Host "     File: $cleanExeName ($mb MB)" -ForegroundColor Green
            Write-Host "     Path: $cleanExePath" -ForegroundColor Green
            Write-Host "================================================================`n" -ForegroundColor Green
            Write-BuildLog "Build succeeded: $cleanExePath ($mb MB)"
        } finally {
            Remove-Item -Path $tempPayload -Force -ErrorAction SilentlyContinue
            Remove-Item -Path $tempExe -Force -ErrorAction SilentlyContinue
        }
    } else {
        # Directory format or fallback
        if (Test-Path $cleanDirPath) { Remove-Item -Path $cleanDirPath -Recurse -Force }
        New-Item -ItemType Directory -Path $cleanDirPath -Force | Out-Null
        Copy-Item -Path (Join-Path $stageDir "*") -Destination $cleanDirPath -Recurse -Force

        Write-Host "`n================================================================" -ForegroundColor Green
        Write-Host " [+] Clean Driver Directory Package Built Cleanly!" -ForegroundColor Green
        Write-Host "     Directory: $cleanDirName" -ForegroundColor Green
        Write-Host "     Path:      $cleanDirPath" -ForegroundColor Green
        Write-Host "================================================================`n" -ForegroundColor Green
    }
} catch {
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Red
    Write-Host " [!] Build failed: $_" -ForegroundColor Red
    Write-Host "================================================================" -ForegroundColor Red
    Write-BuildLog "Build failed: $_"
    if ($PauseOnExit) {
        Write-Host ""
        try { Read-Host "Press Enter to close this window..." } catch { }
    }
    exit 1
} finally {
    Remove-Item -Path $stageDir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($PauseOnExit) {
    Start-Sleep -Seconds 2
}

exit 0
