<div align="center">

  <h1>Windows Printer Sharing Fix</h1>

  <p>
    <strong>PowerShell tool to diagnose and fix Windows network printer sharing, RPC, SMB signing, and Print Spooler errors.</strong>
  </p>

  <p>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix/releases"><img src="https://img.shields.io/badge/Windows-10%20%7C%2011%20%7C%20Server-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows Compatibility"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix/releases"><img src="https://img.shields.io/badge/Version-v2.4.6-10b981?style=for-the-badge&logo=github&logoColor=white" alt="Version"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-6366f1?style=for-the-badge" alt="License"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix"><img src="https://img.shields.io/badge/Arch-x64%20%7C%20ARM64-ea580c?style=for-the-badge" alt="Architecture"></a>
  </p>

  <p>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix/stargazers"><img src="https://img.shields.io/github/stars/khairudinfahmi/WindowsPrinterSharingFix?style=flat-square&logo=github&color=eab308" alt="GitHub Stars"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix/network/members"><img src="https://img.shields.io/github/forks/khairudinfahmi/WindowsPrinterSharingFix?style=flat-square&logo=github&color=3b82f6" alt="GitHub Forks"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix/issues"><img src="https://img.shields.io/github/issues/khairudinfahmi/WindowsPrinterSharingFix?style=flat-square&color=ef4444" alt="GitHub Issues"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix"><img src="https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell&logoColor=white" alt="PowerShell"></a>
    <a href="https://github.com/khairudinfahmi/WindowsPrinterSharingFix"><img src="https://img.shields.io/badge/Language-English%20%7C%20Indonesian-8b5cf6?style=flat-square" alt="Language"></a>
  </p>

  <p>
    <a href="#quick-start-guide"><b>Quick Start</b></a> •
    <a href="https://khairudinfahmi.github.io/WindowsPrinterSharingFix/"><b>Live Docs &amp; Simulator</b></a> •
    <a href="#option-1-official-windows-installer-recommended"><b>Download Installer</b></a> •
    <a href="#instant-error-code-quick-lookup-matrix"><b>Instant Error Matrix</b></a> •
    <a href="#option-4-unattended-cli-switches-automation--rmm"><b>CLI Automation</b></a> •
    <a href="CHANGELOG.md"><b>Changelog</b></a>
  </p>

  <br>

  <img src="assets/social-banner.png" alt="Windows Printer Sharing Fix" width="100%">

</div>

> ⭐ **Found this helpful?** If this tool fixed your office printer sharing or saved you troubleshooting time, please **give this repository a Star** so other admins and users can find it.

**Windows Printer Sharing Fix** is a PowerShell utility for fixing network printer sharing errors on Windows Workgroup and Active Directory networks.

It is straightforward enough for everyday office PCs while still offering targeted modules, read-only diagnostics, and CLI switches for IT admins and technicians.

Supports **Windows 10**, **Windows 11 (24H2, 25H2, 26H2+)**, **ARM64**, and **Windows Server 2016 / 2019 / 2022 / 2025**.

---

## Key Features

1. **Bilingual Interface (English & Indonesian)**:
   - Switch between English and Indonesian anytime by pressing **`[L]`** in any menu.
   - Your choice is saved in `HKCU:\Software\WindowsPrinterSharingFix\Language` and can also be set via `-Language EN|ID`.
2. **Live Status Header**:
   - Every menu screen checks and shows the live state of 4 core components:
     ```text
     STATUS: Spooler [RUNNING] | Network [PRIVATE] | SMB Signing [OK] | Pass Sharing [OFF]
     ```
3. **86-Column Console Menu with 96 Direct Module Codes**:
   - Organized into 8 submenus plus built-in module help (`? 84`, `help 96`).
   - Run any fix directly from the Main Menu by number (e.g., `84` for ALLFIX, `83` for Win11 24H2+, `86` for Local Port UNC mapping, `96` for Win10-to-Win11 `0x00000006` fix, `31` for Spooler reset).
4. **Host PC & Client PC Presets**:
   - **Host PC (`[1] -> [3]`)**: For the PC connected directly to the USB printer (opens remote RPC spooler endpoint, sets Private network, opens guest/firewall/WSD access, sets `winprint` + `RAW` for dot-matrix/shared printers, and configures SCM crash recovery).
   - **Client PC (`[1] -> [4]`)**: For client PCs connecting over LAN (sets RPC Named Pipes, clears Point & Print prompts, disables client SMB signing, restores HKCU printer permissions, and clears stale handles).
5. **Windows 11 24H2 / 25H2 / 26H2 & ARM64 Compatibility**:
   - Configures official Microsoft RPC and printer policies (`RpcUseNamedPipeProtocol = 1`, `RpcProtocols = 7`, `RpcAuthentication = 0`, `RegisterSpoolerRemoteRpcEndPoint = 1`, `CopyFilesPolicy = 2`, `PrintDriverIsolationExecutionPolicy = 0`, `WindowsProtectedPrintMode = 0`), relaxes mandatory SMB Signing (`RequireSecuritySignature = 0`, `EnableSecuritySignature = 0`), aligns Workgroup Point & Print (`InForest = 0`, `TrustedServers = 0`, `Restricted = 0`), and sets NTLMv2 fallback.
   - Repairs corrupted V4 print class drivers on x64 and **ARM64** (`Windows ARM64\Drivers\Version-4`), and copies missing `mscms.dll` into `x64\3` and `W32X86\3` to fix Error `0x0000007e`.
6. **Win10-to-Win11 Error `0x00000006` & `splwow64` Fix**:
   - Restores clean Windows 10 V3 driver framework files (`UNIDRV.DLL`, `UNIDRVUI.DLL`, `UNIRES.DLL`, `.GDL`/`.GPD`, `PSCRIPT5.DLL`) from the local DriverStore when overwritten by Windows 11 cumulative updates (`RtlLogUnexpectedCodepath` crash), with automatic logon checks in `PrinterFixLogon.ps1`.
   - Targets the real `Client Side Rendering Print Provider` registry key (64-bit and `WOW6432Node`), cleans stale CSR/LanMan keys and `DevModes2` entries, switches dot-matrix printers (such as Epson LX-310) to `winprint` / `RAW`, clears Epson language monitors (`Monitor = ""`, `LastServicedBuild = 30000`), and stops locking `E_SM*` status monitors.
7. **Morning Cold-Boot Reconnect & Overnight Drop Fixes**:
   - Deploys `PrinterFixLogonReconnect` (runs at logon after network readiness), `PrinterFixPostUpdate` (re-applies policies at boot after Windows Updates), and `PrinterFixNetworkWatchdog` (keeps adapters on `Private` with `/du 9999:59` so Windows 11 does not stop it after 24h).
   - Stops Windows from resetting the default printer overnight by clearing `SessionDefaultDevices` and setting `LegacyDefaultPrinterMode = 1` + `UserSelectedDefault = 1` across local user profiles (`HKU\S-1-5-21-*`).
   - Disables Fast Startup, NIC power saving (EEE / Green Ethernet), and USB Selective Suspend, and enables NetBIOS over TCP/IP (`NetbiosOptions = 1`).
8. **Automatic Spooler Crash Recovery (SCM) & Watchdog Toggle**:
   - Configures Windows Service Control Manager (`sc.exe failure spooler`) to restart Print Spooler within 2 seconds on crash with no background polling.
   - Includes a toggle (`[4] -> [3]` or code `[90]`) to add or remove the optional 5-minute `SpoolerWatchdog` task.
9. **Dual User & `SYSTEM` Credential Vault Saving**:
   - Saves host credentials (by both IP and hostname) to the current user Vault and the `NT AUTHORITY\SYSTEM` Vault so background Spooler jobs authenticate over Local Port UNC without password errors.
10. **Network Printer Scanner & 1-Click Local Port Binding**:
    - Scans remote hosts over SMB/RPC with a 1-second non-blocking TCP probe (ports 445/135), copies selected UNC paths to the clipboard, creates Local Ports, and binds a local signed driver automatically.
11. **CLI Switches & Read-Only Diagnostic Modes**:
    - Supports unattended switches (`-AllFix`, `-ExtremePath`, `-SilentAllFix`, `-Fix0x006`, `-Diagnose`, `-Language EN|ID`, `-NoPause`) with automatic UAC switch forwarding.
    - Supports read-only modes (`-Verify` covering 50 checks on Win11 / 51 on Win10, `-Plan` dry-run, `-Analyze` 5-subsystem drift check, `-Audit` file export) that run without Administrator rights and return standard exit codes (`0` = OK, `1` = drift/action needed), plus `-Debug` for registry readback logging.
12. **Offline HTML Documentation**:
    - Menu `[9] -> [2]` opens the offline HTML guide (or fetches a version-matched copy automatically when running via `irm | iex`), with the `.ps1` script embedded as Base64 so offline download works over `file://` without `ERR_FILE_NOT_FOUND`.
13. **Anti-Freeze Execution Engine**:
    - Disables Windows Console QuickEdit Mode on startup so accidental mouse clicks or touchpad taps do not pause terminal output during automated runs.
    - Runs external commands (`gpupdate /force /wait:0`, `dism.exe`, `net.exe`, `icacls.exe`, `pnputil.exe`, `gpresult.exe`, `Checkpoint-Computer`) with hard process timeouts, closed stdin, and async pipe reads, and batches Print Spooler restarts with a 15-second stop timeout and force-kill fallback.

---

## What's New in Version 2.4.6

1. **Anti-Freeze Execution Engine (Fixes Random Stalls on Windows 10 & 11)**:
   - Disables Console QuickEdit Mode (`ENABLE_QUICK_EDIT_MODE`) via Win32 `SetConsoleMode` at startup (guarded for non-interactive/redirected sessions) so clicking the console window no longer freezes script output until pressing `Ctrl+L` or `Enter`.
   - Added `Invoke-TimedNativeCommand` (closes stdin EOF, reads stdout/stderr asynchronously before `WaitForExit`, kills timed-out processes cleanly) for `gpupdate /force /wait:0`, `dism.exe`, `net.exe`, `nbtstat`, `ipconfig`, `klist`, `arp`, `icacls`, `pnputil`, `gpresult`, `sc.exe`, and child-process `Checkpoint-Computer`.
   - Added `Invoke-SafeSpoolerControl` (15s timeout + force-kill fallback) and deferred batch restarts (`$script:DeferSpoolerRestart`) so `AllFix`, `ExtremePath`, `Host`, and `Client` presets restart Print Spooler cleanly once at the end instead of 7 times mid-run.
   - Guards `Enable-WindowsOptionalFeature` / `dism.exe` behind feature state and `TiWorker` checks, and skips NIC EEE/Green Ethernet writes when already `Disabled` to avoid dropping LAN/RDP links.
2. **Official Microsoft Registry & Late-2026 Update Alignment**:
   - Fixed Smart App Control path (`Control\CI\Policy\VerifiedAndReputablePolicyState = 0`), Windows Protected Print (`Printers\WPP\WindowsProtectedPrintMode = 0` + removing `WindowsProtectedPrintGroupPolicyState`), RPC auth (`Printers\RPC\RpcAuthentication = 0`, removing non-standard legacy RPC registry values), `Policies\...\Printers\CopyFilesPolicy = 2`, `PrintDriverIsolationExecutionPolicy = 0`, RDP `Wds\rdpwd\fEnablePrintRDR = 1`, `LanmanWorkstation\EnableSecuritySignature = 0`, and IPv4 preference `Tcpip6\DisabledComponents = 0x20`.
   - Fixed the Nov 2025 KB typo (`KB5068861`), added Dec 2026 `KB5135566` (GDI Spooler crash fix) and Sep 2026 UNIDRV notes in `Manage-WindowsUpdate`, and added Event IDs `215` and `315` in `Parse-PrintEventLog`.
3. **Read-Only Safety, 5-Subsystem Diagnostics & Runtime Bug Fixes**:
   - Fixed `Invoke-PlanMode` so launching Plan Mode from the interactive menu always enforces read-only dry-run mode (zero registry writes).
   - Expanded `-Analyze` with a 5th subsystem (**WPP & Driver Security Policies**), fixed Win11 `26100+` false-green checks in `-Analyze` and the console HUD, added `WOW6432Node` CSR cleanup/verification for 32-bit `splwow64.exe` apps, and guarded Win10 `.GDL` checks when no Unidrv V3 driver is installed.
   - Fixed WQL backslash crashes on network printer names (`\\Server\Share`), added `ConvertTo-Win32QuotedArg` + quote-free `schtasks.exe /tr` escaping via `Invoke-TimedNativeCommand`, switched `SYSTEM` Vault & cross-user credential helpers to UTF-8 self-deleting `.ps1` scripts, switched dynamic registry/profile lookups to `-LiteralPath` (handling `[Shared]` bracketed names), validated runtime `REG_DWORD` types (`Int32`/`UInt32`) in `-Verify` and `-Plan`, added a `%TEMP%\WindowsPrinterSharingFixBackup` fallback for unprivileged `-Audit` / `-Diagnose` runs, added Win11 `24H2+` Get Help troubleshooter support, enforced `SHA-256` Authenticode signing in `build/Compile-ToExe.ps1`, and stopped the GitHub Pages HTML simulator from making `/api/*` requests that logged 404 errors.

---

## What's New in Version 2.4.5

1. **Dedicated Win10-to-Win11 `0x00000006` & `splwow64` Fix (`Module 96` / `-Fix0x006`)**:
   - Added an end-to-end 6-step fix for Windows 10 clients hitting Error `0x00000006` (`ERROR_INVALID_HANDLE`) or `splwow64.exe - Entry Point Not Found` when printing to Windows 11 24H2/25H2/26H2 (Build `26100+`) shared printers such as Epson LX-310.
   - Available from **Submenu 2 (`[10]`)**, **Submenu 7 (`[6]`)**, code **`96`** / **`fix0x006`**, or via CLI:
     ```powershell
     .\WindowsPrinterSharingFix.ps1 -Fix0x006 -ServerIP 192.168.1.10 -ShareName SharedPrinter -DriverName "EPSON LX-310 ESC/P"
     ```
2. **OS-Aware `PackagePointAndPrintOnly` Setting**:
   - On **Windows 10 (`Build < 22000`)**, sets `PackagePointAndPrintOnly = 1` across Point & Print fixes, boot/logon tasks, `-Verify`, `-Analyze`, `-Plan`, and GPO checks so Windows 11 24H2+ hosts cannot overwrite Windows 10 `UNIDRV*.DLL` files again over non-package Point and Print.
   - On **Windows 11+ (`Build >= 22000`)**, keeps `PackagePointAndPrintOnly = 0` so V3 drivers keep working on Win11 hosts and clients.
3. **Complete 10-File UNIDRV/GDL Restore + `Old\` & `*.BUD` Cache Cleanup (`Restore-Win10UnidrvCore`)**:
   - Finds `ntprint.inf_amd64_*\Amd64` folders confirmed to contain `UNIDRV.DLL` (sorted by `UNIDRV.DLL` timestamp) and restores all 10 framework files (`UNIDRV.DLL`, `UNIDRVUI.DLL`, `UNIRES.DLL`, `UNIDRV.HLP`, `STDDTYPE.GDL`, `STDNAMES.GPD`, `STDSCHEM.GDL`, `STDSCHMX.GDL`, `PSCRIPT5.DLL`, `PS5UI.DLL`).
   - Deletes stale `spool\DRIVERS\x64\3\Old\` folders and compiled `*.BUD` cache files (such as `EBSD051M.BUD`) so Unidrv rebuilds them cleanly from Windows 10 schemas.
   - Updated `PrinterFixLogon.ps1` to check `FileBuildPart >= 22000` on all 3 `UNI*.DLL` files plus missing `.GDL` files, and to stop `splwow64`, `PrintIsolationHost`, and `E_SM*` before restoring.
4. **Signed Local Driver (`InfPath`) Check, Auto Printer Binding & Live Verification**:
   - Updated Module `86` (`Invoke-PortMappingDirect`) and Module `96` to detect broken/empty-`InfPath` driver entries, re-register the signed local driver with `Add-PrinterDriver`, bind the printer with `Add-Printer` / `Set-Printer`, and test it live using `Get-PrintConfiguration` plus `Microsoft-Windows-PrintService/Admin` Level 2 event checks.
5. **Audit & Verify Improvements**:
   - Fixed the V3 file extension filter in `-Audit` (`^\.(dll|exe|gdl|gpd|bud|hlp)$`), added local driver `InfPath` reporting in `-Audit` and `-Analyze`, and expanded `-Verify` on Windows 10 to check `UNIDRV.DLL`, `UNIDRVUI.DLL`, `UNIRES.DLL`, and `.GDL` schemas.
6. **Local Sharing Model (`ForceGuest`) Detection & Safer Registry Backups (via PR #2 by `@RingoCaviar`)**:
   - `-Analyze` now inspects `HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\ForceGuest` and alerts you when Guest-only mode (`ForceGuest = 1`) maps local accounts to Guest over SMB.
   - Added **Submenu 3 -> `[11]`** to switch cleanly between **Classic (`ForceGuest = 0`)** and **Guest only (`ForceGuest = 1`)** after backing up LSA, plus an interactive prompt in Host Repair (`1 -> 3`) while leaving `AllFix` / `-SilentAllFix` non-mutating.
   - Improved `Backup-Registry` with atomic `*.orig.reg` snapshots + `-LsaOnly` rollback support, and suppressed raw object console output in interactive Verify/Analyze/Audit menus.

---

## Quick Start Guide

### Option 0: One-Liner Web Launch (No Download Required)
Open PowerShell as Administrator (`Win + X` -> **Terminal (Admin)** or **Windows PowerShell (Admin)**) and run:
```powershell
irm https://raw.githubusercontent.com/khairudinfahmi/WindowsPrinterSharingFix/main/src/WindowsPrinterSharingFix.ps1 | iex
```
*Runs the latest script directly from GitHub in memory.*

### Option 1: Official Windows Installer (Recommended)
1. Download `WindowsPrinterSharingFix_Installer.exe` from the latest [GitHub Release](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/releases).
2. Run the setup wizard (adds Start Menu shortcuts, Desktop launcher, offline HTML docs, and uninstaller).
3. Launch **Windows Printer Sharing Fix** from your Desktop (requests Administrator access automatically).

### Option 2: Portable Executable (.EXE)
1. Download `WindowsPrinterSharingFix.exe` from [GitHub Releases](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/releases).
2. Right-click the file and choose **Run as Administrator**.

### Option 3: Direct PowerShell Execution
Open an elevated PowerShell prompt (Run as Administrator) and run:
```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
& ".\src\WindowsPrinterSharingFix.ps1"
```

### Option 4: Unattended CLI Switches (Automation & RMM)
Run fixes or read-only checks directly from the command line:
```powershell
# Run all 50 ALLFIX steps unattended
.\WindowsPrinterSharingFix.exe -AllFix

# Run ALLFIX silently and reboot automatically when finished (or use -nuke)
.\WindowsPrinterSharingFix.exe -SilentAllFix

# Run the Windows 11 24H2/25H2/26H2 fix preset
.\WindowsPrinterSharingFix.exe -ExtremePath

# Fix Win10-to-Win11 Error 0x00000006 & bind a Local Port printer unattended (-PrinterName is optional)
.\WindowsPrinterSharingFix.exe -Fix0x006 -ServerIP 192.168.1.10 -ShareName SharedPrinter -DriverName "EPSON LX-310 ESC/P" -PrinterName "EPSON LX-310 (192.168.1.10)"

# Quick read-only check of 50+ registry keys, services, handles, and tasks (50 on Win11, 51 on Win10)
.\WindowsPrinterSharingFix.exe -Verify

# Dry-run of ALLFIX without modifying anything
.\WindowsPrinterSharingFix.exe -Plan

# Check configuration drift and print targeted suggestions
.\WindowsPrinterSharingFix.exe -Analyze

# Export full system and printer audit log to C:\WindowsPrinterSharingFixBackup
.\WindowsPrinterSharingFix.exe -Audit

# Run ALLFIX with verbose registry readback checks
.\WindowsPrinterSharingFix.exe -Debug

# Generate an HTML diagnostic report
.\WindowsPrinterSharingFix.exe -Diagnose

# Monitoring check (Nagios/Zabbix/RMM): exit 0 if OK, 1 if drift found
.\WindowsPrinterSharingFix.exe -Verify -NoPause

# Unattended ALLFIX without pause prompt
.\WindowsPrinterSharingFix.exe -AllFix -NoPause

# Force English UI
.\WindowsPrinterSharingFix.exe -Language EN
```

---

## Instant Error Code Quick-Lookup Matrix

Match your Windows printer error code to its cause and the matching module or CLI switch:

| Error Code / Symptom | Exact Windows Error Message | Root Cause | Recommended Action / CLI Switch |
| :--- | :--- | :--- | :--- |
| **0x0000011b** | *Operation failed with error 0x0000011b* | RPC authentication privacy requirement (`CVE-2021-1678`) added by Windows updates. | Run `[01]` or `.\WindowsPrinterSharingFix.exe -AllFix` |
| **0x00000006** / **splwow64 crash** (Win10 -> Win11) | *Operation could not be completed (error 0x00000006)* / *Entry Point Not Found (`RtlLogUnexpectedCodepath`)* | Win11 24H2+ host overwrote Win10 `UNIDRV*.DLL` files, stale `*.BUD`/CSR cache, or unsigned Point & Print driver. | Run `[96]` (`Submenu 2 -> [10]`) or `-Fix0x006` |
| **0x00000709** / **0x7c** | *Operation could not be completed (error 0x00000709)* | Point & Print elevation policy, stale connection handles, or RPC named pipe restriction. | Run `[02]`, `[56]`, or Local Port UNC Mapping `[86]` |
| **0x00000bc4** | *No printers were found* | Windows 11 defaults printer RPC to TCP instead of Named Pipes. | Run `[03]` (Sets `RpcUseNamedPipeProtocol = 1`) |
| **0x00000040** | *The specified network name is no longer available* | Stale SMB keep-alive sessions, idle timeout, or NetBIOS disabled. | Run `[07]` (Sets `KeepConn = 65535`, NetBIOS over TCP/IP) |
| **SMB Signing Refusal** | *You can't access this shared folder because your organization's security policies block unauthenticated guest access* | Windows 11 24H2/25H2 requires SMB signing (`RequireSecuritySignature`) and blocks guest logons by default. | Run `[16]` or `.\WindowsPrinterSharingFix.exe -ExtremePath` |
| **0x80070035** | *The network path was not found* | Function Discovery (`FDResPub`, `fdPHost`) or SSDP services stopped. | Run `[04]` or `[20]` (Starts discovery services) |
| **0x000006d1** | *Windows cannot connect to the printer (0x000006d1)* | Client-Side Rendering (CSR) / EMF despooling mismatch between host and client. | Run `[05]` (Sets `ForceCSREMFDespooling = 0` & `RemovePrintersAtLogoff = 0`) |
| **0x80070005** | *Access is denied* | Missing NTFS permissions on `C:\Windows\System32\Spool\Printers`. | Run `[06]` (Grants `S-1-1-0` Everyone ACL on spool folder) |
| **0x00000002** | *The system cannot find the file specified* | `CopyFilesPolicy` blocking remote driver copy from the host PC. | Run `[08]` (Sets `Policies\...\Printers\CopyFilesPolicy = 2`) |
| **0x0000007e** | *The specified module could not be found* | Missing `mscms.dll` or 32-bit/64-bit RPC driver mismatch. | Run `[09]` (Restores `mscms.dll` & sets architecture keys) |
| **0x00000057** (Error 87) | *The parameter is incorrect* | Workgroup Point & Print `InForest`/`TrustedServers` lock or Win11 25H2/26H2 Add-Printer bug. | Run `[56]` or Local Port UNC Mapping `[86]` |
| **0x000006ba** / **0x000006be** | *The RPC server is unavailable* / *The remote procedure call failed* | `RpcSs`/`Spooler` stopped, firewall blocking TCP 135/445, or broken Spooler driver crash (also fixed by Dec 2026 `KB5135566`). | Run `[31]`, `[32]`, `[14]`, or `[69]` |
| **0x00000003** | *The system cannot find the path specified* | Corrupted V3 driver files or missing local spool path after Win10/Win11 driver mismatch. | Run `[96]` (`-Fix0x006`) or `[86]` |
| **0x0000052e** | *The user name or password is incorrect* | Host `Lsa\ForceGuest = 1` forcing local accounts to Guest, or stale cached credentials. | Run `Submenu 3 -> [11]` on Host, or `[60]` / `[61]` on Client |
| **WPP / Smart App Control** | *Blocked third-party V3/V4 driver install on Win11 24H2+* | Windows Protected Print Mode (`WindowsProtectedPrintMode = 1`) or Smart App Control (`CI\Policy`) blocking vendor drivers. | Run `[59]` (WPP) and `[55]` (SAC), or `[83]` Extreme Path |
| **Morning Disconnection** | *Printer offline after morning boot* | Print Spooler started before Wi-Fi/DHCP finished connecting. | Run `.\WindowsPrinterSharingFix.exe -AllFix` (adds `PrinterFixLogonReconnect`) |

---

## Menu & Submenu Reference (v2.4.6)

The console provides **96 direct module codes (`1`–`96`)**, grouped into 8 submenus plus built-in help:

<p align="center">
  <img src="assets/console-preview.svg" alt="Windows Printer Sharing Fix Terminal Interface" width="100%">
</p>

```text
======================================================================================
   WINDOWS PRINTER SHARING FIX  |  Windows Network Printer Repair Tool
   Version: 2.4.6  |  System: WINDOWS 11 PRO 25H2 26200 64-BIT
   Computer: DESKTOP-OFFICE01  |  User: Administrator
   STATUS: Spooler [RUNNING] | Network [PRIVATE] | SMB Signing [OK] | Pass Sharing [OFF]
======================================================================================

  [1] Quick & Automated Solutions (ALLFIX & Modern Win 11)
  [2] Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)
  [3] Network, File & Printer Sharing (SMB) & Firewall
  [4] Print Spooler Service & Print Queue Maintenance
  [5] Driver Management & Ghost / USB Printer Cleanup
  [6] Credentials, Access Rights & Security (Vault, LSA, UAC)
  [7] Port Mapping & Manual Connections (UNC Port Map & TCP/IP)
  [8] Backup, System Diagnostics & Recovery
  [9] Help & Usage Guide

  [L] Switch Language (English / Indonesia)
  [?] Display Module Help (e.g., ? 84 or help 96)
  [0] Exit Application
```

---

### Submenu 1: Quick & Automated Solutions (ALLFIX & Modern Win 11)
One-click routines covering common and Windows 11-specific sharing issues.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **ALLFIX - Run 50 Automated Fixes Simultaneously** | `[84]` | Runs 50 steps across registry, Group Policy, RPC, SMB, firewall, and Print Spooler. |
| **2** | **Extreme Path for Modern Windows 11 (24H2 / 25H2 / 26H2 & ARM64)** | `[83]` | Configures RPC over Named Pipes, disables mandatory SMB signing, sets NTLMv2 fallback, and disables WPP restrictions on recent Win11 builds. |
| **3** | **Optimize Host / Print Server PC (Connected directly to printer)** | `Preset` | For the PC connected via USB: enables remote RPC spooler endpoint, sets Private network, opens guest/firewall/WSD rules, sets `winprint`/RAW, and enables SCM auto-restart. |
| **4** | **Optimize Client PC (Connecting to shared printer over network)** | `Preset` | For client PCs: enables RPC Named Pipes, clears Point & Print prompts, disables client SMB signing, restores V3 DLLs, and flushes DNS. |
| **5** | **Silent ALLFIX (Automated Fixes + Immediate Reboot)** | `[85]` | Runs ALLFIX with no prompts and immediately reboots when done. |
| **6** | **Manage Windows Updates & Block Printer-Breaking Patches** | `[69]` | Pause updates for 35 days, remove specific KB updates via DISM, or toggle Windows Update services. |
| **7** | **Run ALLFIX in Debug Mode (Verbose Registry & Service Verification)** | `[95]` | Runs ALLFIX and verifies each registry write via readback (`[DEBUG][OK]` / `[MISMATCH]` / `[FAIL]`). |
| **8** | **Simulate ALLFIX in Plan Mode (100% Read-Only Dry-Run Simulation)** | `[94]` | Previews what ALLFIX would change or remove without modifying the system. |

---

### Submenu 2: Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)
Individual fixes mapped to specific Windows network printing error codes.

| # | Menu Option | Code | What It Fixes |
| :---: | :--- | :---: | :--- |
| **1** | **Error 0x0000011b - Patch RPC Authentication Block (RpcAuthnLevelPrivacy)** | `[01]` | Sets `RpcAuthnLevelPrivacyEnabled = 0` under `Control\Print` (`CVE-2021-1678`). |
| **2** | **Error 0x00000709 / 0x00000006 - Network Printer Connection & Invalid Handle (Point and Print / RPC)** | `[02]` | Applies RPC Named Pipes + Point & Print policies, clears stale CSR (64-bit & `WOW6432Node`)/HKCU handles, sets `CopyFilesPolicy = 2`, and restores Win10 UNIDRV files. |
| **3** | **Error 0x00000bc4 - No Printers Were Found (Enforce RPC Named Pipes)** | `[03]` | Sets `RpcUseNamedPipeProtocol = 1` and `RpcProtocols = 7`, then restarts Spooler. |
| **4** | **Error 0x80070035 - Network Path Not Found (Initialize Discovery Services)** | `[04]` | Sets `fdPHost`, `FDResPub`, `SSDPSRV`, and `upnphost` to Automatic and starts them. |
| **5** | **Error 0x000006d1 - Disable Client-Side Rendering (CSR)** | `[05]` | Sets `ForceCSREMFDespooling = 0`, sets `RemovePrintersAtLogoff = 0` on `Client Side Rendering Print Provider`, and restarts Spooler. |
| **6** | **Error 0x80070005 - Access Denied to Spooler Folder (Reset Universal ACL Permissions)** | `[06]` | Resets NTFS ACLs on `C:\Windows\System32\Spool\Printers` and grants Full Control to `S-1-1-0` (Everyone). |
| **7** | **Error 0x00000040 - Network Name Is No Longer Available (KeepConn & Ports)** | `[07]` | Sets `KeepConn = 65535`, extends session timeout to 300s, enables NetBIOS over TCP/IP, and checks `win32spl.dll`. |
| **8** | **Error 0x00000002 - Driver File Copy Policy Block (CopyFilesPolicy Ingestion)** | `[08]` | Sets `Policies\...\Printers\CopyFilesPolicy = 2` so clients can download queue-specific driver files from the host. |
| **9** | **Error 0x0000007e - RPC Driver Bitness Mismatch (32-bit & 64-bit Systems)** | `[09]` | Restores missing `mscms.dll` into `x64\3` / `W32X86\3` and sets cross-architecture compatibility keys. |
| **10** | **Error 0x00000006 / splwow64 - Win10-to-Win11 UNIDRV Restore & Local-Port Fix** | `[96]` | Stops `Spooler`/`splwow64`/`PrintIsolationHost`/`E_SM*`, restores all 10 Win10 UNIDRV/GDL files, deletes `Old\` and `*.BUD`, cleans target CSR server cache, sets `PackagePointAndPrintOnly = 1` on Win10, validates signed local driver `InfPath`, binds Local Port printer, and verifies live via `Get-PrintConfiguration`. |

---

### Submenu 3: Network, File & Printer Sharing (SMB) & Firewall
Network profile, SMB signing, discovery services, and firewall rules.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Switch Network Profile to Private (Required for printer sharing)** | `[11]` | Changes active adapters from Public to Private so Windows allows printer sharing and discovery. |
| **2** | **Open Passwordless Sharing (Guest Access & Anonymous Sharing)** | `[12]` | Sets `AllowInsecureGuestAuth = 1`, `everyoneincludesanonymous = 1`, and `LimitBlankPasswordUse = 0` for local LANs. |
| **3** | **Disable SMB Signing Requirement (Fix Win 11 connection to Printer/NAS)** | `[16]` | Sets `RequireSecuritySignature = 0` on `LanmanWorkstation` and `LanmanServer` for Windows 11 24H2+. |
| **4** | **Manage SMB Protocols (Ensure Modern SMB2/SMB3 & SMB 1.0 Settings)** | `[15] & [17]` | Verifies SMB2/SMB3 and provides an optional toggle for legacy SMBv1 on older print servers/NAS. |
| **5** | **Open Windows Firewall Rules for File & Printer Sharing (Including WSD Port 3702)** | `[14] & [21]` | Allows inbound TCP 445, 139, 135 and UDP 137, 138, 3702 (WSD), 5353 (mDNS) in Windows Firewall. |
| **6** | **Enable Automatic Device Discovery (mDNS, LLMNR, and WSD Discovery)** | `[20] & [30]` | Starts Windows discovery services so shared printers show up in Network Explorer. |
| **7** | **Set Network Provider Order & Resolve Virtual Hyper-V/WSL Conflicts** | `[18] & [23]` | Moves `LanmanWorkstation` to the top of network provider order and avoids virtual switch routing conflicts. |
| **8** | **Total Network & DNS Cache Refresh (Flush DNS, NetBIOS & SMB Session Purge)** | `[10] & [27]` | Flushes DNS cache, re-registers DNS, runs `nbtstat -RR`, and clears stale SMB sessions safely without kernel resets. |
| **9** | **Disable IPv6 Protocol Stack (Use if office LAN is pure IPv4)** | `[19]` | Sets `Tcpip6\Parameters\DisabledComponents = 0x20` to prefer IPv4 over IPv6 in IPv4-only offices without breaking core Windows components. |
| **10** | **Install IPP / Mopria Sharing Foundation & Legacy LPR/LPD Protocols** | `[22] & [24]` | Enables Internet Printing Client (IPP) and LPR/LPD features for network MFPs and legacy print servers. |
| **11** | **Switch local sharing mode (Classic / Guest only)** | `3 -> 11` | Checks `Lsa\ForceGuest` and lets you switch between Classic (`0`, named local accounts) and Guest only (`1`) with automatic LSA-only backup/rollback. |

---

### Submenu 4: Print Spooler Service & Print Queue Maintenance
Spooler crashes, jammed print queues, service dependencies, and auto-restart recovery.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Clean Spooler Reset & Purge Jammed Print Queue Files (.spl/.shd)** | `[31] & [37]` | Stops Spooler + `splwow64`/`PrintIsolationHost`/`E_SM*`, deletes stuck `.spl`/`.shd` files, and restarts Spooler. |
| **2** | **Configure Native Spooler Recovery on Crash (Auto-Restart in 2s via SCM)** | `[34]` | Sets `sc.exe failure spooler` to restart Print Spooler in 2 seconds on crash. |
| **3** | **Deploy / Remove Spooler Watchdog Scheduled Task** | `[36] & [90]` | Toggles the optional 5-minute `SpoolerWatchdog` task on or off (`[90]`). |
| **4** | **Repair & Reset Spooler Registry Dependencies (RPCSS & HTTP)** | `[35] & [38]` | Resets `DependOnService` to defaults (`RPCSS`, `http`) so third-party entries cannot stop Spooler from starting. |
| **5** | **Restart Core System RPC & DCOM Services** | `[32]` | Checks and starts `RpcSs` and `DcomLaunch` to fix *"The RPC server is unavailable"*. |
| **6** | **Restart Remote Spooler Service on Target Computer** | `[33]` | Restarts Print Spooler on a remote PC via Windows SCM/RPC (`sc.exe \\target`). |

---

### Submenu 5: Driver Management & Ghost / USB Printer Cleanup
Driver locks, orphaned packages, ghost copies, browser printing, and default printer locks.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Force-Kill Locking Driver Processes ('Driver is in use')** | `[44]` | Ends `splwow64.exe`, `printfilterpipelinesvc.exe`, and `PrintIsolationHost.exe` so locked driver files can be removed or updated. |
| **2** | **Disable Print Driver Isolation (Prevent separate process crashes)** | `[40]` | Sets `PrintDriverIsolationExecutionPolicy = 0` under `Policies\Windows NT\Printers` to stop driver sandbox crashes. |
| **3** | **Clean Stale & Corrupted Drivers (Driver Sweeper via pnputil)** | `[43]` | Removes orphaned OEM printer packages via `pnputil` while skipping drivers used by installed printers. |
| **4** | **Remove Ghost & Duplicate USB Printers (Copy 1, Copy 2, dead ports)** | `[45] & [46]` | Cleans duplicate "Copy 1/2" printers and unused virtual USB ports. |
| **5** | **Repair Universal V4 Print Class Drivers & Switch PCL / PostScript Mode** | `[41] & [42]` | Repairs V4 class drivers (x64 & ARM64) and switches rendering mode between PCL and PostScript. |
| **6** | **Fix Web Browser Printing (Chrome/Edge Sandbox & Modern UWP Apps)** | `[47] & [49]` | Fixes frozen print preview dialogs in Chrome, Edge, and UWP apps. |
| **7** | **Reinstall Windows Virtual Built-in Printers (Microsoft Print to PDF / XPS)** | `[48]` | Re-enables missing *Microsoft Print to PDF* and *Microsoft XPS Document Writer*. |
| **8** | **Lock Default Printer Permanently (Prevent automatic location switching)** | `[50] & [51]` | Sets `LegacyDefaultPrinterMode = 1` and locks your default printer in HKCU. |
| **9** | **Sanitize Printer Share Names (Strip spaces and illegal characters)** | `[53]` | Replaces spaces and invalid symbols in shared printer names with underscores (`_`). |
| **10** | **Open Print Server Properties Management Console** | `[39]` | Opens `printmanagement.msc` (or `printui.exe /s /t2`) to view or edit drivers, ports, and custom paper forms. |
| **11** | **Force-Uninstall Specific Problematic Printer** | `[46]` | Force-removes a stuck printer queue via `printui` and registry cleanup. |

---

### Submenu 6: Credentials, Access Rights & Security (Vault, LSA, UAC)
Windows Vault credentials, NTLMv2 alignment, Point & Print policies, and Windows 11 security settings.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Save Printer Credentials (Username & Password) to Windows Vault** | `[60]` | Saves host credentials (IP + hostname) to both user Vault and `SYSTEM` Vault via `cmdkey`. |
| **2** | **Clean Stale/Outdated Printer Credentials from Windows Vault** | `[61]` | Deletes outdated host credentials from Windows Vault to fix repeated "Access Denied" errors. |
| **3** | **Deploy Login Credentials to All User Profiles on This Machine** | `[63]` | Applies saved printer credentials across all local user profiles on shared PCs. |
| **4** | **Bypass Administrator UAC Network Token Filter for Workgroups** | `[57]` | Sets `LocalAccountTokenFilterPolicy = 1` for Workgroup administrative access. |
| **5** | **Align NTLMv2 Authentication Response (LmCompatibilityLevel)** | `[58]` | Sets `LmCompatibilityLevel` to match NTLMv2 across mixed Windows versions. |
| **6** | **Relax Strict Security Protections (LSA Protection, Smart App Control, Credential Guard)** | `[54], [55], [62]` | Adjusts `RunAsPPL`, Smart App Control, and `LsaCfgFlags` when they block Workgroup NTLM sharing. |
| **7** | **Manage Windows Protected Print / WPP (Win 11 Driver Mode)** | `[59]` | Disables Windows Protected Print (WPP) when Windows 11 blocks third-party V3 printer drivers. |
| **8** | **Bypass Point and Print Driver Restrictions (Elevation Override)** | `[56]` | Configures Workgroup Point & Print policies (`InForest = 0`, `TrustedServers = 0`, `RestrictDriverInstallationToAdministrators = 0`, OS-aware `PackagePointAndPrintOnly`). |
| **9** | **Fix Printer Redirection on Remote Desktop Connections (RDP)** | `[52]` | Enables local printer redirection in Terminal Services RDP settings. |

---

### Submenu 7: Port Mapping & Manual Connections (UNC Port Map & TCP/IP)
Direct port mapping and network printer discovery when standard sharing fails.

<p align="center">
  <img src="assets/console-preview-submenu7.svg" alt="Remote Printer Scanner and 1-Click Port Mapping" width="100%">
</p>

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Map Local Port to UNC Share (Auto-Scan or Manual Bypass for Error 0x00000709 / 0x00000006)** | `[86]` | Scans a host or accepts a manual `\\HOST\PRINTER` path, creates the Local Port (API or Registry fallback), copies the UNC path, and offers 1-click signed local driver binding. |
| **2** | **Remove Previously Created Local UNC Port Mapping** | `[87]` | Removes an existing Local UNC port via API or Registry cleanup. |
| **3** | **Convert WSD Printer Port to Stable Standard TCP/IP Socket** | `[26]` | Moves WSD printers to standard Raw TCP/IP (Port 9100) to stop random "Offline" drops. |
| **4** | **Add Standard TCP/IP Printer Port Manually** | `[29]` | Creates a Raw TCP/IP printer port (Port 9100) from a static IP address. |
| **5** | **Scan & Discover Shared Printers on Network (Live Network Discovery)** | `[25]` | Probes ports 445/135 (< 1s timeout), lists shared printers over SMB/RPC, copies UNC paths to clipboard, and launches 1-click Local Port mapping. |
| **6** | **1-Click Fix 0x00000006 & Bind Local-Port Printer (Win10 -> Win11 24H2/25H2)** | `[96]` | Restores 10 Win10 UNIDRV/GDL files, clears `Old\`/`*.BUD` + target CSR cache, locks `PackagePointAndPrintOnly = 1` on Win10, validates signed driver `InfPath`, binds Local Port printer, and verifies live with `Get-PrintConfiguration`. |

---

### Submenu 8: Backup, System Diagnostics & Recovery
Registry backups, rollback, connectivity checks, and read-only diagnostic modes.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Backup Printer & Network Registry (Always Recommended Before Fixes)** | `[64]` | Exports 7 registry hives (`Print`, `PrintersPolicy`, `LanmanWorkstationPolicy`, `LanmanServerPolicy`, `LanmanWorkstation`, `LanmanServer`, `LSA`) to `C:\WindowsPrinterSharingFixBackup`. |
| **2** | **Rollback Registry from Previous Backup Snapshot** | `[65]` | Restores exported `.reg` backups and removes script-added policy keys and scheduled tasks. |
| **3** | **Create System Restore Point for System Rollback** | `[66]` | Creates a Windows System Restore Point before major changes. |
| **4** | **Scan & Repair System Files (SFC /scannow & DISM)** | `[67]` | Runs `sfc /scannow` and `dism /online /cleanup-image /restorehealth`. |
| **5** | **Test Network Connectivity & Scan Ports (Ping & Port 135/445)** | `[74]` | Tests ICMP ping and TCP ports 445 (SMB) and 135 (RPC) against a target host. |
| **6** | **Audit & Analyze Print Service Event Logs (Event Log Parser)** | `[76] & [78]` | Reads recent PrintService error events and maps Event IDs to matching fixes. |
| **7** | **Generate Interactive HTML Diagnostic Report** | `[79]` | Saves system, network, spooler, driver, and registry info into a standalone HTML report. |
| **8** | **Scan Active Directory Domain Policy / GPO Intervention** | `[80]` | Checks whether Domain GPOs are overriding local printer sharing registry keys. |
| **9** | **Backup & Migrate Printers to Another Computer (PrintBRM)** | `[81]` | Exports or imports printer queues, drivers, and ports using `PrintBrm.exe`. |
| **10** | **Force Printer Status to 'Online' (If stuck offline)** | `[71]` | Clears `WorkOffline` flags via CIM/WMI to bring stuck printers back online. |
| **11** | **Open Windows Services Console (services.msc)** | `[72]` | Opens `services.msc`. |
| **12** | **Open Repair Execution Log File (Log Manager)** | `[75]` | Opens `C:\WindowsPrinterSharingFixLog.txt` in Notepad. |
| **13** | **Quick System Diagnostics Audit** | `[77]` | Prints a quick check of Spooler, network profile, SMB signing, and password sharing. |
| **14** | **Verify Mode - Quick Verification of 50+ Fix Values (Read-Only)** | `[91]` | Checks 50+ expected registry keys, handles, V3 DLLs, services, and tasks (50 on Win11, 51 on Win10) without changing anything. |
| **15** | **Analyze Mode - Drift & Root-Cause Analysis (Read-Only)** | `[92]` | Inspects 5 subsystems (RPC, Point & Print, handles/V3 drivers, SMB/network, WPP/driver security) and lists targeted next steps. |
| **16** | **Audit Mode - Full System Audit & Export Report (Read-Only)** | `[93]` | Exports OS build, registry checks, installed printers, driver `InfPath` list, V3 spool files, and recent PrintService errors to `C:\WindowsPrinterSharingFixBackup\Audit_*.txt`. |
| **17** | **Plan Mode - Dry-Run Simulation of ALLFIX (Read-Only)** | `[94]` | Shows `[PLAN-OK]`, `[PLAN-CHANGE]`, and `[PLAN-REMOVE]` for all target keys with zero writes. |

---

### Submenu 9: Help & Usage Guide
Built-in guides, offline documentation, OS detection, and Windows troubleshooter.

| # | Menu Option | Code | Description |
| :---: | :--- | :---: | :--- |
| **1** | **Show Quick Guide & Office Troubleshooting Flow** | `[Help]` | Shows a quick troubleshooting checklist in the console. |
| **2** | **Open Offline HTML Documentation in Browser** | `[HTML]` | Opens `docs/documentation.html` in your default browser (downloads automatically if running via `irm | iex`). |
| **3** | **Detect Current Windows Version & Architecture** | `[73]` | Displays Windows edition, build number, and architecture (x64 / ARM64). |
| **4** | **Run Windows Built-in Printer Troubleshooter (Get Help / msdt)** | `[70]` | Launches the Get Help Printer Troubleshooter on Windows 11 24H2+ or `msdt.exe` on Windows 10. |

---

## How Persistence Works

When you run **ALLFIX `[84]`** or **Extreme Path `[83]`**, the tool sets up backup and startup tasks so fixes survive reboots and Windows Updates:

1. **Pre-Change Registry Backup**: Exports 7 registry hives to `C:\WindowsPrinterSharingFixBackup` (preserving original `*.orig.reg` snapshots) before modifying anything.
2. **Group Policy Refresh (`gpupdate /force /wait:0`)**: Refreshes local policy cache with a 15-second timeout before writing registry overrides.
3. **Startup & Logon Tasks**:
   - `PrinterFixPostUpdate` (on system boot): Re-applies RPC, SMB guest, and OS-aware Point & Print policies if a Windows Update resets them, without wiping existing user printer connections.
   - `PrinterFixLogonReconnect` (on user logon): Waits for network readiness, keeps the network Private, locks `LegacyDefaultPrinterMode = 1`, clears Epson monitor locks, and restores native Win10 UNIDRV/GDL files if overwritten by Win11.
   - `PrinterFixNetworkWatchdog` (every 15 minutes): Switches `Public` network profiles back to `Private` if a router reboot or reconnect flips them.
   - `SpoolerWatchdog` (optional, every 5 minutes): Restarts Print Spooler if stopped (toggle via `[4] -> [3]` or `[90]`).
   - *All tasks allow running on battery power (`AllowStartIfOnBatteries`, `DontStopIfGoingOnBatteries`) so laptops do not skip them.*
4. **Spooler Crash Auto-Restart (SCM)**: Configures `sc.exe failure spooler` to restart Print Spooler 2 seconds after a crash with no background script overhead.
5. **Session & Cache Cleanup**: Runs `klist purge`, `ipconfig /flushdns`, and `nbtstat -RR` to clear stale tickets, DNS entries, and NetBIOS names.

---

## Frequently Asked Questions (FAQ)

### Why does Windows 11 24H2 refuse to connect to my Windows 10 shared printer?
Starting with Windows 11 24H2, Microsoft turned on mandatory **SMB Signing** (`RequireSecuritySignature`) for clients and blocked unauthenticated guest logons. Connecting to a Windows 10 host or older NAS without SMB signing fails with *"The specified network name is no longer available"* or *"Your organization's security policies block unauthenticated guest access"*. Run **Extreme Path `[83]`** or **Submenu 3 -> Option [3] `[16]`** to relax client SMB signing and allow LAN guest access.

### Why does Windows 10 throw Error `0x00000006` or `splwow64.exe - Entry Point Not Found` on a Windows 11 24H2/25H2 shared printer?
Recent Windows 11 builds (`26100+`) ship updated Type 3 driver framework DLLs (`UNIDRV.DLL`, `UNIDRVUI.DLL`, `UNIRES.DLL`) that import `RtlLogUnexpectedCodepath`, which does not exist on Windows 10. Double-clicking `\\Win11Host\Printer` in Explorer copies those DLLs onto Windows 10 and breaks Type 3 drivers (like Epson LX-310). Run **Module `[96]`** (`Submenu 2 -> [10]` or `-Fix0x006`) on the Windows 10 client: it restores native Windows 10 UNIDRV/GDL files, clears `Old\` and `*.BUD` caches, sets `PackagePointAndPrintOnly = 1` so Windows 11 cannot overwrite them again, binds the printer via a Local Port with your signed local driver, and verifies it live with `Get-PrintConfiguration`.

### Do I need to run this tool on the Host PC, the Client PC, or both?
- **Host PC (USB-connected to the printer)**: Run **Submenu 1 -> Option [3]** (Host PC preset).
- **Client PC (connecting over LAN)**: Run **Submenu 1 -> Option [4]** (Client PC preset), or **Module `[96]`** if connecting Win10 to a Win11 24H2+ host.
- **Whole Office / Workgroup**: Running **ALLFIX `[84]`** on both host and client PCs aligns all RPC, SMB, firewall, and Point & Print settings.

### Will my printer sharing settings survive monthly Windows Updates (Patch Tuesday)?
Yes. ALLFIX registers the `PrinterFixPostUpdate` boot task so critical RPC, SMB, and Point & Print settings are re-applied on startup if a cumulative update resets them.

### How is this different from older 2021 PrintNightmare `.bat` scripts?
Old 2021 scripts usually only set `RpcAuthnLevelPrivacyEnabled = 0`. They do not cover Windows 11 24H2/25H2 SMB signing blocks, RPC Named Pipes (`0x00000bc4`), Win10-to-Win11 `UNIDRV.DLL` crashes (`0x00000006` / `splwow64`), `CopyFilesPolicy` (`0x00000002`), Epson language monitor hangs, or morning cold-boot disconnects. This tool bundles 96 targeted modules and read-only diagnostics for current Windows 10, 11, and Server releases.

### Why does my shared printer show offline every morning?
Print Spooler often starts before Wi-Fi or DHCP finishes getting an IP address during cold boot. Running **ALLFIX `[84]`** installs `PrinterFixLogonReconnect`, disables Fast Startup and NIC power saving, and locks your default printer across local user profiles.

---

## Building and Compiling from Source

### Prerequisites
- Windows 10 / 11 / Server (x64 or ARM64)
- PowerShell 5.1+
- Inno Setup 6 (for building the installer)

### Compile Portable Executable & Setup Installer
```powershell
powershell -ExecutionPolicy Bypass -File build\Compile-ToExe.ps1
```
This compiles `release\WindowsPrinterSharingFix.exe`, builds `release\WindowsPrinterSharingFix_Installer.exe` with Inno Setup, bundles `docs\documentation.html`, refreshes console previews in `assets\`, and signs both executables with Authenticode.

---

## Support & Donations

If **Windows Printer Sharing Fix** helped fix your office printer sharing or saved you troubleshooting time, you can support maintenance here:

<p align="left">
  <img src="https://img.shields.io/badge/QRIS-All_Banks_%26_E--Wallets-ED1C24?style=for-the-badge" alt="QRIS">
  <img src="https://img.shields.io/badge/Bitcoin-Native_SegWit-F7931A?style=for-the-badge&logo=bitcoin&logoColor=white" alt="Bitcoin">
  <img src="https://img.shields.io/badge/Ethereum_%26_EVM-Multi--Chain-627EEA?style=for-the-badge&logo=ethereum&logoColor=white" alt="Ethereum">
  <img src="https://img.shields.io/badge/Solana-Mainnet-14F195?style=for-the-badge&logo=solana&logoColor=black" alt="Solana">
</p>

### 1. Indonesian Domestic Payment (QRIS)
Supports all Indonesian mobile banking apps and e-wallets (BCA, Mandiri, BRI, BNI, CIMB, GoPay, OVO, Dana, ShopeePay):

<details>
  <summary><b>Click to view QRIS payment barcode</b></summary>
  <br>
  <p align="center">
    <img src="assets/qris-donation.png" alt="QRIS Payment Barcode" width="300">
  </p>
</details>

### 2. Cryptocurrency Wallets
Click the copy button on the right side of each box to copy the address:

#### Bitcoin (BTC)
*Network: Native SegWit (BTC)*
```text
bc1qdyw2j97femzh32zrjc45rkew6q244atf8p8gpv
```

#### Ethereum & EVM Chains (ETH, BNB, USDT, USDC)
*Supported Networks: Ethereum, BNB Smart Chain, Arbitrum, Base, Linea, Polygon*
```text
0x36e17e832a5eE64403A432d0D6dE0fc92C47A479
```

#### Solana (SOL)
*Network: Solana Mainnet*
```text
26kFkv96Mn2bPzZM8KLqforDaQcRntLaW8AAGsWBEsbD
```

---

## License and Contribution

Licensed under the **GNU General Public License v3.0 (GPL-3.0)**. Free to use, modify, and distribute for personal or commercial use.

Bug reports, feedback, and pull requests are welcome via [GitHub Issues](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/issues) or [CONTRIBUTING.md](CONTRIBUTING.md).
