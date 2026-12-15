# NVDriver Installer

[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011%20(x64)-blue.svg)](#)
[![Runtime](https://img.shields.io/badge/.NET-10.0%20WindowsDesktop-purple.svg)](#)
[![Architecture](https://img.shields.io/badge/Architecture-x64-informational.svg)](#)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](#)

**NVDriver Installer** is a portable Windows utility for automated NVIDIA GPU driver debloating and clean multi-boot upgrades. It fetches official DCH releases, strips telemetry and unneeded extras, provisions the offline NVIDIA Control Panel (AppX), isolates network adapters to prevent Windows Update driver interference, and coordinates automated Safe Mode Display Driver Uninstaller (DDU) cleanups.

---

## Runtime Requirements

The release executable (`NVDriverInstaller.exe`, ~1.8 MB) runs on the **.NET 10 Windows Desktop Runtime**:

```powershell
winget install Microsoft.DotNet.DesktopRuntime.10
```

> **Manual Download:** [.NET Desktop Runtime 10.0 (x64)](https://dotnet.microsoft.com/download/dotnet/10.0).  
> For standalone deployment without installing the runtime, compile in self-contained mode (see [Building from Source](#building-from-source)).

---

## Key Features

- **Modern Windows 11 UI:** Native Mica backdrop, Fluent cards, and dark theme built with `Wpf.Ui`.
- **Safe Mode Resilience:** Forces software CPU rendering (`RenderMode.SoftwareOnly`) to guarantee 100% stability during GPU driver uninstallation or in Safe Mode Minimal.
- **Automated Multi-Boot Pipeline:** Coordinates network isolation, SafeBoot Minimal transition, silent DDU driver wipe, return reboot, clean driver setup, and network restoration.
- **Telemetry Stripping:** Prunes telemetry tracking endpoints, background crash reporters, and NvContainer telemetry plugins.
- **Component Pruning:** Customizable TOML presets select exactly which components to keep (Display Driver, PhysX, HD Audio, Control Panel) while purging GeForce Experience, Shield, and audio middleware.
- **Standalone SFX Compiler:** Compiles clean driver packages into portable, single-file self-extracting executables using 7-Zip CLI and SFX stubs.
- **Offline Control Panel Provisioning:** Extracts and provisions the modern offline NVIDIA Control Panel (AppX) package without Microsoft Store delays.
- **Network Quarantine:** Temporarily disables physical network adapters during driver replacement to block Windows Update interference, restoring them automatically upon completion.
- **Pre-Flight Simulation:** Validates file integrity, component manifests, and logs the full multi-boot plan without modifying your system.
- **Code-First & Dual-Mode:** Full interactive desktop GUI, headless CLI verbs, and standalone PowerShell automation scripts.

---

## Quick Start

### 1. Interactive Desktop App
Double-click `NVDriverInstaller.exe`. Run as Administrator when initiating Clean Upgrades, Safe Mode scheduling, or network quarantine.

### 2. Compiled CLI Verbs
```cmd
:: Inspect graphics hardware, driver version, and host form factor
NVDriverInstaller.exe inspect

:: Inspect or toggle physical network adapter quarantine
NVDriverInstaller.exe network status
NVDriverInstaller.exe network disable
NVDriverInstaller.exe network restore

:: Build a clean driver package without installing
NVDriverInstaller.exe build --profile standard --version 560.94

:: Run silent DDU driver wipe with a profile
NVDriverInstaller.exe ddu --profile standard

:: Initiate automated Safe Mode clean upgrade workflow
NVDriverInstaller.exe install --package "packages\clean\Clean_NVIDIA_560.94_Setup.exe" --clean --auto-reboot
```

### 3. Code-First Automation (PowerShell Suite)
All primary workflows and utility actions are accessible directly via standalone PowerShell scripts:

```powershell
# Build a clean debloated driver package (standalone SFX or folder)
.\scripts\Build-DriverPackage.ps1 -SourcePackage "packages\raw\NVIDIA_560.94.exe" -Profile "standard"

# Perform in-place driver installation
.\scripts\Install-DriverPackage.ps1 -PackagePath "packages\clean\Clean_NVIDIA_560.94_Desktop_standard_Setup.exe"

# Initiate automated multi-boot Safe Mode clean upgrade
.\scripts\Install-DriverPackage.ps1 -PackagePath "packages\clean\Clean_NVIDIA_560.94_Desktop_standard_Setup.exe" -Pathway CleanUpgrade

# Download or update portable DDU and 7-Zip tools
.\scripts\utils\Update-Tooling.ps1 -Tool All

# Quarantine physical network adapters to block Windows Update
.\scripts\utils\Set-NetworkQuarantine.ps1 Quarantine
.\scripts\utils\Set-NetworkQuarantine.ps1 Restore

# Run standalone silent DDU driver wipe
.\scripts\utils\Invoke-DduWipe.ps1 -Profile standard

# Manage Windows BCD SafeBoot Minimal state
.\scripts\utils\Set-SafeBoot.ps1 Status
.\scripts\utils\Set-SafeBoot.ps1 Enable
.\scripts\utils\Set-SafeBoot.ps1 Disable
```

---

## Directory Layout

```text
NVDriverInstaller/
├── NVDriverInstaller.exe         # Portable application binary (~1.8 MB)
├── settings.json                 # In-app preferences (auto-generated)
├── scripts/                      # Code-first standalone automation suite
│   ├── Build-DriverPackage.ps1   # Primary: Unpack, debloat, patch, and build clean SFX
│   ├── Install-DriverPackage.ps1 # Primary: In-place install or Safe Mode clean upgrade
│   ├── Resume-Workflow.ps1       # Visible Safe Mode / Normal Mode RunOnce resume handler
│   └── utils/                    # Component utilities
│       ├── Update-Tooling.ps1    # Setup & update portable DDU and 7-Zip
│       ├── Set-NetworkQuarantine.ps1 # Physical network adapter quarantine & restore
│       ├── Invoke-DduWipe.ps1    # Standalone silent DDU driver purge
│       └── Set-SafeBoot.ps1      # BCD SafeBoot Minimal & reboot manager
├── profiles/
│   ├── packaging/                # Driver debloating presets (TOML)
│   │   ├── standard.toml         # Desktop preset (PhysX + HD Audio + Control Panel)
│   │   ├── notebook.toml         # Mobile preset (Standard + Platform Controllers)
│   │   ├── minimal.toml          # Display driver only (maximum debloat)
│   │   └── deep.toml             # Barebones display driver with unattended install
│   └── ddu/                      # DDU cleanup presets (TOML)
│       ├── standard.toml         # Desktop standard clean (preserves audio bus and PhysX)
│       ├── notebook.toml         # Mobile clean for hybrid graphics
│       ├── minimal.toml          # Minimal wipe (preserves monitors, audio, PhysX)
│       └── deep.toml             # Deep vendor purge
├── packages/
│   ├── raw/                      # Downloaded official NVIDIA installer packages
│   └── clean/                    # Debloated driver packages & SFX archives
├── tools/
│   ├── ddu/                      # Portable Display Driver Uninstaller
│   └── 7z/                       # Portable 7-Zip CLI & SFX modules
└── logs/
    ├── app.log                   # General application log
    ├── build.log                 # Package extraction & compression log
    └── install.log               # Driver installer execution log
```

---

## Configuration Profiles

Driver packaging and DDU cleanup workflows are configured via modular TOML files in `profiles/packaging/` and `profiles/ddu/`.

### 1. Packaging Profiles (`profiles/packaging/*.toml`)

Defines which driver components to keep and which installer tweaks to apply:

```toml
name = "Desktop Standard"
description = "Desktop driver with PhysX, HD Audio, and NVIDIA Control Panel"

[components]
displayDriver = true       # Core graphics driver (mandatory)
controlPanel = true        # Modern offline AppX Control Panel and Win32 applet
physX = true               # NVIDIA PhysX middleware
hdAudio = true             # HDMI / DisplayPort audio driver
platformControllers = false # Mobile platform controllers (NVPCF / PPC)

[tweaks]
disableTelemetry = true    # Strips telemetry plugins and tracking endpoints
cleanInstall = true        # Injects clean install flag into setup.cfg
unattended = false         # Express unattended setup (-s -clean)
```

Unselected components (`GeForceExperience`, `ShadowPlay`, `ShieldWirelessController`, `FrameViewSDK`, `NView`, `NVWMI`, `Ansel`, `VirtualAudio`) are automatically stripped during packaging.

### 2. DDU Profiles (`profiles/ddu/*.toml`)

Configures command-line arguments and registry preferences for Display Driver Uninstaller:

```toml
name = "Desktop Standard Clean"
description = "Wipes NVIDIA driver, telemetry, GFE/App, and caches"

cliFlags = [
    "-Silent",
    "-NoRestorePoint",
    "-PreventWinUpdate",
    "-CleanNvidia"
]

[settings]
removeNvidiaDirs = true    # Cleans residual directories in Program Files / ProgramData
removeGfe = true           # Cleans GeForce Experience and NVIDIA App leftovers
removeNvcp = true          # Purges Control Panel registration for fresh reinstall
removeNvidiaCache = true   # Cleans DirectX, OpenGL, and Vulkan GPU shader caches
removePhysx = false        # Purge PhysX runtime (set true in deep.toml)
removeAudioBus = false     # Purge HD Audio bus (keep false to avoid re-enumeration issues)
removeMonitors = true      # Cleans disconnected/stale monitor EDID entries
preventWinUpdate = true    # Blocks Windows Update from grabbing generic drivers
```

---

## Application Preferences (`settings.json`)

Preferences are configured in the Settings UI and stored locally in `settings.json`:

| Setting Key | Default | Description |
| :--- | :--- | :--- |
| `ddu_path` | `"./tools/ddu/Display Driver Uninstaller.exe"` | Path to DDU executable. |
| `seven_zip_path` | `"./tools/7z/7z.exe"` | Path to 7-Zip CLI compiler. |
| `download_cache_path` | `"./packages"` | Storage directory for `raw/` and `clean/` packages. |
| `preferred_install_pathway` | `"clean"` | Default pathway (`"clean"` for Safe Mode DDU, `"standard"` for in-place). |
| `auto_reboot_to_safe_mode` | `true` | Automatically restarts into Safe Mode after arming. |
| `auto_reboot_after_safe_mode` | `true` | Automatically restarts back to normal Windows after DDU wipe. |
| `auto_reboot_after_install` | `true` | Automatically restarts after driver installation completes. |
| `quarantine_network` | `true` | Disables physical network adapters during driver replacement. |
| `unattended_install` | `true` | Executes NVIDIA setup silently (`-s -clean`). |
| `install_nvcpl_appx` | `true` | Provisions offline Control Panel AppX via PowerShell. |
| `dry_run_mode` | `false` | Pre-flight simulation mode without applying changes. |
| `reboot_delay_seconds` | `5` | Countdown timer before reboot commands execute. |

---

## Building from Source

### Prerequisites
- Windows 10 / 11 (x64)
- [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)

### Build Command
Run the build script from the repository root:

```cmd
build.bat
```

To clean intermediate artifacts before compiling:
```cmd
build.bat --clean
```

The compiled single-file binary, configuration profiles, portable tools, and scripts are staged automatically in `release\`.

---

## License

MIT License. See [LICENSE](LICENSE) for details.
