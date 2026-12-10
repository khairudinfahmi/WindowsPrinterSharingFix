# Security Policy

## Supported Versions

Security fixes and updates are provided for the latest release line:

| Version | Supported |
| :--- | :---: |
| 2.4.x | Yes |
| < 2.4.0 | No |

## Verifying Release Binaries

Official `.exe` releases (`WindowsPrinterSharingFix.exe` and `WindowsPrinterSharingFix_Installer.exe`) are signed with Authenticode using the public certificate published in `assets/publisher.cer`.

You can check a downloaded binary in PowerShell before running it:

```powershell
Get-AuthenticodeSignature .\WindowsPrinterSharingFix.exe | Format-List Status, SignerCertificate
```

You can also inspect the full source code directly in `src/WindowsPrinterSharingFix.ps1` or run in read-only mode (`-Plan`, `-Verify`, `-Analyze`, `-Audit`) before making any system changes.

## Important Security Notes

This utility modifies Windows Registry policies (such as `RpcAuthnLevelPrivacyEnabled`, SMB signing, and Point & Print settings) specifically to fix local LAN / Workgroup printer sharing failures.

- Always review changes first using `-Plan` (100% read-only dry-run).
- Registry backups are saved to `C:\WindowsPrinterSharingFixBackup` before changes are applied and can be restored anytime using Option `[65]` (`Rollback-Registry`).
- Only use relaxed Workgroup sharing settings on trusted local office or home networks.

## Reporting a Vulnerability

If you find a security bug or unintended side effect in the script or build files:

1. Do **not** post exploit details in public issues if it affects user security.
2. Report it privately using **GitHub Security Advisories** (`Security` tab -> `Report a vulnerability`) on this repository, or open a minimal issue asking for private contact.
3. Include your Windows build number, PowerShell version, and clear steps to reproduce.
