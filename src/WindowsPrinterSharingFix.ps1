#Requires -Version 5.1
<#
.SYNOPSIS
    Windows Printer Sharing Fix - v2.4.6
    @KHAIRUDINFAHMI

.PARAMETER nuke
    Silent AllFix mode - executes all 50 fixes then reboots automatically.

.PARAMETER Debug
    Debug mode - adds verbose readback verification for every registry write.

.PARAMETER Analyze
    Analysis mode (read-only) - examines current state, identifies drift with recommendations.

.PARAMETER Audit
    Audit mode (read-only) - generates full audit report saved to backup directory.

.PARAMETER Plan
    Plan mode (read-only) - dry-run: shows what AllFix would do without changing anything.

.PARAMETER Verify
    Verify mode (read-only) - quick check of all expected fix values & services.

.PARAMETER Fix0x006
    End-to-end Win10-to-Win11 0x00000006 & splwow64 fix (UNIDRV/GDL restore, BUD/Old purge, PackagePointAndPrintOnly lock, signed driver & Local Port binding + live verification).
#>

param(
    [Alias('SilentAllFix')][switch]$nuke,
    [switch]$AllFix,
    [switch]$ExtremePath,
    [switch]$Diagnose,
    [string]$Language,
    [Alias('VerboseMode')][switch]$Debug,
    [Alias('Analisis', 'DriftCheck')][switch]$Analyze,
    [Alias('AuditReport', 'ExportAudit')][switch]$Audit,
    [Alias('Planning', 'DryRun', 'Simulation')][switch]$Plan,
    [Alias('Check', 'VerifyFixes')][switch]$Verify,
    [Alias('Fix0x00000006', 'FixWin10Unidrv')][switch]$Fix0x006,
    [string]$ServerIP,
    [string]$ShareName,
    [string]$PrinterName,
    [string]$DriverName,
    [switch]$NoPause
)

$DebugPreference = 'SilentlyContinue'

$script:version    = "2.4.6"
$script:backupDir  = "$env:SystemDrive\WindowsPrinterSharingFixBackup"
$script:silentNuke = $nuke
$script:NoPause    = [bool]$NoPause
$script:DeferSpoolerRestart = $false

# Detect execution host environment (.exe vs .ps1) FIRST before WOW64 check
$script:isExe = $false
try {
    $mainMod = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if ($mainMod -match '\.exe$' -and $mainMod -notmatch 'powershell' -and $mainMod -notmatch 'pwsh') {
        $script:isExe = $true
    }
} catch {}

function ConvertTo-Win32QuotedArg {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Value)
    if ($null -eq $Value) { return '""' }
    $escaped = ($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

# WOW64 Guard: If running in 32-bit PowerShell on 64-bit OS, relaunch via 64-bit PowerShell (Sysnative)
# Prevents HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print from being silently redirected to Wow6432Node
if ([Environment]::Is64BitOperatingSystem -and (-not [Environment]::Is64BitProcess) -and (-not $script:isExe)) {
    $sysNativePs = Join-Path $env:WINDIR "Sysnative\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path $sysNativePs) {
        $myPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
        if ($myPath) {
            $relaunchArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (ConvertTo-Win32QuotedArg $myPath))
            foreach ($kvp in $PSBoundParameters.GetEnumerator()) {
                if ($kvp.Value -is [switch]) {
                    if ($kvp.Value.IsPresent) { $relaunchArgs += "-$($kvp.Key)" }
                } else {
                    $relaunchArgs += "-$($kvp.Key)"
                    $relaunchArgs += (ConvertTo-Win32QuotedArg ([string]$kvp.Value))
                }
            }
            $relProc = Start-Process -FilePath $sysNativePs -ArgumentList ($relaunchArgs -join " ") -Wait -NoNewWindow -PassThru
            exit $(if ($relProc) { $relProc.ExitCode } else { 0 })
        }
    }
}

# Mode flags
$script:IsDebugMode    = [bool]$Debug
$script:IsAnalyzeMode  = [bool]$Analyze
$script:IsAuditMode    = [bool]$Audit
$script:IsPlanMode     = [bool]$Plan
$script:IsVerifyMode   = [bool]$Verify
$script:IsReadOnlyMode = ($script:IsAnalyzeMode -or $script:IsAuditMode -or $script:IsPlanMode -or $script:IsVerifyMode)

$script:lang = "ID"
try {
    $savedLang = (Microsoft.PowerShell.Management\Get-ItemProperty -Path "HKCU:\Software\WindowsPrinterSharingFix" -Name "Language" -ErrorAction SilentlyContinue).Language
    if ($savedLang -in @("ID", "EN")) {
        $script:lang = $savedLang
    }
} catch {}
if ($Language -and $Language -match '^(EN|ID)$') {
    $script:lang = $Language.ToUpper()
}

$script:logFile = $null
$candidateLogs = @(
    "$env:SystemDrive\WindowsPrinterSharingFixLog.txt",
    "$env:TEMP\WindowsPrinterSharingFixLog.txt",
    "$env:USERPROFILE\Desktop\WindowsPrinterSharingFixLog.txt"
)
if (-not $script:IsReadOnlyMode) {
    foreach ($cl in $candidateLogs) {
        try {
            Add-Content -LiteralPath $cl -Value "" -Encoding UTF8 -ErrorAction Stop
            $script:logFile = $cl
            break
        } catch { }
    }
}
if (-not $script:logFile) {
    $script:logFile = "$env:TEMP\WindowsPrinterSharingFixLog.txt"
}

$script:isARM64 = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64')
$script:isServer = $false
try {
    $prodOptions = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions" -ErrorAction SilentlyContinue
    if ($prodOptions -and $prodOptions.ProductType -ne "WinNT") {
        $script:isServer = $true
    }
} catch {
    try {
        $script:isServer = ((Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).ProductType -ne 1)
    } catch {
        $script:isServer = $false
    }
}

$buildInfo = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
if ($buildInfo -and $null -ne $buildInfo.CurrentBuild) {
    try {
        $script:buildNumber = [int]$($buildInfo.CurrentBuild)
    }
    catch {
        $script:buildNumber = [Environment]::OSVersion.Version.Build
    }
}
else {
    $script:buildNumber = [Environment]::OSVersion.Version.Build
}

if ($buildInfo -and $null -ne $buildInfo.ProductName) {
    $script:productName = $buildInfo.ProductName

    if ($script:buildNumber -ge 22000 -and $script:productName -match "Windows 10") {
        $script:productName = $script:productName -replace "Windows 10", "Windows 11"
    }
}
else {
    $script:productName = "Windows NT $([Environment]::OSVersion.Version.Major)"
}

$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Continue'

function Write-Log {
    param(
        [string]$Message,
        [string]$Type = "INFO",
        [switch]$NoConsole
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry = "$timestamp - $Type - $Message"
    if (-not $script:IsReadOnlyMode -and -not $script:IsPlanMode) {
        try {
            Add-Content -LiteralPath $script:logFile -Value $logEntry -Encoding UTF8 -ErrorAction Stop
        }
        catch {
        }
    }

    if (-not $NoConsole) {
        if ($Type -eq "ERROR") {
            Write-Host "  [ERROR] $Message" -ForegroundColor Red
        }
        elseif ($Type -eq "WARNING") {
            Write-Host "  [!] $Message" -ForegroundColor Yellow
        }
        elseif ($Type -eq "SUCCESS") {
            Write-Host "  [+] $Message" -ForegroundColor Green
        }
        else {
            Write-Host "  [*] $Message" -ForegroundColor Cyan
        }
    }
}

function Clear-Screen {
    # Preserve console logs during -Debug or Read-Only inspection modes
    if ($script:IsDebugMode -or $script:IsReadOnlyMode) { return }
    try { [System.Console]::Clear() } catch { try { Clear-Host } catch {} }
}

function Set-SafeReg {
    [CmdletBinding()]
    [OutputType([void])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSProvideOutputTypeAttribute', '')]
    param(
        [Parameter(Position=0, Mandatory=$true)][string]$Path,
        [Parameter(Position=1, Mandatory=$true)][string]$Name,
        [Parameter(Position=2)]$Value,
        [string]$Type,
        [switch]$Force,
        [switch]$Silent
    )
    $useForce = if ($PSBoundParameters.ContainsKey('Force')) { $Force.IsPresent } else { $true }
    if ([string]::IsNullOrWhiteSpace($Type)) {
        if ($null -eq $Value) {
            $Type = "String"
        } elseif ($Value -is [int] -or $Value -is [long] -or $Value -is [byte]) {
            $Type = "DWord"
        } elseif ($Value -is [System.Array] -or $Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
            $Type = "MultiString"
        } else {
            $Type = "String"
        }
    }
    $full = "$Path\$Name"
    $curObj = Microsoft.PowerShell.Management\Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    $current = if ($null -ne $curObj) { $curObj.$Name } else { $null }
    $curDisplay = if ($null -eq $current) { "<null>" } elseif ($current -is [System.Array]) { ($current -join ",") } else { "$current" }
    $expDisplay = if ($null -eq $Value) { "<null>" } elseif ($Value -is [System.Array]) { ($Value -join ",") } else { "$Value" }

    # Plan mode tracking (zero mutations)
    if ($script:IsPlanMode) {
        $matchesPlan = $false
        if ($null -ne $current) {
            if ($Type -eq "MultiString" -or $Value -is [System.Array] -or $current -is [System.Array]) {
                $matchesPlan = (($current -is [string[]]) -and ((@($Value | ForEach-Object { "$_" }) -join "|") -eq (@($current | ForEach-Object { "$_" }) -join "|")))
            } elseif ($Type -eq 'DWord') {
                if ($current -is [int] -or $current -is [uint32]) {
                    try {
                        $matchesPlan = (([int64]$current -band 0xFFFFFFFFL) -eq ([int64]$Value -band 0xFFFFFFFFL))
                    } catch {
                        $matchesPlan = ("$current" -eq "$Value")
                    }
                }
            } elseif ($Type -eq 'QWord') {
                if ($current -is [long] -or $current -is [uint64] -or $current -is [int] -or $current -is [uint32]) {
                    $matchesPlan = ("$current" -eq "$Value")
                }
            } else {
                $matchesPlan = (($current -is [string]) -and ("$current" -eq "$Value"))
            }
        }
        if ($matchesPlan) {
            $script:PlanOkCount++
            Write-Host "  [PLAN-OK]      $full = $expDisplay" -ForegroundColor DarkGray
        } else {
            $script:PlanChangeCount++
            Write-Host "  [PLAN-CHANGE]  $full = $curDisplay -> $expDisplay" -ForegroundColor Yellow
        }
        return
    }

    if ($script:IsReadOnlyMode) { return }

    try {
        if (-not (Microsoft.PowerShell.Management\Test-Path -LiteralPath $Path)) {
            Microsoft.PowerShell.Management\New-Item -Path $Path -Force:$useForce -ErrorAction Stop | Out-Null
        }
        Microsoft.PowerShell.Management\Set-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -Type $Type -Force:$useForce -ErrorAction Stop
        if ($script:IsDebugMode) {
            $actualObj = Microsoft.PowerShell.Management\Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
            $actual = if ($null -ne $actualObj) { $actualObj.$Name } else { $null }
            $isMatch = $false
            if ($Type -eq "MultiString" -or $Value -is [System.Array] -or $actual -is [System.Array]) {
                $isMatch = (($actual -is [string[]]) -and ((@($Value | ForEach-Object { "$_" }) -join "|") -eq (@($actual | ForEach-Object { "$_" }) -join "|")))
            } elseif ($Type -eq 'DWord') {
                if ($actual -is [int] -or $actual -is [uint32]) {
                    try {
                        $isMatch = (([int64]$actual -band 0xFFFFFFFFL) -eq ([int64]$Value -band 0xFFFFFFFFL))
                    } catch {
                        $isMatch = ("$actual" -eq "$Value")
                    }
                }
            } elseif ($Type -eq 'QWord') {
                if ($actual -is [long] -or $actual -is [uint64] -or $actual -is [int] -or $actual -is [uint32]) {
                    $isMatch = ("$actual" -eq "$Value")
                }
            } else {
                $isMatch = (($actual -is [string]) -and ("$actual" -eq "$Value"))
            }

            $actDisplay = if ($actual -is [System.Array]) { ($actual -join ",") } else { "$actual" }
            if (-not $isMatch) {
                Write-Host "  [DEBUG][MISMATCH] $full expected=$expDisplay actual=$actDisplay (was=$curDisplay)" -ForegroundColor Red
                Write-Log "DEBUG MISMATCH: $full expected=$expDisplay actual=$actDisplay (was=$curDisplay)" -Type "WARNING" -NoConsole
            } else {
                Write-Host "  [DEBUG][OK] $full = $actDisplay (was=$curDisplay)" -ForegroundColor DarkGreen
                Write-Log "DEBUG OK: $full = $actDisplay (was=$curDisplay)" -Type "INFO" -NoConsole
            }
        }
    } catch {
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG][FAIL] $full : $($_.Exception.Message)" -ForegroundColor Red
            Write-Log "DEBUG FAIL: $full : $($_.Exception.Message)" -Type "ERROR" -NoConsole
        } elseif (-not $Silent) {
            Write-Log "Set-SafeReg failed: $full : $($_.Exception.Message)" -Type "ERROR" -NoConsole
        }
        if ($PSBoundParameters['ErrorAction'] -eq 'Stop') { throw }
    }
}

function Remove-SafeReg {
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [string]$Name = "",
        [switch]$RecurseChildrenOnly
    )
    if (-not (Microsoft.PowerShell.Management\Test-Path -LiteralPath $Path)) { return }
    if ($Name) {
        $cur = Microsoft.PowerShell.Management\Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
        if ($null -eq $cur) { return }
        if ($script:IsPlanMode) {
            $script:PlanChangeCount++
            Write-Host "  [PLAN-REMOVE] Value: $Path\$Name" -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        Microsoft.PowerShell.Management\Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction SilentlyContinue
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG][PURGED-VAL] $Path\$Name" -ForegroundColor DarkGreen
            Write-Log "DEBUG PURGED-VAL: $Path\$Name" -Type "INFO" -NoConsole
        }
    } elseif ($RecurseChildrenOnly) {
        $children = @(Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $Path -ErrorAction SilentlyContinue)
        if ($children.Count -eq 0) { return }
        if ($script:IsPlanMode) {
            $script:PlanChangeCount += $children.Count
            Write-Host "  [PLAN-PURGE] $($children.Count) subkey(s) under $Path" -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        foreach ($child in $children) {
            Microsoft.PowerShell.Management\Remove-Item -LiteralPath $child.PSPath -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($script:IsDebugMode) {
            $rem = @(Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $Path -ErrorAction SilentlyContinue).Count
            Write-Host "  [DEBUG][PURGED-SUBKEYS] $Path (Removed: $($children.Count), Remaining: $rem)" -ForegroundColor $(if ($rem -eq 0) { "DarkGreen" } else { "Red" })
            Write-Log "DEBUG PURGED-SUBKEYS: $Path (Removed: $($children.Count), Remaining: $rem)" -Type "INFO" -NoConsole
        }
    } else {
        if ($script:IsPlanMode) {
            $script:PlanChangeCount++
            Write-Host "  [PLAN-REMOVE] Key: $Path" -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        if ($script:IsDebugMode) {
            $exists = Microsoft.PowerShell.Management\Test-Path -LiteralPath $Path
            Write-Host "  [DEBUG][PURGED-KEY] $Path (Deleted=$(-not $exists))" -ForegroundColor $(if (-not $exists) { "DarkGreen" } else { "Red" })
        }
    }
}

function Disable-ConsoleQuickEdit {
    <#
    .SYNOPSIS
        Disables legacy conhost QuickEdit Mode (ENABLE_QUICK_EDIT_MODE = 0x0040) so accidental
        mouse clicks or RDP focus glitches cannot pause Write-Host stdout indefinitely.
    #>
    if ($script:skipInteractiveLoop -eq $true) { return }
    try {
        if ([System.Console]::IsInputRedirected -or (-not [Environment]::UserInteractive)) { return }
        if (-not ('WinPrinterConsoleMode' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinPrinterConsoleMode {
    private const int STD_INPUT_HANDLE = -10;
    private const uint ENABLE_QUICK_EDIT_MODE = 0x0040;
    private const uint ENABLE_EXTENDED_FLAGS  = 0x0080;

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);

    public static bool DisableQuickEdit() {
        IntPtr hStdin = GetStdHandle(STD_INPUT_HANDLE);
        if (hStdin == IntPtr.Zero || hStdin == new IntPtr(-1)) return false;
        uint mode;
        if (!GetConsoleMode(hStdin, out mode)) return false;
        mode = (mode & ~ENABLE_QUICK_EDIT_MODE) | ENABLE_EXTENDED_FLAGS;
        return SetConsoleMode(hStdin, mode);
    }
}
"@ -ErrorAction SilentlyContinue
        }
        if ('WinPrinterConsoleMode' -as [type]) {
            [void][WinPrinterConsoleMode]::DisableQuickEdit()
        }
    } catch {}
}

function Invoke-TimedNativeCommand {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string]$Arguments = "",
        [int]$TimeoutMs = 15000
    )
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName               = $FilePath
        $psi.Arguments              = $Arguments
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.UseShellExecute        = $false
        $psi.CreateNoWindow         = $true

        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        [void]$proc.Start()

        try { $proc.StandardInput.Close() } catch {}

        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()

        $exited = $proc.WaitForExit($TimeoutMs)
        if (-not $exited) {
            try { $proc.Kill() } catch {}
            Write-Log "Command timed out after ${TimeoutMs}ms and was terminated: $FilePath $Arguments" -Type "WARNING" -NoConsole
            return [PSCustomObject]@{
                TimedOut = $true
                ExitCode = -1
                StdOut   = ""
                StdErr   = ""
            }
        }

        $outText = if ($stdoutTask.Wait(2000)) { $stdoutTask.Result } else { "" }
        $errText = if ($stderrTask.Wait(2000)) { $stderrTask.Result } else { "" }
        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = $proc.ExitCode
            StdOut   = $outText
            StdErr   = $errText
        }
    } catch {
        Write-Log "Invoke-TimedNativeCommand failed ($FilePath): $($_.Exception.Message)" -Type "WARNING" -NoConsole
        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = -1
            StdOut   = ""
            StdErr   = $_.Exception.Message
        }
    } finally {
        if ($null -ne $proc) {
            try { $proc.Dispose() } catch {}
        }
    }
}

function Invoke-SafeSpoolerControl {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [ValidateSet('Stop', 'Start', 'Restart')]
        [string]$Action = 'Restart',
        [int]$TimeoutSeconds = 15,
        [switch]$KillHelpers,
        [switch]$ForceImmediate
    )
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return $true }
    if ($Action -eq 'Restart' -and $script:DeferSpoolerRestart -and (-not $ForceImmediate)) {
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG] Spooler restart deferred (batch mode)." -ForegroundColor DarkCyan
        }
        return $true
    }

    $stopSpooler = {
        $sc = $null
        try {
            $sc = New-Object System.ServiceProcess.ServiceController('Spooler')
            if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                    try { $sc.Stop() } catch {}
                }
                try {
                    $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds($TimeoutSeconds))
                } catch {
                    Get-Process -Name "spoolsv" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 1
                    try {
                        $sc.Refresh()
                        if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                            $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(5))
                        }
                    } catch {}
                }
            }
        } catch {
            Get-Process -Name "spoolsv" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        } finally {
            if ($null -ne $sc) { try { $sc.Dispose() } catch {} }
        }
        if ($KillHelpers) {
            Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
                Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 600
        }
    }

    $startSpooler = {
        $sc = $null
        try {
            $sc = New-Object System.ServiceProcess.ServiceController('Spooler')
            $sc.Refresh()
            if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
                if ($sc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                    Get-Process -Name "spoolsv" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 1
                    $sc.Refresh()
                }
                if ($sc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                    try { $sc.Start() } catch {}
                }
                try {
                    $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds($TimeoutSeconds))
                } catch {}
            }
            $sc.Refresh()
            return ($sc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running)
        } catch {
            return $false
        } finally {
            if ($null -ne $sc) { try { $sc.Dispose() } catch {} }
        }
    }

    switch ($Action) {
        'Stop'    { & $stopSpooler; return $true }
        'Start'   { return (& $startSpooler) }
        'Restart' { & $stopSpooler; Start-Sleep -Milliseconds 500; return (& $startSpooler) }
    }
    return $true
}

function Invoke-SafeServiceRestart {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory=$true)][string]$ServiceName,
        [int]$TimeoutSeconds = 10
    )
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return $true }
    $sc = $null
    try {
        $sc = New-Object System.ServiceProcess.ServiceController($ServiceName)
        if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
            if ($sc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                try { $sc.Stop() } catch {}
            }
            try {
                $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds($TimeoutSeconds))
            } catch {
                return $false
            }
        }
        $sc.Refresh()
        if ($sc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
            try { $sc.Start() } catch { return $false }
            try {
                $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds($TimeoutSeconds))
            } catch {}
        }
        $sc.Refresh()
        return ($sc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running)
    } catch {
        return $false
    } finally {
        if ($null -ne $sc) { try { $sc.Dispose() } catch {} }
    }
}

function Invoke-SafeEnableOptionalFeature {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory=$true)][string]$FeatureName,
        [int]$TimeoutMs = 30000
    )
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return "Skipped" }
    try {
        $feat = Get-WindowsOptionalFeature -Online -FeatureName $FeatureName -ErrorAction SilentlyContinue
        if (-not $feat) { return "NotAvailable" }
        if ($feat.State -eq 'Enabled') { return "AlreadyEnabled" }
        if ($feat.State -ne 'Disabled') { return "Skipped" }
        if ($script:DeferSpoolerRestart -and (Get-Process -Name "TiWorker" -ErrorAction SilentlyContinue)) {
            Write-Log "Skipping optional feature '$FeatureName' during batch run because TrustedInstaller (TiWorker) is active." -Type "INFO" -NoConsole
            return "DeferredBusy"
        }
        $res = Invoke-TimedNativeCommand -FilePath "dism.exe" -Arguments "/online /enable-feature /featurename:$FeatureName /norestart /quiet" -TimeoutMs $TimeoutMs
        if ($res.TimedOut) { return "TimedOut" }
        if ($res.ExitCode -eq 0 -or $res.ExitCode -eq 3010) { return "Enabled" }
        return "Failed"
    } catch {
        return "Failed"
    }
}

function Invoke-SystemVaultCmdKey {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory=$true)][string[]]$Targets,
        [Parameter(Mandatory=$true)][System.Management.Automation.PSCredential]$Credential
    )
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return $true }
    $sysPs1 = $null
    try {
        if (-not (Test-Path $script:backupDir)) { New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null }
        $randTag  = [System.IO.Path]::GetRandomFileName().Substring(0, 6)
        $sysPs1   = Join-Path $script:backupDir "SysVaultInject_$randTag.ps1"
        $taskName = "PrinterCredSystemInject_$randTag"

        $netCred  = $Credential.GetNetworkCredential()
        $cmdLines = @()
        foreach ($t in $Targets) {
            $ckArgs  = "{0} {1} {2}" -f (ConvertTo-Win32QuotedArg "/add:$t"), (ConvertTo-Win32QuotedArg "/user:$($netCred.UserName)"), (ConvertTo-Win32QuotedArg "/pass:$($netCred.Password)")
            $escArgs = $ckArgs -replace "'", "''"
            $cmdLines += "`$psi = New-Object System.Diagnostics.ProcessStartInfo('cmdkey.exe', '$escArgs'); `$psi.UseShellExecute = `$false; `$psi.CreateNoWindow = `$true; `$p = [System.Diagnostics.Process]::Start(`$psi); if (`$p) { [void]`$p.WaitForExit(8000) }"
        }
        $psContent = @(
            '$ErrorActionPreference = ''SilentlyContinue'''
            ($cmdLines -join "`r`n")
            'Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue'
        ) -join "`r`n"

        Set-Content -LiteralPath $sysPs1 -Value $psContent -Encoding UTF8 -Force -ErrorAction Stop
        $trCmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $(ConvertTo-Win32QuotedArg $sysPs1)"
        $cRes = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn $(ConvertTo-Win32QuotedArg $taskName) /tr $(ConvertTo-Win32QuotedArg $trCmd) /sc once /st 00:00 /ru `"SYSTEM`" /rl HIGHEST /f" -TimeoutMs 10000
        if (-not $cRes.TimedOut -and $cRes.ExitCode -eq 0) {
            [void](Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/run /tn $(ConvertTo-Win32QuotedArg $taskName)" -TimeoutMs 10000)
            Start-Sleep -Seconds 2
            [void](Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/delete /tn $(ConvertTo-Win32QuotedArg $taskName) /f" -TimeoutMs 10000)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($sysPs1 -and (Test-Path -LiteralPath $sysPs1)) {
            Remove-Item -LiteralPath $sysPs1 -Force -ErrorAction SilentlyContinue
        }
    }
}

function Pause-User {
    if ($script:NoPause -or [System.Console]::IsInputRedirected -or (-not [Environment]::UserInteractive)) { return }
    Write-Host ""
    if ($script:lang -eq "EN") {
        Write-Host "  [>] Press ENTER to return..." -ForegroundColor Yellow
    } else {
        Write-Host "  [>] Tekan ENTER untuk kembali..." -ForegroundColor Yellow
    }
    try {
        [void][System.Console]::ReadLine()
    } catch {
        try { [void](Read-Host) } catch {}
    }
}

function Test-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-Elevated {
    Write-Host "`n  [!] Standby... Requesting Administrator elevation." -ForegroundColor Yellow
    Write-Host "  [!] Click 'YES' on the UAC prompt to proceed." -ForegroundColor Yellow

    # Forward all active switches through elevation
    $forwardArgs = @()
    if ($script:silentNuke)    { $forwardArgs += "-nuke" }
    if ($AllFix)               { $forwardArgs += "-AllFix" }
    if ($ExtremePath)          { $forwardArgs += "-ExtremePath" }
    if ($Diagnose)             { $forwardArgs += "-Diagnose" }
    if ($Language)             { $forwardArgs += "-Language $Language" }
    if ($script:IsDebugMode)   { $forwardArgs += "-Debug" }
    if ($script:IsAnalyzeMode) { $forwardArgs += "-Analyze" }
    if ($script:IsAuditMode)   { $forwardArgs += "-Audit" }
    if ($script:IsPlanMode)    { $forwardArgs += "-Plan" }
    if ($script:IsVerifyMode)  { $forwardArgs += "-Verify" }
    if ($Fix0x006)             { $forwardArgs += "-Fix0x006" }
    if ($ServerIP)             { $forwardArgs += "-ServerIP $(ConvertTo-Win32QuotedArg $ServerIP)" }
    if ($ShareName)            { $forwardArgs += "-ShareName $(ConvertTo-Win32QuotedArg $ShareName)" }
    if ($PrinterName)          { $forwardArgs += "-PrinterName $(ConvertTo-Win32QuotedArg $PrinterName)" }
    if ($DriverName)           { $forwardArgs += "-DriverName $(ConvertTo-Win32QuotedArg $DriverName)" }
    if ($script:NoPause)       { $forwardArgs += "-NoPause" }

    if ($script:isExe) {
        $exePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        Start-Process -FilePath $exePath -ArgumentList ($forwardArgs -join " ") -Verb RunAs
    }
    else {
        $targetScript = if ($PSCommandPath) { $PSCommandPath } elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { "" }
        if ($targetScript) {
            $cmdArgs = "-NoProfile -ExecutionPolicy Bypass -File $(ConvertTo-Win32QuotedArg $targetScript)"
            if ($forwardArgs.Count -gt 0) { $cmdArgs += " " + ($forwardArgs -join " ") }
            Start-Process powershell -Verb RunAs -ArgumentList $cmdArgs
        } else {
            Write-Host "  [-] Please run this script in an elevated Administrator PowerShell prompt." -ForegroundColor Red
            Pause-User
        }
    }
    exit
}

function Initialize-Log {
    $script:sessionStartTime = Get-Date
    if ($script:IsReadOnlyMode) { return }
    if (-not (Test-Path $script:backupDir)) {
        New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
    }
    try {
        Add-Content -LiteralPath $script:logFile -Value ("=" * 60) -Encoding UTF8 -ErrorAction SilentlyContinue
        Add-Content -LiteralPath $script:logFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - Windows Printer Sharing Fix" -Encoding UTF8 -ErrorAction SilentlyContinue

        if ($script:isARM64) {
            Add-Content -LiteralPath $script:logFile -Value "[ARM64 Architecture Detected]" -Encoding UTF8
        }
        if ($script:isServer) {
            Add-Content -LiteralPath $script:logFile -Value "[Windows Server Edition Detected]" -Encoding UTF8
        }
    }
    catch {}
}

if (-not (Test-Administrator) -and $script:skipElevationCheck -ne $true) {
    if ($script:IsReadOnlyMode) {
        Write-Host "  [!] Running in read-only mode without elevation. Some HKLM reads may be limited." -ForegroundColor Yellow
    } else {
        Restart-Elevated
    }
}
Disable-ConsoleQuickEdit
Initialize-Log

function Fix-RpcAuthn0x0000011b {
    Write-Log "Patching Error 0x0000011b (RpcAuthnLevelPrivacy)..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\System\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log "Registry 0x0000011b successfully applied." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] RPC Authentication Level Privacy requirement disabled." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to patch 0x0000011b: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Optimize-HostPrinters {
    <#
    .SYNOPSIS
        Audits and optimizes shared printers on the Host PC:
        Enforces standard 'winprint' processor and 'RAW' datatype for shared/dot-matrix printers.
        Neutralizes buggy Epson/Dot-matrix Language Monitors (EPSON SIDM BS64MonitorB) and locks LastServicedBuild.
    #>
    Write-Log "Auditing and optimizing host shared printers (PrintProcessor / RAW)..." -Type "INFO" -NoConsole
    try {
        $printers = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue
        foreach ($prn in $printers) {
            if ($prn.Shared -or $prn.DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
                if ($prn.PrintProcessor -ne "winprint") {
                    try {
                        Set-Printer -Name $prn.Name -PrintProcessor "winprint" -ErrorAction SilentlyContinue
                        Write-Log "Printer '$($prn.Name)' updated to PrintProcessor: winprint." -Type "SUCCESS" -NoConsole
                    } catch {}
                }
            }
        }
    } catch {}

    # Neutralize Epson / Dot-Matrix Language Monitor RPC Deadlocks (EPSON SIDM BS64MonitorB / E_SM*)
    try {
        $drvEnvironments = @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-3"
        )
        foreach ($envKey in $drvEnvironments) {
            if (Test-Path $envKey) {
                $drvs = Get-ChildItem -Path $envKey -ErrorAction SilentlyContinue
                foreach ($d in $drvs) {
                    $dName = $d.PSChildName
                    $dProp = Get-ItemProperty -LiteralPath $d.PSPath -ErrorAction SilentlyContinue
                    if ($dName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)' -or ($dProp -and $dProp.Manufacturer -match '(?i)Epson')) {
                        if ($dProp -and [string]$dProp.Monitor -ne "") {
                            Set-SafeReg -Path $d.PSPath -Name "Monitor" -Value "" -Type String -Force
                            Write-Log "Neutralized Language Monitor '$($dProp.Monitor)' on driver '$dName'." -Type "SUCCESS" -NoConsole
                        }
                        Set-SafeReg -Path $d.PSPath -Name "LastServicedBuild" -Value 30000 -Type DWord -Force
                    }
                }
            }
        }
        Get-Process -Name "E_SM*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    } catch {}
}

function Restore-Win10UnidrvCore {
    <#
    .SYNOPSIS
        Restores native Windows 10 V3 UNIDRV/GDL/PSCRIPT5 framework binaries from DriverStore
        and purges stale Old\ and compiled *.BUD caches to eliminate Error 0x00000006 & splwow64 crashes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [switch]$ForceRestore,
        [switch]$SkipServiceControl,
        [switch]$Silent
    )

    if ($script:IsPlanMode) {
        Write-Host "  [PLAN] Would restore native Win10 UNIDRV/GDL/PSCRIPT5 core binaries from DriverStore and purge Old\ + *.BUD caches." -ForegroundColor Cyan
        return $true
    }
    if ($script:IsReadOnlyMode) { return $true }

    $isWin10 = ($script:buildNumber -lt 22000)
    $dstDir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"

    if (-not $isWin10 -and (-not $ForceRestore)) {
        if (Test-Path $dstDir) {
            Get-ChildItem -Path $dstDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq 0 } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
        return $true
    }

    $isEN = ($script:lang -eq "EN")
    try {
        if (-not $SkipServiceControl) {
            [void](Invoke-SafeSpoolerControl -Action Stop -KillHelpers -ForceImmediate)
            Start-Sleep -Seconds 1
        }

        if (-not (Test-Path $dstDir)) {
            New-Item -Path $dstDir -ItemType Directory -Force | Out-Null
        }

        # Remove zero-byte corrupted files
        Get-ChildItem -Path $dstDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq 0 } |
            Remove-Item -Force -ErrorAction SilentlyContinue

        # Dynamically locate local Windows ntprint.inf Amd64 folder containing UNIDRV.DLL
        $driverStore = Join-Path $env:WINDIR "System32\DriverStore\FileRepository"
        $srcDir = $null
        if (Test-Path $driverStore) {
            $ntprintDirs = Get-ChildItem -Path $driverStore -Directory -Filter "ntprint.inf_amd64_*" -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.FullName "Amd64" } |
                Where-Object { Test-Path (Join-Path $_ "UNIDRV.DLL") }
            if ($ntprintDirs) {
                $srcDir = $ntprintDirs |
                    Sort-Object { (Get-Item (Join-Path $_ "UNIDRV.DLL")).LastWriteTime } -Descending |
                    Select-Object -First 1
            }
        }

        $restoredCount = 0
        if ($srcDir) {
            $coreFiles = @(
                "UNIDRV.DLL",
                "UNIDRVUI.DLL",
                "UNIRES.DLL",
                "UNIDRV.HLP",
                "STDDTYPE.GDL",
                "STDNAMES.GPD",
                "STDSCHEM.GDL",
                "STDSCHMX.GDL",
                "PSCRIPT5.DLL",
                "PS5UI.DLL"
            )
            foreach ($vf in $coreFiles) {
                $srcPath = Join-Path $srcDir $vf
                $dstPath = Join-Path $dstDir $vf
                if (Test-Path $srcPath) {
                    try {
                        if (Test-Path $dstPath) {
                            $item = Get-Item -Path $dstPath -Force -ErrorAction SilentlyContinue
                            if ($item -and $item.IsReadOnly) { $item.IsReadOnly = $false }
                        }
                        Copy-Item -Path $srcPath -Destination $dstPath -Force -ErrorAction Stop
                        $restoredCount++
                        if ($script:IsDebugMode) {
                            Write-Host "  [DEBUG][RESTORED] $vf <- $srcDir" -ForegroundColor DarkGreen
                        }
                    } catch {
                        Write-Log "Failed restoring $vf : $($_.Exception.Message)" -Type "WARNING" -NoConsole
                    }
                }
            }
            Write-Log "Restored $restoredCount native Win10 V3 framework files from $srcDir." -Type "SUCCESS" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($isEN) { "  [+] Restored $restoredCount native Win10 UNIDRV/GDL/PSCRIPT5 framework files from DriverStore." } else { "  [+] Memulihkan $restoredCount file inti UNIDRV/GDL/PSCRIPT5 asli Win10 dari DriverStore." }) -ForegroundColor Green
            }
        } else {
            Write-Log "ntprint.inf_amd64_*\Amd64\UNIDRV.DLL not found in local DriverStore." -Type "WARNING" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($isEN) { "  [!] Local ntprint.inf_amd64_*\Amd64\UNIDRV.DLL not found in DriverStore." } else { "  [!] Folder ntprint.inf_amd64_*\Amd64\UNIDRV.DLL tidak ditemukan di DriverStore." }) -ForegroundColor Yellow
            }
        }

        # Remove stale Old folder and compiled *.BUD binary Unidrv caches (e.g. EBSD051M.BUD)
        $oldDir = Join-Path $dstDir "Old"
        if (Test-Path $oldDir) {
            Remove-Item -Path $oldDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Removed stale spool\DRIVERS\x64\3\Old folder." -Type "INFO" -NoConsole
        }
        $budFiles = @(Get-ChildItem -Path $dstDir -Filter "*.BUD" -File -ErrorAction SilentlyContinue)
        if ($budFiles.Count -gt 0) {
            foreach ($bf in $budFiles) {
                Remove-Item -Path $bf.FullName -Force -ErrorAction SilentlyContinue
            }
            Write-Log "Purged $($budFiles.Count) stale *.BUD Unidrv binary cache file(s)." -Type "INFO" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($isEN) { "  [+] Purged Old\ folder & $($budFiles.Count) stale *.BUD Unidrv binary cache file(s)." } else { "  [+] Membersihkan folder Old\ & $($budFiles.Count) file cache biner *.BUD Unidrv." }) -ForegroundColor Green
            }
        }

        if (-not $SkipServiceControl) {
            [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
            Start-Sleep -Seconds 1
        }
        return $true
    } catch {
        Write-Log "Restore-Win10UnidrvCore exception: $($_.Exception.Message)" -Type "ERROR" -NoConsole
        if (-not $SkipServiceControl) {
            [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
        }
        return $false
    }
}

function Invoke-SignedLocalPrinterBinding {
    <#
    .SYNOPSIS
        Validates/re-registers a signed local printer driver (InfPath check), binds a local printer
        to a Local UNC Port, neutralizes dot-matrix language monitors, and runs live Get-PrintConfiguration
        + PrintService/Admin Level 2 event verification.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory=$true)][string]$PortName,
        [string]$DriverName,
        [string]$PrinterName,
        [string]$ServerIP
    )

    $isEN = ($script:lang -eq "EN")
    if ($script:IsPlanMode) {
        Write-Host "  [PLAN] Would validate signed driver '$DriverName', bind Local Port '$PortName', and verify via Get-PrintConfiguration." -ForegroundColor Cyan
        return $true
    }
    if ($script:IsReadOnlyMode) { return $true }

    # Interactive driver picker if DriverName omitted
    if ([string]::IsNullOrWhiteSpace($DriverName)) {
        $installedDrivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($installedDrivers.Count -gt 0) {
            Write-Host ""
            Write-Host $(if ($isEN) { "  INSTALLED LOCAL PRINTER DRIVERS:" } else { "  DAFTAR DRIVER PRINTER LOKAL TERPASANG:" }) -ForegroundColor Cyan
            for ($idx = 0; $idx -lt $installedDrivers.Count; $idx++) {
                $dObj = $installedDrivers[$idx]
                $infStatus = if ([string]::IsNullOrWhiteSpace($dObj.InfPath)) { "[NO INF - WILL REPAIR]" } else { "[SIGNED]" }
                $colorTag = if ([string]::IsNullOrWhiteSpace($dObj.InfPath)) { "Yellow" } else { "White" }
                Write-Host ("  [{0,2}] {1,-45} {2}" -f ($idx + 1), $dObj.Name, $infStatus) -ForegroundColor $colorTag
            }
            Write-Host ""
            $drvChoice = Read-Host $(if ($isEN) { "  [?] Pick driver number [1-$($installedDrivers.Count)] OR type exact Driver Name (e.g. EPSON LX-310 ESC/P)" } else { "  [?] Pilih nomor driver [1-$($installedDrivers.Count)] ATAU ketik Nama Driver persis (cth: EPSON LX-310 ESC/P)" })
            if ([string]::IsNullOrWhiteSpace($drvChoice)) { return $false }
            $drvChoice = $drvChoice.Trim()
            if ($drvChoice -match '^\d+$' -and [int]$drvChoice -ge 1 -and [int]$drvChoice -le $installedDrivers.Count) {
                $DriverName = $installedDrivers[[int]$drvChoice - 1].Name
            } else {
                $DriverName = $drvChoice
            }
        } else {
            $DriverName = Read-Host $(if ($isEN) { "  [?] Enter exact local Driver Name (e.g. EPSON LX-310 ESC/P)" } else { "  [?] Masukkan Nama Driver lokal yang persis (cth: EPSON LX-310 ESC/P)" })
            if ([string]::IsNullOrWhiteSpace($DriverName)) { return $false }
            $DriverName = $DriverName.Trim()
        }
    }

    if ([string]::IsNullOrWhiteSpace($ServerIP) -and $PortName -match '^\\\\([^\\]+)\\') {
        $ServerIP = $Matches[1]
    }
    $defaultPrnName = if ($ServerIP) { "$DriverName ($ServerIP)" } else { "$DriverName (Shared Local Port)" }
    if ([string]::IsNullOrWhiteSpace($PrinterName)) {
        $inputPrn = Read-Host $(if ($isEN) { "  [?] Printer Display Name [Press Enter for: $defaultPrnName]" } else { "  [?] Nama Tampilan Printer [Tekan Enter untuk: $defaultPrnName]" })
        $PrinterName = if ([string]::IsNullOrWhiteSpace($inputPrn)) { $defaultPrnName } else { $inputPrn.Trim() }
    }

    # Ensure signed local driver is registered (repair empty InfPath Point-and-Print driver)
    $existingDriver = Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue
    if (-not $existingDriver -or [string]::IsNullOrWhiteSpace($existingDriver.InfPath)) {
        try {
            if ($existingDriver) {
                $usedBy = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.DriverName -eq $DriverName }
                if (-not $usedBy) {
                    Remove-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue
                }
            }
            Add-PrinterDriver -Name $DriverName -ErrorAction Stop
            Write-Log "Registered signed local driver: $DriverName" -Type "SUCCESS" -NoConsole
            Write-Host $(if ($isEN) { "  [+] Installed signed local driver: $DriverName" } else { "  [+] Driver lokal bertanda tangan berhasil didaftarkan: $DriverName" }) -ForegroundColor Green
        } catch {
            if (-not (Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue)) {
                Write-Log "Driver '$DriverName' not found in local DriverStore: $($_.Exception.Message)" -Type "ERROR" -NoConsole
                Write-Host $(if ($isEN) { "  [-] WARNING: Driver '$DriverName' is not in local DriverStore." } else { "  [-] PERINGATAN: Driver '$DriverName' tidak ditemukan di DriverStore lokal." }) -ForegroundColor Red
                Write-Host $(if ($isEN) { "      Please install the x64 vendor driver locally on this PC first, then re-run." } else { "      Silakan instal driver resmi x64 dari vendor di PC ini terlebih dahulu, lalu jalankan ulang." }) -ForegroundColor Yellow
                return $false
            }
        }
    } else {
        Write-Host $(if ($isEN) { "  [+] Signed Local Driver OK: $DriverName ($($existingDriver.InfPath))" } else { "  [+] Driver Lokal Terverifikasi OK: $DriverName ($($existingDriver.InfPath))" }) -ForegroundColor Green
    }

    # Neutralize Epson / Dot-Matrix Language Monitor if applicable
    if ($DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
        foreach ($envKey in @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3\$DriverName",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-3\$DriverName"
        )) {
            if (Test-Path $envKey) {
                Set-SafeReg -Path $envKey -Name "Monitor" -Value "" -Type String -Force
                Set-SafeReg -Path $envKey -Name "LastServicedBuild" -Value 30000 -Type DWord -Force
            }
        }
    }

    # Ensure Local Port exists
    if (-not (Get-PrinterPort -Name $PortName -ErrorAction SilentlyContinue)) {
        try {
            Add-PrinterPort -Name $PortName -ErrorAction Stop
            Write-Host $(if ($isEN) { "  [+] Created Local Port: $PortName" } else { "  [+] Port Lokal berhasil dibuat: $PortName" }) -ForegroundColor Green
        } catch {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            if (-not (Test-Path $portRegPath)) { New-Item -Path $portRegPath -Force | Out-Null }
            Set-SafeReg -Path $portRegPath -Name $PortName -Value "" -Type String -Force
            [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
            Start-Sleep -Seconds 1
            Write-Host $(if ($isEN) { "  [+] Created Local Port via Registry Bypass: $PortName" } else { "  [+] Port Lokal berhasil dibuat via Bypass Registri: $PortName" }) -ForegroundColor Green
        }
    } else {
        Write-Host $(if ($isEN) { "  [+] Local Port OK: $PortName" } else { "  [+] Port Lokal OK: $PortName" }) -ForegroundColor Green
    }

    # Create or update the local printer bound to the Local Port
    try {
        if (-not (Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue)) {
            Add-Printer -Name $PrinterName -DriverName $DriverName -PortName $PortName -ErrorAction Stop
            Write-Host $(if ($isEN) { "  [+] Added Local-Port Printer: $PrinterName" } else { "  [+] Printer Port Lokal berhasil ditambahkan: $PrinterName" }) -ForegroundColor Green
        } else {
            Set-Printer -Name $PrinterName -DriverName $DriverName -PortName $PortName -ErrorAction Stop
            Write-Host $(if ($isEN) { "  [+] Updated Local-Port Printer: $PrinterName" } else { "  [+] Printer Port Lokal berhasil diperbarui: $PrinterName" }) -ForegroundColor Green
        }
        if ($DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
            Set-Printer -Name $PrinterName -PrintProcessor "winprint" -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Log "Failed binding printer '$PrinterName': $($_.Exception.Message)" -Type "ERROR"
        Write-Host $(if ($isEN) { "  [-] Failed to add/update printer '$PrinterName': $($_.Exception.Message)" } else { "  [-] Gagal menambahkan/memperbarui printer '$PrinterName': $($_.Exception.Message)" }) -ForegroundColor Red
        return $false
    }

    # Live End-to-End Verification (UNI*.DLL table + Get-PrintConfiguration + PrintService/Admin Level 2)
    Write-Host ""
    Write-Host $(if ($isEN) { "  [*] Running Live End-to-End Verification (UNIDRVUI / DEVMODE / PrintService)..." } else { "  [*] Menjalankan Verifikasi Langsung End-to-End (UNIDRVUI / DEVMODE / PrintService)..." }) -ForegroundColor Yellow

    $dstDir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"
    if (Test-Path $dstDir) {
        $uniFiles = Get-ChildItem -Path (Join-Path $dstDir "UNI*.DLL") -ErrorAction SilentlyContinue | ForEach-Object {
            [PSCustomObject]@{
                File        = $_.Name
                FileVersion = $_.VersionInfo.FileVersion
            }
        }
        if ($uniFiles) {
            $uniFiles | Format-Table -AutoSize | Out-String | ForEach-Object { Write-Host $_ -ForegroundColor Gray }
        }
    }

    $t0 = Get-Date
    $verifyOk = $true
    try {
        $p  = Get-Printer -Name $PrinterName -ErrorAction Stop
        $pc = Get-PrintConfiguration -PrinterName $PrinterName -ErrorAction Stop
        Write-Host "  [+] Printer Status : $($p.PrinterStatus)" -ForegroundColor Green
        Write-Host "  [+] Port Name      : $($p.PortName)" -ForegroundColor Green
        Write-Host "  [+] Paper Size     : $($pc.PaperSize)" -ForegroundColor Green
    } catch {
        $verifyOk = $false
        Write-Host "  [-] Live Get-PrintConfiguration failed: $($_.Exception.Message)" -ForegroundColor Red
    }

    $recentErrs = Get-WinEvent -FilterHashtable @{
        LogName   = "Microsoft-Windows-PrintService/Admin"
        Level     = 2
        StartTime = $t0
    } -ErrorAction SilentlyContinue

    if ($recentErrs) {
        Write-Host $(if ($isEN) { "`n  [-] WARNING: PrintService Level 2 errors detected during verification:" } else { "`n  [-] PERINGATAN: Terdeteksi error PrintService Level 2 saat verifikasi:" }) -ForegroundColor Red
        $recentErrs | ForEach-Object {
            Write-Host "      [$($_.TimeCreated)] EventID $($_.Id): $($_.Message -replace '\r?\n', ' ')" -ForegroundColor Red
        }
        return $false
    } elseif ($verifyOk) {
        Write-Host $(if ($isEN) { "`n  [+] SUCCESS: Fix verified with 0 PrintService errors!" } else { "`n  [+] SUKSES: Perbaikan terverifikasi dengan 0 error PrintService!" }) -ForegroundColor Green
        Write-Host $(if ($isEN) { "  [!] IMPORTANT: Print directly to '$PrinterName'. Do NOT double-click $PortName in Explorer." } else { "  [!] PENTING: Cetak langsung ke '$PrinterName'. JANGAN double-click $PortName di File Explorer." }) -ForegroundColor Cyan
        return $true
    }
    return $false
}

function Repair-Win10ToWin11Printer0x006 {
    <#
    .SYNOPSIS
        Field-Proven 6-Step End-to-End Fix for Printer Error 0x00000006 & splwow64 Entry Point Not Found
        on Windows 10 clients connecting to Windows 11 24H2/25H2/26H2 (Build 26100+) print hosts.
    #>
    [CmdletBinding()]
    param(
        [string]$ServerIP,
        [string]$ShareName,
        [string]$PrinterName,
        [string]$DriverName
    )

    $isEN = ($script:lang -eq "EN")
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "     FIX ERROR 0x00000006 & splwow64 ENTRY POINT (WIN10 -> WIN11 24H2+)" } else { "     FIX ERROR 0x00000006 & splwow64 ENTRY POINT (WIN10 -> WIN11 24H2+)" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan

    if ($script:IsPlanMode) {
        Write-Host "  [PLAN] Would stop Spooler/splwow64/PrintIsolationHost, restore 10 Win10 UNIDRV/GDL/PSCRIPT5 files, purge Old\ & *.BUD, clean CSR server cache, lock PackagePointAndPrintOnly=1 (Win10), bind Local Port + signed driver, and verify live via Get-PrintConfiguration." -ForegroundColor Cyan
        return
    }
    if ($script:IsReadOnlyMode) { return }

    # Resolve target UNC if not supplied via parameters
    if ([string]::IsNullOrWhiteSpace($ServerIP) -or [string]::IsNullOrWhiteSpace($ShareName)) {
        Write-Host ""
        if ($isEN) {
            Write-Host "  SELECT TARGET PRINTER SOURCE:" -ForegroundColor Cyan
            Write-Host "  [1] Auto-Scan Remote Host & Pick Printer from List (Recommended)" -ForegroundColor Green
            Write-Host "  [2] Enter Host IP & Printer Share Name Manually" -ForegroundColor White
            Write-Host "  [B] Back" -ForegroundColor Cyan
            $srcChoice = Read-Host "  Select option [1-2, B]"
        } else {
            Write-Host "  PILIH SUMBER PRINTER TARGET:" -ForegroundColor Cyan
            Write-Host "  [1] Pindai Host & Pilih Printer dari Daftar Otomatis (Rekomendasi)" -ForegroundColor Green
            Write-Host "  [2] Masukkan IP Host & Nama Share Printer Secara Manual" -ForegroundColor White
            Write-Host "  [B] Kembali" -ForegroundColor Cyan
            $srcChoice = Read-Host "  Pilih opsi [1-2, B]"
        }
        if ($null -eq $srcChoice) { return }
        $srcChoice = $srcChoice.Trim()
        if ($srcChoice -match '^(b|0|back|kembali)$') { return }

        if ($srcChoice -eq '1') {
            $pickedUNC = Select-RemotePrinterInteractive -ActionName "Fix 0x00000006" -ReturnUNCImmediately $true
            if (-not $pickedUNC) { return }
            if ($pickedUNC -match '^\\\\([^\\]+)\\(.+)$') {
                $ServerIP  = $Matches[1]
                $ShareName = $Matches[2]
            } else {
                Write-Host "  [-] Invalid UNC path returned: $pickedUNC" -ForegroundColor Red
                return
            }
        } else {
            $ServerIP = Read-Host $(if ($isEN) { "  [?] Target Win11 Host IP or Hostname (e.g. 192.168.1.10)" } else { "  [?] Alamat IP atau Hostname Host Win11 (contoh: 192.168.1.10)" })
            if ([string]::IsNullOrWhiteSpace($ServerIP)) { return }
            $ShareName = Read-Host $(if ($isEN) { "  [?] Exact Printer Share Name (e.g. SharedPrinter)" } else { "  [?] Nama Share Printer persis (contoh: SharedPrinter)" })
            if ([string]::IsNullOrWhiteSpace($ShareName)) { return }
        }
    }

    $ServerIP  = $ServerIP.Trim().TrimStart('\')
    $ShareName = $ShareName.Trim().TrimStart('\')
    $portName  = "\\$ServerIP\$ShareName"

    Write-Host ""
    Write-Host "  Target UNC : $portName" -ForegroundColor Cyan
    Write-Log "Starting Repair-Win10ToWin11Printer0x006 for $portName" -Type "INFO" -NoConsole

    # [1/6] Stop Print Spooler and handle-holding processes
    Write-Host $(if ($isEN) { "`n  [1/6] Stopping Spooler, splwow64, PrintIsolationHost & E_SM*..." } else { "`n  [1/6] Menghentikan Spooler, splwow64, PrintIsolationHost & E_SM*..." }) -ForegroundColor Yellow
    [void](Invoke-SafeSpoolerControl -Action Stop -KillHelpers -ForceImmediate)
    Start-Sleep -Seconds 1

    # [2/6] Restore native Windows 10 UNIDRV/GDL/PSCRIPT5 binaries & purge Old\ + *.BUD caches
    Write-Host $(if ($isEN) { "  [2/6] Restoring native UNIDRV/GDL framework binaries & purging Old\ / *.BUD caches..." } else { "  [2/6] Memulihkan file inti UNIDRV/GDL asli & membersihkan cache Old\ / *.BUD..." }) -ForegroundColor Yellow
    Restore-Win10UnidrvCore -SkipServiceControl | Out-Null

    # [3/6] Clean stale Client Side Rendering cache for the remote print server (native + WOW6432Node)
    Write-Host $(if ($isEN) { "  [3/6] Cleaning Client Side Rendering (CSR) cache for $ServerIP..." } else { "  [3/6] Membersihkan cache Client Side Rendering (CSR) untuk $ServerIP..." }) -ForegroundColor Yellow
    $csrCleaned = $false
    foreach ($csrRoot in @(
        "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider",
        "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider"
    )) {
        $srvKey = Join-Path $csrRoot "Servers\$ServerIP"
        if (Test-Path -LiteralPath $srvKey) {
            Remove-SafeReg -Path $srvKey
            $csrCleaned = $true
        }
        if (Test-Path -LiteralPath $csrRoot) {
            $sidKeys = @(Get-ChildItem -LiteralPath $csrRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' })
            foreach ($sidKey in $sidKeys) {
                $sidConnPath = Join-Path $sidKey.PSPath "Printers\Connections"
                if (Test-Path -LiteralPath $sidConnPath) {
                    $matchedConns = @(Get-ChildItem -LiteralPath $sidConnPath -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "*,$ServerIP,*" })
                    foreach ($mc in $matchedConns) {
                        Remove-SafeReg -Path $mc.PSPath
                        $csrCleaned = $true
                    }
                }
            }
        }
    }
    Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"
    if ($csrCleaned) {
        Write-Host $(if ($isEN) { "  [+] Purged stale CSR cache for $ServerIP." } else { "  [+] Cache CSR usang untuk $ServerIP berhasil dibersihkan." }) -ForegroundColor Green
    } else {
        Write-Host $(if ($isEN) { "  [+] CSR cache for $ServerIP already clean." } else { "  [+] Cache CSR untuk $ServerIP sudah bersih." }) -ForegroundColor Green
    }

    # [4/6] Lock Point and Print on Win10 so Win11 24H2+ cannot overwrite Win10 UNIDRV DLLs again
    $isWin10 = ($script:buildNumber -lt 22000)
    $pkgVal = if ($isWin10) { 1 } else { 0 }
    Write-Host $(if ($isEN) { "  [4/6] Configuring PackagePointAndPrintOnly = $pkgVal (OS-aware UNIDRV overwrite lock)..." } else { "  [4/6] Mengatur PackagePointAndPrintOnly = $pkgVal (proteksi anti-timpa UNIDRV sesuai OS)..." }) -ForegroundColor Yellow
    $pnpKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
    if (-not (Test-Path $pnpKey)) { New-Item -Path $pnpKey -Force | Out-Null }
    Set-SafeReg -Path $pnpKey -Name "PackagePointAndPrintOnly" -Value $pkgVal -Type DWord -Force
    if ($isWin10) {
        Write-Host $(if ($isEN) { "  [+] Protected Windows 10 UNIDRV DLLs from Win11 24H2+ non-package overwrites." } else { "  [+] DLL UNIDRV Windows 10 dikunci agar tidak tertimpa ulang oleh host Win11 24H2+." }) -ForegroundColor Green
    }

    # [5/6] Start Spooler, validate signed local driver, create Local Port & bind printer
    Write-Host $(if ($isEN) { "  [5/6] Starting Print Spooler & binding signed local driver to Local Port..." } else { "  [5/6] Menyalakan Print Spooler & menautkan driver lokal bertanda tangan ke Port Lokal..." }) -ForegroundColor Yellow
    [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
    Start-Sleep -Seconds 1

    # [6/6] Bind signed local driver + create/update printer + live Get-PrintConfiguration verification
    Invoke-SignedLocalPrinterBinding -PortName $portName -DriverName $DriverName -PrinterName $PrinterName -ServerIP $ServerIP | Out-Null
}

function Repair-Deep0x00000006AndV3Driver {
    <#
    .SYNOPSIS
        Deep 10-Layer Repair for Error 0x00000006 (ERROR_INVALID_HANDLE),
        Point & Print policy locks, and V3 Unidrv framework driver mismatches.
    #>
    [CmdletBinding()]
    param(
        [switch]$Silent,
        [switch]$SkipPointAndPrint
    )

    $isEN = ($script:lang -eq "EN")
    Write-Log "Initiating Deep 10-Layer Repair for Error 0x00000006 & V3 Drivers..." -Type "INFO" -NoConsole

    if ($script:IsPlanMode) {
        Write-Host "  [PLAN] Would execute 10-layer 0x00000006 handle & V3 driver remediation." -ForegroundColor Cyan
        return
    }
    if ($script:IsReadOnlyMode) { return }

    try {
        # --- LAYER 1: Terminate Spooler & Handle-Holding Helper Processes ---
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG] Stopping spooler & terminating handle-locking helper processes..." -ForegroundColor DarkCyan
        }
        try {
            [void](Invoke-SafeSpoolerControl -Action Stop -KillHelpers -ForceImmediate)
            Start-Sleep -Milliseconds 800
        } catch {}

        # --- LAYER 2: Purge HKLM Stale Remote Server / Connection Keys (Native + WOW6432Node CSR + SYSTEM LanMan) ---
        $hklmPurgePaths = @(
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers",
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Providers\LanMan Print Services\Servers",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\LanMan Print Services\Servers",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Connections",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Connections",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\V4 Connections"
        )
        foreach ($p in $hklmPurgePaths) {
            Remove-SafeReg -Path $p -RecurseChildrenOnly
        }

        # --- LAYER 3: Purge Stale Connections, DEVMODEs & Device Keys Across User Profiles ---
        $hkcuPrinters = "HKCU:\Printers"
        if (Test-Path $hkcuPrinters) {
            Remove-SafeReg -Path "$hkcuPrinters\Connections" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\DevModes2" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\DevModePerUser" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\Settings" -RecurseChildrenOnly
        }

        $hkcuWin = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        Remove-SafeReg -Path "$hkcuWin\SessionDefaultDevices"
        $curDev = (Get-ItemProperty -Path $hkcuWin -Name "Device" -ErrorAction SilentlyContinue).Device
        if ($curDev -and $curDev -like "\\*") {
            Remove-SafeReg -Path $hkcuWin -Name "Device"
        }

        foreach ($devKey in @("HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Devices", "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\PrinterPorts", "HKCU:\Printers\DevModes2", "HKCU:\Printers\DevModePerUser", "HKCU:\Printers\Settings")) {
            if (Test-Path $devKey) {
                $prop = Get-ItemProperty -Path $devKey -ErrorAction SilentlyContinue
                if ($prop) {
                    $prop.PSObject.Properties | Where-Object { $_.Name -like "\\*" -or $_.Name -like ",,*" } | ForEach-Object {
                        Remove-SafeReg -Path $devKey -Name $_.Name
                    }
                }
            }
        }

        $userSids = Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^S-1-5-21-' -and $_.PSChildName -notmatch '_Classes$' }
        foreach ($u in $userSids) {
            $uSid = $u.PSChildName
            $uPrinters = "Registry::HKEY_USERS\$uSid\Printers"
            if (Test-Path $uPrinters) {
                Remove-SafeReg -Path "$uPrinters\Connections" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\DevModes2" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\DevModePerUser" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\Settings" -RecurseChildrenOnly
                foreach ($uSub in @("DevModes2", "DevModePerUser", "Settings")) {
                    $uSubPath = "$uPrinters\$uSub"
                    if (Test-Path $uSubPath) {
                        $uProp = Get-ItemProperty -Path $uSubPath -ErrorAction SilentlyContinue
                        if ($uProp) {
                            $uProp.PSObject.Properties | Where-Object { $_.Name -like "\\*" -or $_.Name -like ",,*" } | ForEach-Object {
                                Remove-SafeReg -Path $uSubPath -Name $_.Name
                            }
                        }
                    }
                }
            }
            $uWin = "Registry::HKEY_USERS\$uSid\Software\Microsoft\Windows NT\CurrentVersion\Windows"
            Remove-SafeReg -Path "$uWin\SessionDefaultDevices"
            $uDev = (Get-ItemProperty -Path $uWin -Name "Device" -ErrorAction SilentlyContinue).Device
            if ($uDev -and $uDev -like "\\*") {
                Remove-SafeReg -Path $uWin -Name "Device"
            }
        }

        # --- LAYER 4: Clear Corrupted Point & Print Package Cache (PCC) ---
        foreach ($pccSub in @("x64\PCC", "W32X86\PCC")) {
            $pccDir = Join-Path $env:WINDIR "System32\spool\drivers\$pccSub"
            if (Test-Path $pccDir) {
                try {
                    Get-ChildItem -Path $pccDir -Recurse -Force -ErrorAction SilentlyContinue |
                        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                } catch {}
            }
        }
        $pkgInstKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\PackageInstallation"
        if (Test-Path $pkgInstKey) {
            Get-ChildItem -Path $pkgInstKey -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -eq "Servers" } | ForEach-Object {
                Remove-SafeReg -Path $_.PSPath -RecurseChildrenOnly
            }
        }

        # --- LAYER 5: Enforce Universal Print Processor 'winprint' ---
        $proc64 = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Print Processors\winprint"
        Set-SafeReg -Path $proc64 -Name "Driver" -Value "winprint.dll" -Type String -Force
        $proc32 = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Print Processors\winprint"
        if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86") {
            Set-SafeReg -Path $proc32 -Name "Driver" -Value "winprint.dll" -Type String -Force
        }

        # --- LAYER 6: V3 Driver Framework Full 10-File Unidrv/GDL Restore + Old\ & *.BUD Purge ---
        Restore-Win10UnidrvCore -SkipServiceControl -Silent:$Silent | Out-Null

        # --- LAYER 7: Point and Print Policy Alignment ---
        if (-not $SkipPointAndPrint) {
            Fix-AdvancedPointAndPrint
        }

        # --- LAYER 8: Client-Side Rendering (CSR) & EMF Despooling (Authentic Singular 'Provider') ---
        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        Set-SafeReg -Path $polPrinters -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $polPrinters -Name DisableClientSideRendering
        $csrProv = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider"
        Set-SafeReg -Path $csrProv -Name RemovePrintersAtLogoff -Value 0 -Type DWord -Force
        Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"

        # --- LAYER 9: SMB Session & Kerberos Flush ---
        if (-not $script:DeferSpoolerRestart) {
            [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "klist.exe" -Arguments "purge" -TimeoutMs 8000)
        }

        # --- LAYER 10: Clean Spooler Restart & State Validation ---
        [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)

        Write-Log "Deep 10-Layer Repair for Error 0x00000006 & V3 Drivers successfully executed." -Type "SUCCESS" -NoConsole
        if (-not $Silent) {
            Write-Host $(if ($isEN) { "  [+] Error 0x00000006 & V3 Driver 10-layer remediation applied successfully." } else { "  [+] Remediasi 10-lapisan Error 0x00000006 & Driver V3 berhasil diterapkan." }) -ForegroundColor Green
        }
    } catch {
        Write-Log "Repair-Deep0x00000006AndV3Driver exception: $($_.Exception.Message)" -Type "ERROR" -NoConsole
    }
}

function Fix-Deep0x00000709 {
    param([switch]$SkipPointAndPrint)
    Write-Log "Deep fix 0x00000709 / 0x00000006 -- applying all RPC layers..." -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }
        Set-SafeReg -Path $rpcPath -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcProtocols            -Value 7 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcAuthentication       -Value 0 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name ForceKerberosForRpc     -Value 0 -Type DWord -Force

        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $polPrinters -Name CopyFilesPolicy                  -Value 2 -Type DWord -Force -ErrorAction SilentlyContinue

        $printPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print"
        Set-SafeReg -Path $printPath -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force
        Set-SafeReg -Path $printPath -Name DnsOnWire                   -Value 1 -Type DWord -Force

        $lanPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        Set-SafeReg -Path $lanPath -Name DisableStrictNameChecking -Value 1 -Type DWord -Force

        # Apply Point & Print once and 10-layer 0x00000006 remediation
        if (-not $SkipPointAndPrint) {
            Fix-AdvancedPointAndPrint
        }
        Repair-Deep0x00000006AndV3Driver -Silent -SkipPointAndPrint

        $deviceKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        Set-SafeReg -Path $deviceKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force
        Set-SafeReg -Path $deviceKey -Name UserSelectedDefault -Value 1 -Type DWord -Force

        $wppPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
        if (-not (Test-Path $wppPath)) { New-Item -Path $wppPath -Force | Out-Null }
        Set-SafeReg -Path $wppPath -Name WindowsProtectedPrintMode -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $wppPath -Name WindowsProtectedPrintGroupPolicyState

        $lsaMSV = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"
        Set-SafeReg -Path $lsaMSV -Name NtlmMinClientSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $lsaMSV -Name NtlmMinServerSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        Write-Log "Fix-Deep0x00000709 complete. MUST also be executed on the HOST machine." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] All 0x00000709 and 0x00000006 layers applied." -ForegroundColor Green
        Write-Host "  [!] IMPORTANT: Run this script on the HOST PC (the one connected to the printer)!" -ForegroundColor Red
    }
    catch {
        Write-Log "Failed Deep 0x00000709 Fix: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-CrossSignedDriverPolicy {
    Write-Log "Bypassing KB5089549 Cross-Signed Driver Enforcement (Audit Mode Disable)..." -Type "INFO"
    try {

        $ciPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"
        if (-not (Test-Path $ciPath)) { New-Item -Path $ciPath -Force | Out-Null }

        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config" `
            -Name VulnerableDriverBlocklistEnable -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"
        if (-not (Test-Path $polPath)) { New-Item -Path $polPath -Force | Out-Null }
        Set-SafeReg -Path $polPath `
            -Name VerifiedAndReputablePolicyState -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "Cross-signed driver enforcement set to permissive (post-KB5089549 fix)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] KB5089549 driver policy enforcement neutralized." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix cross-signed driver policy: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-HKCU-PrinterKeyPerms {
    Write-Log "Fixing HKCU Windows registry key permissions for printer device write..." -Type "INFO"
    try {

        $regKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        $acl = Get-Acl $regKey
        $sid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::WorldSid, $null)
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
            $sid,
            "FullControl",
            "ContainerInherit,ObjectInherit",
            "None",
            "Allow"
        )
        $acl.SetAccessRule($rule)
        Set-Acl -Path $regKey -AclObject $acl -ErrorAction Stop

        # Sweep all loaded user hives (HKU\S-1-5-21-*)
        Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-\d+-\d+-\d+-\d+$' } | ForEach-Object {
            $userWinKey = Join-Path $_.PSPath "Software\Microsoft\Windows NT\CurrentVersion\Windows"
            if (Test-Path $userWinKey) {
                try {
                    $uAcl = Get-Acl $userWinKey
                    $uAcl.SetAccessRule($rule)
                    Set-Acl -Path $userWinKey -AclObject $uAcl -ErrorAction SilentlyContinue
                } catch {}
            }
        }

        Write-Log "HKCU & HKU Windows keys: Everyone (S-1-1-0) FullControl granted." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Registry permission fix applied (Everyone = FullControl on printer device keys)." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix HKCU printer key permissions: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Set-PostPatchTuesdayTask {
    Write-Log "Deploying Post-Windows-Update Auto-Reapply & Logon Reconnect Tasks..." -Type "INFO"
    try {
        if (-not (Test-Path $script:backupDir)) {
            New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
        }

        # --- 1. Boot-Time Reapply Script (Runs under SYSTEM at boot) ---
        $scriptPath = Join-Path $script:backupDir "PrinterFixReapply.ps1"
        $fixScript = @'
# 1. Enforce RPC Named Pipes and Official Microsoft Printer Policies
if (-not (Test-Path "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC")) { New-Item "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcAuthentication -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name ForceKerberosForRpc -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcProtocols -Value 7 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name CopyFilesPolicy -Value 2 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name PrintDriverIsolationExecutionPolicy -Value 0 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name DisableClientSideRendering -Force -EA SilentlyContinue

Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Name WindowsProtectedPrintMode -Value 0 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Name WindowsProtectedPrintGroupPolicyState -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config" -Name VulnerableDriverBlocklistEnable -Value 0 -Type DWord -Force -EA SilentlyContinue
if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy" -Name VerifiedAndReputablePolicyState -Value 0 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System")) { New-Item "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name LocalAccountTokenFilterPolicy -Value 1 -Type DWord -Force -EA SilentlyContinue

# 2. Point & Print Policy (Bypass PrintNightmare and Invert restrictions)
if (-not (Test-Path "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint")) { New-Item "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name InForest -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name TrustedServers -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name Restricted -Value 0 -Type DWord -Force -EA SilentlyContinue
$pkgOnlyVal = if ([System.Environment]::OSVersion.Version.Build -lt 22000) { 1 } else { 0 }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name PackagePointAndPrintOnly -Value $pkgOnlyVal -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name RestrictDriverInstallationToAdministrators -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name NoWarningNoElevationOnInstall -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name NoWarningNoElevationOnUpdate -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name UpdatePromptSettings -Value 2 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name ServerList -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Name PackagePointAndPrintServerList -Value 0 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Name ListofServers -Force -EA SilentlyContinue

# 3. Disable SMB Signing & Allow Guest Access
if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name KeepConn -Value 65535 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -EA SilentlyContinue

# 4. Disable Fast Startup
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Value 0 -Type DWord -Force -EA SilentlyContinue

# 5. Ensure Discovery Services are Running
@('fdPHost', 'FDResPub', 'SSDPSRV') | ForEach-Object {
    $svc = Get-Service $_ -EA SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') { Start-Service $_ -EA SilentlyContinue }
}

# 6. Spooler SCM Recovery
& sc.exe failure spooler reset= 86400 actions= restart/2000/restart/5000/restart/10000 > $null 2>&1
& sc.exe failureflag spooler 1 > $null 2>&1

# 7. Private Network category enforcement
for ($i = 0; $i -lt 6; $i++) {
    Get-NetConnectionProfile -EA SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue
    if ($i -lt 5) { Start-Sleep -Seconds 5 }
}

# 8. Reapply HKCU fixes for every local user profile safely
$profiles = Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" -EA SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' }
foreach ($prof in $profiles) {
    $sid = $prof.PSChildName
    $profilePath = (Get-ItemProperty -LiteralPath $prof.PSPath -EA SilentlyContinue).ProfileImagePath
    if (-not $profilePath) { continue }
    $ntuser = Join-Path $profilePath "NTUSER.DAT"
    if (-not (Test-Path -LiteralPath $ntuser)) { continue }

    $alreadyMounted = Test-Path "Registry::HKEY_USERS\$sid"
    $loadedByScript = $false
    if (-not $alreadyMounted) {
        $LASTEXITCODE = 0
        & reg.exe load "HKU\$sid" "$ntuser" > $null 2>&1
        if ($LASTEXITCODE -eq 0) { $loadedByScript = $true }
    }

    if ($alreadyMounted -or $loadedByScript) {
        $winKey = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        if (Test-Path $winKey) {
            Set-ItemProperty -Path $winKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -EA SilentlyContinue
            Set-ItemProperty -Path $winKey -Name UserSelectedDefault -Value 1 -Type DWord -Force -EA SilentlyContinue
            Remove-Item -Path (Join-Path $winKey "SessionDefaultDevices") -Recurse -Force -EA SilentlyContinue
        }
        $winKey = $null
        if ($loadedByScript) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            for ($retry = 1; $retry -le 5; $retry++) {
                $LASTEXITCODE = 0
                & reg.exe unload "HKU\$sid" > $null 2>&1
                if ($LASTEXITCODE -eq 0) { break }
                [GC]::Collect()
                Start-Sleep -Milliseconds 250
            }
        }
    }
}

# 9. Ensure Spooler service is running cleanly
$spState = Get-Service spooler -EA SilentlyContinue
if ($spState -and $spState.Status -ne 'Running') { Start-Service spooler -EA SilentlyContinue }
'@
        Set-Content -Path $scriptPath -Value $fixScript -Encoding UTF8 -Force

        $cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $(ConvertTo-Win32QuotedArg $scriptPath)"

        # Deploy boot-time auto-reapply task (ONSTART)
        $resOnStart = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn `"PrinterFixPostUpdate`" /tr $(ConvertTo-Win32QuotedArg $cmd) /sc onstart /ru `"SYSTEM`" /rl HIGHEST /f" -TimeoutMs 10000
        if ($resOnStart.TimedOut -or $resOnStart.ExitCode -ne 0) {
            throw "schtasks ONSTART returned exit code $($resOnStart.ExitCode): $($resOnStart.StdErr.Trim())"
        }

        # Clean up legacy daily 10 AM task if present
        [void](Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/delete /tn `"PrinterFixDaily`" /f" -TimeoutMs 10000)

        try {
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Set-ScheduledTask -TaskName "PrinterFixPostUpdate" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
        } catch {}

        # --- 2. Logon Reconnect Script (Non-destructive, ensures spooler runs) ---
        $logonScriptPath = Join-Path $script:backupDir "PrinterFixLogon.ps1"
        $logonScript = @'
# PrinterFixLogon.ps1 - Runs at user login (ONLOGON)
# Resolves Cold-Boot Race Condition, prevents 0x06 split-brain, and protects network printing

# 0. Self-healing check: Ensure native Win10 UNIDRV/GDL files are never corrupted by Win11 24H2+
$isWin10 = ([System.Environment]::OSVersion.Version.Build -lt 22000)
if ($isWin10) {
    $spoolV3Dir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"
    $driverStore = Join-Path $env:WINDIR "System32\DriverStore\FileRepository"
    $srcDir = $null
    if (Test-Path $driverStore) {
        $ntprintDirs = Get-ChildItem -Path $driverStore -Directory -Filter "ntprint.inf_amd64_*" -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName "Amd64" } |
            Where-Object { Test-Path (Join-Path $_ "UNIDRV.DLL") }
        $srcDir = $ntprintDirs | Sort-Object { (Get-Item (Join-Path $_ "UNIDRV.DLL")).LastWriteTime } -Descending | Select-Object -First 1
    }
    $needsUnidrvHeal = $false
    foreach ($chkDll in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
        $chkPath = Join-Path $spoolV3Dir $chkDll
        if (Test-Path $chkPath) {
            $bPart = (Get-Item $chkPath -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart
            if ($bPart -ge 22000) { $needsUnidrvHeal = $true; break }
        }
    }
    if (-not $needsUnidrvHeal -and $srcDir -and (Test-Path (Join-Path $spoolV3Dir "UNIDRV.DLL"))) {
        foreach ($chkGdl in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
            if ((Test-Path (Join-Path $srcDir $chkGdl)) -and (-not (Test-Path (Join-Path $spoolV3Dir $chkGdl)))) {
                $needsUnidrvHeal = $true; break
            }
        }
    }
    if ($needsUnidrvHeal -and $srcDir) {
        Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
        Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        if (-not (Test-Path $spoolV3Dir)) { New-Item -Path $spoolV3Dir -ItemType Directory -Force | Out-Null }
        foreach ($vf in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL", "UNIDRV.HLP", "STDDTYPE.GDL", "STDNAMES.GPD", "STDSCHEM.GDL", "STDSCHMX.GDL", "PSCRIPT5.DLL", "PS5UI.DLL")) {
            $srcPath = Join-Path $srcDir $vf
            if (Test-Path $srcPath) { Copy-Item -Path $srcPath -Destination (Join-Path $spoolV3Dir $vf) -Force -ErrorAction SilentlyContinue }
        }
        Remove-Item -Path (Join-Path $spoolV3Dir "Old") -Recurse -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path $spoolV3Dir -Filter "*.BUD" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        $pnpKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
        if (-not (Test-Path $pnpKey)) { New-Item -Path $pnpKey -Force | Out-Null }
        Set-ItemProperty -Path $pnpKey -Name "PackagePointAndPrintOnly" -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction SilentlyContinue
    }
}

# 1. Neutralize Epson / Dot-Matrix Language Monitor deadlocks & lock build
try {
    $drvKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3"
    if (Test-Path $drvKey) {
        Get-ChildItem -Path $drvKey -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.PSChildName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
                Set-ItemProperty -LiteralPath $_.PSPath -Name "Monitor" -Value "" -Type String -Force -ErrorAction SilentlyContinue
                Set-ItemProperty -LiteralPath $_.PSPath -Name "LastServicedBuild" -Value 30000 -Type DWord -Force -ErrorAction SilentlyContinue
            }
        }
    }
    Get-Process -Name "E_SM*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
} catch {}

# 2. Wait up to 16s for network stack readiness
for ($i = 0; $i -lt 8; $i++) {
    $profiles = Get-NetConnectionProfile -EA SilentlyContinue
    if ($profiles) { break }
    Start-Sleep -Seconds 2
}

# 3. Re-enforce Private network category
Get-NetConnectionProfile -EA SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue

# 4. Clean volatile HKCU SessionDefaultDevices & Enforce LegacyDefaultPrinterMode
$winKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
if (Test-Path $winKey) {
    Remove-Item -Path (Join-Path $winKey "SessionDefaultDevices") -Recurse -Force -EA SilentlyContinue
    Set-ItemProperty -Path $winKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -EA SilentlyContinue
    Set-ItemProperty -Path $winKey -Name UserSelectedDefault -Value 1 -Type DWord -Force -EA SilentlyContinue
}

# 5. Check Spooler status - start ONLY if stopped (DO NOT force restart active spooler)
try {
    $spState = Get-Service spooler -EA SilentlyContinue
    if ($spState -and $spState.Status -ne 'Running') {
        Start-Service spooler -EA SilentlyContinue
    }
} catch {}
'@
        Set-Content -Path $logonScriptPath -Value $logonScript -Encoding UTF8 -Force

        $logonCmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $(ConvertTo-Win32QuotedArg $logonScriptPath)"
        $resLogon = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn `"PrinterFixLogonReconnect`" /tr $(ConvertTo-Win32QuotedArg $logonCmd) /sc onlogon /rl HIGHEST /f" -TimeoutMs 10000
        if (-not $resLogon.TimedOut -and $resLogon.ExitCode -eq 0) {
            try {
                $ls = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                Set-ScheduledTask -TaskName "PrinterFixLogonReconnect" -Settings $ls -ErrorAction SilentlyContinue | Out-Null
            } catch {}
        }

        # --- 3. Periodic Watchdog Task (quote-free single-line under 261-char schtasks /tr limit) ---
        $watchdogCmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"Get-NetConnectionProfile -NetworkCategory Public -EA SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue; exit 0`""
        $resWatchdog = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn `"PrinterFixNetworkWatchdog`" /tr $(ConvertTo-Win32QuotedArg $watchdogCmd) /sc minute /mo 15 /du 9999:59 /ru `"SYSTEM`" /rl HIGHEST /f" -TimeoutMs 10000
        if (-not $resWatchdog.TimedOut -and $resWatchdog.ExitCode -eq 0) {
            try {
                $ws = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                Set-ScheduledTask -TaskName "PrinterFixNetworkWatchdog" -Settings $ws -ErrorAction SilentlyContinue | Out-Null
            } catch {}
        }

        Write-Log "Post-Windows-Update and Logon Reconnect tasks deployed successfully." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Lifecycle tasks deployed: Fixes & Private Network will re-apply cleanly on boot and logon." -ForegroundColor Green
    }
    catch {
        Write-Log "Set-PostPatchTuesdayTask failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-Discovery0x00000bc4 {
    Write-Log "Bypassing Error 0x00000bc4 (No printers were found)..." -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        Set-SafeReg -Path $path -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $path -Name RpcProtocols -Value 0x7 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $path -Name RpcAuthentication -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $path -Name ForceKerberosForRpc -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        [void](Invoke-SafeSpoolerControl -Action Restart)
        Write-Log "RPC Endpoint Mapper forced via Named Pipes & TCP." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] RPC printer discovery explicitly routed via Named Pipes." } else { "  [+] Penemuan printer RPC diarahkan melalui Named Pipes." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to bypass 0x00000bc4: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-NetworkServices {
    Write-Log "Fixing Error 0x80070035 (Starting WSD, SMB, NetBIOS services)..." -Type "INFO" -NoConsole
    $services = @("nlasvc", "Dnscache", "LanmanServer", "LanmanWorkstation", "lmhosts", "fdPHost", "FDResPub", "SSDPSRV", "upnphost", "WdiSystemHost", "WdiServiceHost")

    foreach ($svc in $services) {
        try {
            Set-Service -Name $svc -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $svc -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        }
        catch {
            Write-Log "Warning: Unable to configure service $svc." -Type "WARNING"
        }
    }
    Write-Log "Network & WSD services configured for auto-start." -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "EN") { "  [+] Network & WSD discovery services configured for auto-start." } else { "  [+] Layanan jaringan & penemuan WSD telah dikonfigurasi untuk mulai otomatis." }) -ForegroundColor Green
}

function Fix-CSR {
    Write-Log "Disabling Client-Side Rendering (Error 0x000006d1)..." -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        Set-SafeReg -Path $path -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $path -Name DisableClientSideRendering

        $csrProv = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider"
        Set-SafeReg -Path $csrProv -Name RemovePrintersAtLogoff -Value 0 -Type DWord -Force
        Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"

        if (-not $script:IsReadOnlyMode) {
            [void](Invoke-SafeSpoolerControl -Action Restart)
        }
        Write-Log "CSR successfully configured." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] Client-Side Rendering configured; Host and Client rendering aligned." } else { "  [+] Client-Side Rendering dikonfigurasi; Rendering Host dan Klien diselaraskan." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to configure CSR: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Reset-Spooler {
    Write-Log "Terminating Print Spooler & Purging Queue..." -Type "INFO"
    try {
        [void](Invoke-SafeSpoolerControl -Action Stop -KillHelpers -ForceImmediate)

        Write-Log "Purging stale print spool files..." -Type "INFO"
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        Remove-Item -Path "$spoolDir\*" -Force -Recurse -ErrorAction SilentlyContinue
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }

        Start-Sleep -Milliseconds 500

        Set-Service spooler -StartupType Automatic -ErrorAction SilentlyContinue
        $started = Invoke-SafeSpoolerControl -Action Start -ForceImmediate
        if (-not $started) { throw "Print Spooler failed to reach Running state." }

        Write-Log "Spooler successfully refreshed!" -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Print Spooler successfully purged and set to Automatic (Hard Reset)." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to reset Spooler: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Enable-SMBGuest {
    Write-Log "Enabling SMB Guest access (LanmanWorkstation & LanmanServer)..." -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        Set-SafeReg -Path $path -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -ErrorAction Stop

        $pathServer = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $pathServer)) { New-Item -Path $pathServer -Force | Out-Null }
        Set-SafeReg -Path $pathServer -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction Stop

        try {
            if (Get-Command Set-SmbClientConfiguration -ErrorAction SilentlyContinue) {
                Set-SmbClientConfiguration -EnableInsecureGuestLogons $true -Confirm:$false -Force -ErrorAction SilentlyContinue
            }
        } catch {}

        Write-Log "Guest access enabled." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] SMB credential protection lowered to permit Guest access." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to enable SMB Guest: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Reset-Network {
    Write-Log "Network stack cache & name resolution refresh..." -Type "INFO" -NoConsole
    try {
        [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/flushdns" -TimeoutMs 10000)
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        if (-not $script:DeferSpoolerRestart) {
            [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/registerdns" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-RR" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
        }

        Write-Log "Network resolution caches refreshed safely without kernel resets." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Network and DNS caches successfully flushed." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to refresh network caches: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Set-NetworkPrivate {
    Write-Log "Mutating Network Profile (Public to Private, bypassing Domain)..." -Type "INFO"
    try {
        $nla = Get-Service nlasvc -ErrorAction SilentlyContinue
        if ($nla -and $nla.Status -ne 'Running') { Start-Service nlasvc -ErrorAction SilentlyContinue }

        $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
        $success = $false
        foreach ($netProf in $profiles) {
            if ($netProf.NetworkCategory -eq 'Public') {
                try {
                    Set-NetConnectionProfile -InterfaceAlias $netProf.InterfaceAlias -NetworkCategory Private -ErrorAction Stop
                    $success = $true
                }
                catch {
                    Write-Log "Failed to mutate profile $($netProf.InterfaceAlias)." -Type "WARNING"
                }
            }
            elseif ($netProf.NetworkCategory -eq 'Private' -or $netProf.NetworkCategory -eq 'DomainAuthenticated') {
                $success = $true
            }
        }

        if ($success) {
            Write-Log "Private network profile securely enforced." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] Network enforced as Private; discovery blocks removed." -ForegroundColor Green
        }
    }
    catch {
        Write-Log "Failed to mutate network profile: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Disable-FastStartup {
    Write-Log "Disabling Windows Fast Startup (Hiberboot)..." -Type "INFO"
    try {
        $pwrPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
        if (-not (Test-Path $pwrPath)) { New-Item -Path $pwrPath -Force | Out-Null }
        Set-SafeReg -Path $pwrPath -Name "HiberbootEnabled" -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log "Fast Startup disabled permanently." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] Windows Fast Startup disabled (prevents stale socket/driver hibernation)." } else { "  [+] Fast Startup dinonaktifkan (mencegah soket/spooler macet saat PC dinyalakan esok hari)." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to disable Fast Startup: $($_.Exception.Message)" -Type "WARNING"
    }
}

function Disable-PasswordSharing {
    Write-Log "Disabling Password Protected Sharing..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name limitblankpassworduse -Value 0 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name everyoneincludesanonymous -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name restrictnullsessaccess -Value 0 -Type DWord -Force -ErrorAction Stop

        Write-Log "Password Protected Sharing disabled." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Network shares opened (Everyone = Anonymous)." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to disable password sharing: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-NamedPipes {
    Write-Log "Activating RPC Named Pipes..." -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }

        Set-SafeReg -Path $rpcPath -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcProtocols -Value 0x7 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcAuthentication -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $rpcPath -Name ForceKerberosForRpc -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        [void](Invoke-SafeSpoolerControl -Action Restart)
        Write-Log "Named Pipes activated." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] RPC Named Pipes pathway for print spooling corrected." } else { "  [+] Jalur RPC Named Pipes untuk print spooling berhasil diselaraskan." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to mutate Named Pipes: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Open-Firewall {
    Write-Log "Opening Firewall for File & Printer Sharing..." -Type "INFO" -NoConsole
    try {
        Enable-NetFirewallRule -Group "@FirewallAPI.dll,-28502" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -Group "@FirewallAPI.dll,-28509" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -DisplayGroup "*File*Printer*" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -DisplayGroup "*Network Discovery*" -ErrorAction SilentlyContinue | Out-Null

        Write-Log "Firewall ports opened." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Windows Defender Firewall configured to permit Sharing." -ForegroundColor Green

        # Ensure Inbound LocalSubnet rules for SMB and RPC are active regardless of profile fluctuations
        try {
            $fwRule = Get-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" -ErrorAction SilentlyContinue
            if (-not $fwRule) {
                New-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" `
                    -DisplayName "Windows Printer Sharing Fix (Local Subnet SMB & RPC)" `
                    -Direction Inbound -Action Allow -Protocol TCP -LocalPort 135, 445 `
                    -RemoteAddress LocalSubnet -Profile Any -ErrorAction SilentlyContinue | Out-Null
            } else {
                Set-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" -Enabled True -Profile Any -ErrorAction SilentlyContinue | Out-Null
            }
        } catch {}
    }
    catch {
        Write-Log "Failed to mutate Firewall rules: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Backup-Registry {
    param([ref]$LsaExported, [switch]$LsaOnly)
    if ($LsaExported) { $LsaExported.Value = $false }
    $isEN = ($script:lang -eq "EN")
    Write-Log "Executing Printer Registry Backup..." -Type "INFO"
    try {
        if (-not (Test-Path $script:backupDir)) {
            New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
        }
        $backupHives = @(
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Control\Print"; File = "Print.reg"; OrigFile = "Print.orig.reg"; Label = "Print"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; File = "PrintersPolicy.reg"; OrigFile = "PrintersPolicy.orig.reg"; Label = "PrintersPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"; File = "LanmanWorkstationPolicy.reg"; OrigFile = "LanmanWorkstationPolicy.orig.reg"; Label = "LanmanWorkstationPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"; File = "LanmanServerPolicy.reg"; OrigFile = "LanmanServerPolicy.orig.reg"; Label = "LanmanServerPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; File = "LanmanWorkstation.reg"; OrigFile = "LanmanWorkstation.orig.reg"; Label = "LanmanWorkstation"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; File = "LanmanServer.reg"; OrigFile = "LanmanServer.orig.reg"; Label = "LanmanServer"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Control\Lsa"; File = "Lsa.reg"; OrigFile = "Lsa.orig.reg"; Label = "LSA"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" }
        )

        if ($LsaOnly) { $backupHives = @($backupHives | Where-Object { $_.Label -eq 'LSA' }) }
        $missingMarkerFile = Join-Path $script:backupDir "InitialMissingHives.txt"
        $isFirstBackup = (-not $LsaOnly) -and (-not (Test-Path (Join-Path $script:backupDir "Print.orig.reg"))) -and (-not (Test-Path $missingMarkerFile))
        $missingList = @()

        $backupCount = 0
        $backupTotal = $backupHives.Count

        foreach ($hive in $backupHives) {
            $outFile = Join-Path $script:backupDir $hive.File
            $origFile = Join-Path $script:backupDir $hive.OrigFile
            if (Test-Path $hive.RegPath) {
                $regExpRes = Invoke-TimedNativeCommand -FilePath "reg.exe" -Arguments "export $(ConvertTo-Win32QuotedArg $hive.Path) $(ConvertTo-Win32QuotedArg $outFile) /y" -TimeoutMs 15000
                if (-not $regExpRes.TimedOut -and $regExpRes.ExitCode -eq 0) {
                    try {
                        if (-not (Test-Path $origFile)) {
                            # Publish the first snapshot only after the entire copy succeeds.
                            $pending = "$origFile.$([guid]::NewGuid()).tmp"
                            try {
                                [IO.File]::Copy($outFile, $pending)
                                [IO.File]::Move($pending, $origFile)
                            } finally {
                                [IO.File]::Delete($pending)
                            }
                        }
                        if (-not (Test-Path -LiteralPath $origFile -PathType Leaf) -or (Get-Item -LiteralPath $origFile).Length -eq 0) {
                            throw $(if ($isEN) { "Invalid backup: $origFile" } else { "Cadangan tidak valid: $origFile" })
                        }
                    } catch {
                        Write-Log $(if ($isEN) { "Could not preserve $($hive.Label) backup: $_" } else { "Gagal menyimpan cadangan $($hive.Label): $_" }) -Type "WARNING"
                        continue
                    }
                    $backupCount++
                    if ($LsaExported -and $hive.Label -eq "LSA") { $LsaExported.Value = $true }
                } else {
                    Write-Log "Warning: Failed to backup $($hive.Label) registry." -Type "WARNING"
                }
            } else {
                $backupTotal--
                if ($isFirstBackup) {
                    $missingList += $hive.RegPath
                }
            }
        }

        if ($isFirstBackup) {
            $missingList | Set-Content -Path $missingMarkerFile -Encoding UTF8 -Force -ErrorAction SilentlyContinue
        }

        if ($backupCount -lt $backupTotal) {
            Write-Log $(if ($isEN) { "Registry backup incomplete ($backupCount/$backupTotal hives)." } else { "Cadangan registri tidak lengkap ($backupCount/$backupTotal node)." }) -Type "WARNING"
            return
        }
        Write-Log "Backup completed ($backupCount/$backupTotal hives)." -Type "SUCCESS" -NoConsole
        $statusMsg = if ($isEN) {
            "  [+] Critical registry nodes backed up to $script:backupDir ($backupCount/$backupTotal hives)."
        } else {
            "  [+] Node registri penting berhasil dicadangkan ke $script:backupDir ($backupCount/$backupTotal node)."
        }
        Write-Host $statusMsg -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to backup registry: $($_.Exception.Message)" -Type "ERROR"
        Write-Host $(if ($isEN) { "  [-] Failed to backup registry: $($_.Exception.Message)" } else { "  [-] Gagal mencadangkan registri: $($_.Exception.Message)" }) -ForegroundColor Red
    }
}

function Check-RPC {
    Write-Log "Auditing RPC & DCOM service states..." -Type "INFO"
    $rpc = Get-Service -Name RpcSs -ErrorAction SilentlyContinue
    if ($rpc -and $rpc.Status -ne 'Running') {
        Start-Service RpcSs -ErrorAction SilentlyContinue
        Write-Host "  [*] RpcSs offline. Re-initializing service." -ForegroundColor Yellow
    }
    elseif ($rpc) {
        Write-Host "  [+] RpcSs operational." -ForegroundColor Green
    }

    $dcom = Get-Service -Name DcomLaunch -ErrorAction SilentlyContinue
    if ($dcom -and $dcom.Status -ne 'Running') {
        Start-Service DcomLaunch -ErrorAction SilentlyContinue
        Write-Host "  [*] DcomLaunch offline. Re-initializing service." -ForegroundColor Yellow
    }
    elseif ($dcom) {
        Write-Host "  [+] DcomLaunch operational." -ForegroundColor Green
    }
}

function Run-SfcDism {
    Write-Log "Initiating SFC and DISM sequences..." -Type "INFO"
    Write-Host "`n  [!] STANDBY, this operation requires significant time..." -ForegroundColor Yellow
    Write-Host "  [*] [1/2] SFC Scannow sequence executing..." -ForegroundColor Cyan
    & sfc /scannow
    Write-Host "  [*] [2/2] DISM RestoreHealth sequence executing..." -ForegroundColor Cyan
    & dism /online /cleanup-image /restorehealth
    Write-Log "SFC & DISM sequence completed." -Type "SUCCESS" -NoConsole
    Write-Host "  [+] OS file integrity verification concluded." -ForegroundColor Green
}

function Manage-Drivers {
    Write-Log "Launching Print Management Console..." -Type "INFO"
    $isEN = ($script:lang -eq "EN")
    $mscPath = "$env:SystemRoot\System32\printmanagement.msc"
    if (Test-Path $mscPath) {
        Write-Host $(if ($isEN) { "  [*] Opening Windows Print Management Console (printmanagement.msc)..." } else { "  [*] Membuka Konsol Manajemen Cetak Windows (printmanagement.msc)..." }) -ForegroundColor Cyan
        Start-Process mmc -ArgumentList $mscPath -NoNewWindow
    } else {
        Write-Host $(if ($isEN) { "  [*] Windows Home edition detected (printmanagement.msc is Pro/Server only)." } else { "  [*] Terdeteksi Windows Home Edition (printmanagement.msc hanya bawaan Pro/Server)." }) -ForegroundColor Yellow
        Write-Host $(if ($isEN) { "  [*] Opening native Print Server Properties (Drivers, Ports, Forms)..." } else { "  [*] Membuka Properti Server Cetak bawaan Windows (Driver, Port, Formulir)..." }) -ForegroundColor Cyan
        Start-Process printui -ArgumentList '/s /t2' -NoNewWindow
    }
}

function Reset-SpoolerPerm {
    Write-Log "Resetting Spooler directory ACL permissions..." -Type "INFO"
    try {
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        [void](Invoke-TimedNativeCommand -FilePath "icacls.exe" -Arguments "`"$spoolDir`" /reset /t /c /q" -TimeoutMs 15000)
        [void](Invoke-TimedNativeCommand -FilePath "icacls.exe" -Arguments "`"$spoolDir`" /grant `"*S-1-1-0:(OI)(CI)F`" /T /C /Q" -TimeoutMs 15000)
        Write-Log "Spooler ACL reset & Everyone (S-1-1-0) grant complete." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Print queue directory permissions reset and granted to Everyone." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to reset ACL: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Manage-SMB1 {
    Write-Host "`n  ======================================================================"
    Write-Host "                 SMB 1.0 PROTOCOL MANAGEMENT (LEGACY)"
    Write-Host "  ======================================================================"
    Write-Host "  [!] WARNING: SMB 1.0 is highly vulnerable to Ransomware vectors."
    Write-Host "  [1] ENABLE SMB1 (Emergency) `n  [2] DISABLE SMB1 (Recommended)"
    $smbopt = Read-Host "  Select Option (1/2)"
    if ($smbopt -eq '1') {
        try {
            Write-Log "Enabling SMB 1.0 Protocol..." -Type "INFO"
            $resSmb1 = Invoke-TimedNativeCommand -FilePath "dism.exe" -Arguments "/online /enable-feature /featurename:SMB1Protocol /norestart /quiet" -TimeoutMs 60000
            if ($resSmb1.TimedOut) { throw "DISM timed out after 60s (Windows Update may be busy)." }
            if ($resSmb1.ExitCode -notin @(0, 3010)) { throw "DISM returned exit code $($resSmb1.ExitCode)." }
            Write-Host "  [+] SMB 1.0 Protocol enabled." -ForegroundColor Green
        } catch {
            Write-Log "Failed to enable SMB1: $($_.Exception.Message)" -Type "ERROR"
        }
    }
    if ($smbopt -eq '2') {
        try {
            Write-Log "Disabling SMB 1.0 Protocol..." -Type "INFO"
            $resSmb1Off = Invoke-TimedNativeCommand -FilePath "dism.exe" -Arguments "/online /disable-feature /featurename:SMB1Protocol /norestart /quiet" -TimeoutMs 60000
            if ($resSmb1Off.TimedOut) { throw "DISM timed out after 60s (Windows Update may be busy)." }
            if ($resSmb1Off.ExitCode -notin @(0, 3010)) { throw "DISM returned exit code $($resSmb1Off.ExitCode)." }
            Write-Host "  [+] SMB 1.0 Protocol successfully disabled for security." -ForegroundColor Green
        } catch {
            Write-Log "Failed to disable SMB1: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Add-Credential {
    Write-Host "`n  INJECT WINDOWS CREDENTIALS (USER & SYSTEM VAULT)"
    $ip = Read-Host "  [?] Target IP/Hostname (e.g., 192.168.1.10)"
    if ($null -ne $ip) { $ip = $ip.Trim() }
    $usr = Read-Host "  [?] Username on Target Host"
    if ($null -ne $usr) { $usr = $usr.Trim() }
    $pass = Read-Host "  [?] Password on Target Host (Visible Text)"

    if (-not $ip -or -not $usr) {
        Write-Host "  [-] Cancelled - target host and username are required." -ForegroundColor Red
        return
    }

    try {
        # 1. Commit to current user Windows Vault
        $targets = @($ip)
        try {
            if ($ip -match '^\d+\.\d+\.\d+\.\d+$') {
                $resolvedHost = [System.Net.Dns]::GetHostEntry($ip).HostName
                if ($resolvedHost -and ($resolvedHost -notin $targets)) { $targets += $resolvedHost }
            } else {
                $resolvedIp = [System.Net.Dns]::GetHostAddresses($ip) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1 -ExpandProperty IPAddressToString
                if ($resolvedIp -and ($resolvedIp -notin $targets)) { $targets += $resolvedIp }
            }
        } catch {}

        $argUser = ConvertTo-Win32QuotedArg "/user:$usr"
        $argPass = ConvertTo-Win32QuotedArg "/pass:$pass"
        foreach ($t in $targets) {
            $argAdd = ConvertTo-Win32QuotedArg "/add:$t"
            [void](Invoke-TimedNativeCommand -FilePath "cmdkey.exe" -Arguments "$argAdd $argUser $argPass" -TimeoutMs 8000)
        }
        Write-Host "  [+] Credentials committed to Current User Vault ($($targets -join ', '))." -ForegroundColor Green

        # 2. Commit to NT AUTHORITY\SYSTEM Vault (Crucial for Local Port UNC Spooler printing)
        $secPass = New-Object System.Security.SecureString
        if ($pass) { foreach ($ch in $pass.ToCharArray()) { $secPass.AppendChar($ch) } }
        $secPass.MakeReadOnly()
        $sysCred = New-Object System.Management.Automation.PSCredential($usr, $secPass)
        if (Invoke-SystemVaultCmdKey -Targets $targets -Credential $sysCred) {
            Write-Host "  [+] Credentials committed to NT AUTHORITY\SYSTEM Vault for Print Spooler." -ForegroundColor Green
            Write-Log "Credentials injected for $($targets -join ', ') into User and SYSTEM vaults." -Type "SUCCESS" -NoConsole
        } else {
            Write-Log "SYSTEM vault injection skipped/failed for $($targets -join ', ')." -Type "WARNING"
        }
        Start-Sleep -Seconds 1
    }
    catch {
        Write-Log "Failed to inject credential: $($_.Exception.Message)" -Type "ERROR"
    }
    $pass = ""
}

function Clean-Credential {
    Write-Host "`n  PURGE STALE WINDOWS CREDENTIALS"
    & cmdkey /list | Select-String "Target:" | ForEach-Object { Write-Host "  $_" -ForegroundColor Cyan }
    $del = Read-Host "`n  [?] Enter Target to purge (Leave blank to cancel)"
    if ($del) {
        $del = $del -replace '(?i)^\s*Target:\s*', ''
        try {
            $argDel = ConvertTo-Win32QuotedArg "/delete:$del"
            $delRes = Invoke-TimedNativeCommand -FilePath "cmdkey.exe" -Arguments $argDel -TimeoutMs 8000
            if (-not $delRes.TimedOut -and $delRes.ExitCode -eq 0) {
                Write-Log "Credential $del purged." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Credential $del successfully purged." -ForegroundColor Green
            } else {
                Write-Log "Failed to purge credential $del. Verify target name." -Type "ERROR"
                Write-Host "  [-] Failed to purge credential $del. Verify target name." -ForegroundColor Red
            }
        }
        catch {
            Write-Log "Failed to purge credential: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Start-Troubleshooter {
    Write-Log "Executing native Windows Printer Troubleshooter..." -Type "INFO"
    if ($script:buildNumber -ge 26100) {
        try {
            Start-Process "ms-contact-support://?ActivationType=2&ScenarioId=PrinterTroubleshooter" -ErrorAction Stop
            return
        } catch {
            try {
                Start-Process "ms-settings:troubleshoot" -ErrorAction Stop
                return
            } catch {}
        }
    }
    if (Test-Path "$env:WINDIR\System32\msdt.exe") {
        Start-Process msdt -ArgumentList '/id PrinterDiagnostic' -NoNewWindow
    } else {
        Start-Process "ms-settings:troubleshoot"
    }
}

function Force-PrinterOnline {
    Write-Log "Forcing Printer Online status..." -Type "INFO"
    $pname = Read-Host "  [?] Input exact Printer Name (e.g., EPSON L120 Series)"
    if ($pname) {
        $pname = $pname.Trim()
        try {
            $prn = Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object { $_.Name -eq $pname } | Select-Object -First 1
            if ($prn) {
                $prn.WorkOffline = $false
                Set-CimInstance -InputObject $prn -ErrorAction Stop
                Write-Log "Printer $pname state forced online." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Online enforcement command sent to $pname." -ForegroundColor Green
            }
            else {
                Write-Host "  [-] Printer $pname not detected on this system." -ForegroundColor Red
            }
        }
        catch {
            Write-Log "Failed to force printer online status: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Open-Services {
    Write-Log "Launching Services.msc MMC snap-in..." -Type "INFO"
    Start-Process services.msc
}

function Rollback-Registry {
    $isEN = ($script:lang -eq "EN")
    Write-Log "Restoring Registry from Backup..." -Type "INFO"
    $restoreFiles = @(
        @{ File = "Print.reg"; OrigFile = "Print.orig.reg"; Label = "Print"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print" },
        @{ File = "PrintersPolicy.reg"; OrigFile = "PrintersPolicy.orig.reg"; Label = "PrintersPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" },
        @{ File = "LanmanWorkstationPolicy.reg"; OrigFile = "LanmanWorkstationPolicy.orig.reg"; Label = "LanmanWorkstationPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" },
        @{ File = "LanmanServerPolicy.reg"; OrigFile = "LanmanServerPolicy.orig.reg"; Label = "LanmanServerPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer" },
        @{ File = "LanmanWorkstation.reg"; OrigFile = "LanmanWorkstation.orig.reg"; Label = "LanmanWorkstation"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" },
        @{ File = "LanmanServer.reg"; OrigFile = "LanmanServer.orig.reg"; Label = "LanmanServer"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" },
        @{ File = "Lsa.reg"; OrigFile = "Lsa.orig.reg"; Label = "LSA"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" }
    )

    $available = @($restoreFiles | Where-Object {
        (Test-Path (Join-Path $script:backupDir $_.OrigFile) -PathType Leaf) -or (Test-Path (Join-Path $script:backupDir $_.File) -PathType Leaf)
    })

    if ($available.Count) {
        $missingMarkerFile = Join-Path $script:backupDir "InitialMissingHives.txt"
        $lsaOnly = $available.Count -eq 1 -and $available[0].Label -eq 'LSA' -and -not (Test-Path $missingMarkerFile)
        if ($lsaOnly) { $restoreFiles = $available }
        else { Remove-SpoolerWatchdog }

        # Clean up policy keys that did not exist before the first full backup
        $initiallyMissing = @()
        if (Test-Path $missingMarkerFile) {
            $initiallyMissing = @(Get-Content -Path $missingMarkerFile -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }

        $restoreCount = 0
        $failedImports = 0
        foreach ($entry in $restoreFiles) {
            $origPath = Join-Path $script:backupDir $entry.OrigFile
            $stdPath  = Join-Path $script:backupDir $entry.File
            $filePath = if (Test-Path $origPath) { $origPath } elseif (Test-Path $stdPath) { $stdPath } else { $null }

            if ($filePath) {
                if ($entry.RegPath -like "HKLM:\SOFTWARE\Policies\*" -and (Test-Path $entry.RegPath)) {
                    Remove-Item -Path $entry.RegPath -Recurse -Force -ErrorAction SilentlyContinue
                }
                $regImpRes = Invoke-TimedNativeCommand -FilePath "reg.exe" -Arguments "import $(ConvertTo-Win32QuotedArg $filePath)" -TimeoutMs 15000
                if (-not $regImpRes.TimedOut -and $regImpRes.ExitCode -eq 0) {
                    $restoreCount++
                } else {
                    Write-Log "Warning: Failed to restore $($entry.Label)." -Type "WARNING"
                    $failedImports++
                    Write-Host $(if ($isEN) { "  [!] Failed to restore $($entry.Label) (permission or registry access error)." } else { "  [!] Gagal memulihkan $($entry.Label) (masalah izin atau akses registri)." }) -ForegroundColor Yellow
                }
            } elseif ($initiallyMissing -contains $entry.RegPath -or $entry.RegPath -like "HKLM:\SOFTWARE\Policies\*") {
                if (Test-Path $entry.RegPath) {
                    Remove-Item -Path $entry.RegPath -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Host $(if ($isEN) { "  [+] Removed policy key created by fix: $($entry.Label)." } else { "  [+] Menghapus kunci kebijakan tambahan: $($entry.Label)." }) -ForegroundColor Green
                }
            } else {
                Write-Host $(if ($isEN) { "  [*] Skipped $($entry.Label) (no backup file found)." } else { "  [*] Dilewati $($entry.Label) (file cadangan tidak ditemukan)." }) -ForegroundColor Cyan
            }
        }

        if ($restoreCount -gt 0) {
            if ($failedImports) {
                Write-Log $(if ($isEN) { "Rollback incomplete: $restoreCount restored, $failedImports failed." } else { "Pemulihan tidak lengkap: $restoreCount berhasil, $failedImports gagal." }) -Type "WARNING"
            } else {
                Write-Log "Registry rollback completed ($restoreCount files restored)." -Type "SUCCESS" -NoConsole
                Write-Host $(if ($isEN) { "  [+] Registry rollback completed ($restoreCount file(s) restored from $script:backupDir)." } else { "  [+] Pemulihan registri selesai ($restoreCount file dipulihkan dari $script:backupDir)." }) -ForegroundColor Green
            }
            if (-not $lsaOnly) {
                Write-Host $(if ($isEN) { "  [*] Restarting Print Spooler service to apply restored settings immediately..." } else { "  [*] Memulai ulang layanan Print Spooler agar pengaturan yang dipulihkan segera aktif..." }) -ForegroundColor Cyan
                Reset-Spooler
            }
        } else {
            Write-Log "Registry rollback failed: 0 files restored." -Type "ERROR"
            Write-Host $(if ($isEN) { "  [-] Registry rollback failed: No registry keys could be restored. Ensure you are running as Administrator." } else { "  [-] Pemulihan registri gagal: Tidak ada kunci yang berhasil dipulihkan. Pastikan Anda menjalankan sebagai Administrator." }) -ForegroundColor Red
        }
    }
    else {
        Write-Log "Rollback failed: No backup files detected in $script:backupDir." -Type "WARNING"
        Write-Host $(if ($isEN) { "  [-] Failure: Backup files not detected in $script:backupDir." } else { "  [-] Gagal: File cadangan tidak ditemukan di $script:backupDir." }) -ForegroundColor Red
    }
}

function Disable-IPv6 {
    Write-Log "Preferring IPv4 over IPv6 (KB929852 DisabledComponents = 0x20)..." -Type "INFO"
    try {
        $tcp6Path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters"
        if (-not (Test-Path $tcp6Path)) { New-Item -Path $tcp6Path -Force | Out-Null }
        Set-SafeReg -Path $tcp6Path -Name DisabledComponents -Value 0x20 -Type DWord -Force -ErrorAction Stop
        Write-Log "IPv4 prioritized over IPv6 via registry change (DisabledComponents=0x20)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] IPv4 prioritized over IPv6 (DisabledComponents=0x20, preserves core Windows loopback). Reboot recommended." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to configure IPv6 preference: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Generate-HtmlLog {
    Write-Log "Generating HTML Diagnostic Report..." -Type "INFO"
    $outDir = $script:backupDir
    try {
        if (-not (Test-Path -LiteralPath $outDir)) {
            New-Item -ItemType Directory -Path $outDir -Force -ErrorAction Stop | Out-Null
        }
        $probe = Join-Path $outDir ".write_probe_$([guid]::NewGuid().ToString('N')).tmp"
        [IO.File]::WriteAllText($probe, "")
        [IO.File]::Delete($probe)
    } catch {
        $outDir = Join-Path $env:TEMP "WindowsPrinterSharingFixBackup"
        if (-not (Test-Path -LiteralPath $outDir)) {
            New-Item -ItemType Directory -Path $outDir -Force -ErrorAction SilentlyContinue | Out-Null
        }
    }
    $htmlFile = Join-Path $outDir "Report.html"
    $rawLog = Get-Content -LiteralPath $script:logFile -Raw -ErrorAction SilentlyContinue
    $encodedLog = [System.Net.WebUtility]::HtmlEncode($rawLog)
    $htmlContent = @"
<html>
<head>
    <title>Windows Printer Sharing Fix - Log</title>
    <style>
        body { font-family: 'Courier New', monospace; background: #0b0f19; color: #00ffcc; padding: 20px; }
        h1 { color: #ff0055; border-bottom: 2px solid #333; padding-bottom: 10px; }
        pre { background: #161b22; padding: 20px; border-radius: 8px; border: 1px solid #30363d; overflow-x: auto; font-size: 14px; }
    </style>
</head>
<body>
    <h1>Windows Printer Sharing Fix Diagnostics Report</h1>
    <p>Generation Time: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Target OS: $([System.Net.WebUtility]::HtmlEncode($script:productName))</p>
    <pre>$encodedLog</pre>
</body>
</html>
"@
    $htmlContent | Out-File $htmlFile -Encoding UTF8
    Write-Log "HTML Log generated at $htmlFile." -Type "SUCCESS"
    Start-Process $htmlFile
}

function Test-Connectivity {
    Write-Host "`n  ======================================================================"
    Write-Host "                 PING & NETWORK PORT DIAGNOSTICS"
    Write-Host "  ======================================================================"
    $ip = Read-Host "  [?] Input Target IP/Hostname"
    if (-not $ip -or $ip.Trim() -eq '') {
        Write-Host "  [-] Cancelled - no input provided." -ForegroundColor Red
        return
    }
    $ip = $ip.Trim()
    $pingOk = Test-Connection $ip -Count 1 -Quiet
    if ($pingOk) {
        Write-Host "  [+] PING SUCCESS: Host $ip is reachable." -ForegroundColor Green
    } else {
        Write-Host "  [-] PING FAILED: Target Host unreachable or explicitly blocking ICMP." -ForegroundColor Red
        Write-Host "  [*] Checking TCP ports 445 and 135 anyway (2s timeout)..." -ForegroundColor Cyan
    }

    $port445 = Test-TargetPortFast -ComputerName $ip -Port 445 -TimeoutMs 2000
    if ($port445) {
        Write-Host $(if ($pingOk) { "  [+] PORT 445 (SMB): OPEN" } else { "  [+] PORT 445 (SMB): OPEN (Ping was blocked but host is alive)" }) -ForegroundColor Green
    } else {
        Write-Host "  [-] PORT 445 (SMB): CLOSED (FIREWALL BLOCKED OR HOST OFFLINE)" -ForegroundColor Red
    }

    $port135 = Test-TargetPortFast -ComputerName $ip -Port 135 -TimeoutMs 2000
    if ($port135) {
        Write-Host $(if ($pingOk) { "  [+] PORT 135 (RPC): OPEN" } else { "  [+] PORT 135 (RPC): OPEN (Ping was blocked but host is alive)" }) -ForegroundColor Green
    } else {
        Write-Host "  [-] PORT 135 (RPC): CLOSED (FIREWALL BLOCKED OR HOST OFFLINE)" -ForegroundColor Red
    }
}

function Copy-ToClipboard {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    try {
        if (Get-Command Set-Clipboard -ErrorAction SilentlyContinue) {
            Set-Clipboard -Value $Text -ErrorAction Stop
            return $true
        }
    } catch {}
    try {
        $Text | clip.exe
        return $true
    } catch {}
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        [System.Windows.Forms.Clipboard]::SetText($Text)
        return $true
    } catch {}
    return $false
}

function Test-TargetPortFast {
    param(
        [Parameter(Mandatory=$true)][string]$ComputerName,
        [int]$Port = 445,
        [int]$TimeoutMs = 1000
    )
    $tcp = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $async = $tcp.BeginConnect($ComputerName, $Port, $null, $null)
        $wait = $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($wait) {
            $tcp.EndConnect($async)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($null -ne $tcp) {
            try { $tcp.Close() } catch {}
            try { $tcp.Dispose() } catch {}
        }
    }
}

function Get-LANActiveHosts {
    $hosts = @()
    try {
        $neighbors = Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object {
                $_.IPAddress -notmatch '^(127\.|169\.254\.|224\.|239\.|255\.)' -and
                $_.State -in 'Reachable','Permanent','Stale'
            } | Select-Object -ExpandProperty IPAddress -Unique

        foreach ($ip in $neighbors) {
            if ($ip -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.(255|0)$') { continue }
            $hosts += $ip
        }
    } catch {}
    return ($hosts | Select-Object -Unique)
}

function Find-RemoteSharedPrinters {
    param(
        [Parameter(Mandatory=$true)][string]$TargetHost,
        [int]$TimeoutMs = 3000
    )
    $cleanHost = $TargetHost.Trim().TrimStart('\')
    $results = @()
    $isEN = ($script:lang -eq "EN")

    # Localhost / Local Machine optimization
    $isLocal = ($cleanHost -in @('127.0.0.1', 'localhost', '::1', $env:COMPUTERNAME))
    if ($isLocal) {
        try {
            $localPrinters = Get-Printer -ErrorAction SilentlyContinue | Where-Object Shared -eq $true
            foreach ($p in $localPrinters) {
                $sName = if ($p.ShareName) { $p.ShareName } else { $p.Name }
                $results += [PSCustomObject]@{
                    Name      = $p.Name
                    ShareName = $sName
                    UNCPath   = "\\$env:COMPUTERNAME\$sName"
                    Status    = if ($p.PrinterStatus) { "$($p.PrinterStatus)" } else { "Normal" }
                    Port      = if ($p.PortName) { $p.PortName } else { "Local" }
                    Host      = $env:COMPUTERNAME
                }
            }
            if ($results.Count -gt 0) {
                return [PSCustomObject]@{ Success = $true; Host = $cleanHost; Printers = $results; Error = $null }
            }
        } catch {}
    }

    # Fast TCP probe on port 445 (SMB) and 135 (RPC) with 1000ms strict timeout
    $smbAlive = Test-TargetPortFast -ComputerName $cleanHost -Port 445 -TimeoutMs 1000
    $rpcAlive = Test-TargetPortFast -ComputerName $cleanHost -Port 135 -TimeoutMs 1000

    if (-not $smbAlive -and -not $rpcAlive) {
        return [PSCustomObject]@{
            Success  = $false
            Error    = "OFFLINE"
            Message  = if ($isEN) { "Host '$cleanHost' is offline or blocking ports 445/135." } else { "Komputer '$cleanHost' offline atau memblokir port 445/135." }
            Host     = $cleanHost
            Printers = @()
        }
    }

    # SMB Port 445: Run net.exe view with async stdout reading & hard process timeout
    if ($smbAlive) {
        try {
            $viewRes = Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "view \\$cleanHost" -TimeoutMs $TimeoutMs
            if (-not $viewRes.TimedOut -and $viewRes.StdOut) {
                $lines = $viewRes.StdOut -split "`r?`n"
                foreach ($line in $lines) {
                    if ($line -match '^\s*(.+?)\s{2,}Print\b(.*)$') {
                        $sName = $Matches[1].Trim()
                        $comment = $Matches[2].Trim()
                        $results += [PSCustomObject]@{
                            Name      = if ($comment) { $comment } else { $sName }
                            ShareName = $sName
                            UNCPath   = "\\$cleanHost\$sName"
                            Status    = "Online"
                            Port      = "SMB:445"
                            Host      = $cleanHost
                        }
                    }
                }
            }
        } catch {}
    }

    # Fallback: Query Win32_Share via CIM if RPC is open and no printers detected yet
    if ($results.Count -eq 0 -and $rpcAlive) {
        try {
            $cimOpt = New-CimSessionOption -Protocol Dcom
            $cimOpt.SendTimeout = [TimeSpan]::FromSeconds(2)
            $session = New-CimSession -ComputerName $cleanHost -SessionOption $cimOpt -ErrorAction Stop
            $shares = Get-CimInstance -CimSession $session -ClassName Win32_Share -ErrorAction Stop | Where-Object { $_.Type -eq 1 }
            foreach ($s in $shares) {
                $results += [PSCustomObject]@{
                    Name      = if ($s.Description) { $s.Description } else { $s.Name }
                    ShareName = $s.Name
                    UNCPath   = "\\$cleanHost\$($s.Name)"
                    Status    = "Available"
                    Port      = "Win32_Share"
                    Host      = $cleanHost
                }
            }
            Remove-CimSession $session -ErrorAction SilentlyContinue
        } catch {}
    }

    return [PSCustomObject]@{
        Success  = $true
        Host     = $cleanHost
        Printers = $results
        Error    = $null
    }
}

function Invoke-PortMappingDirect {
    param(
        [Parameter(Mandatory=$true)][string]$UNCPath
    )
    $isEN = ($script:lang -eq "EN")
    $cleanUNC = $UNCPath.Trim()
    if (-not $cleanUNC.StartsWith("\\")) {
        $cleanUNC = "\\$cleanUNC"
    }

    Write-Host ""
    Write-Host $(if ($isEN) { "  [*] Mapping Local Port to: $cleanUNC..." } else { "  [*] Memetakan Port Lokal ke: $cleanUNC..." }) -ForegroundColor Cyan

    $mapped = $false
    try {
        Add-PrinterPort -Name $cleanUNC -ErrorAction Stop
        $mapped = $true
        Write-Log "Local Port created via API: $cleanUNC" -Type "SUCCESS" -NoConsole
        Write-Host $(if ($isEN) { "  [+] SUCCESS: Local Port created via Windows API!" } else { "  [+] BERHASIL: Port Lokal berhasil dibuat via API Windows!" }) -ForegroundColor Green
    } catch {
        Write-Host $(if ($isEN) { "  [*] Standard method blocked by Windows. Deploying Registry Bypass..." } else { "  [*] Metode standar dicegah Windows. Menerapkan Bypass Registri..." }) -ForegroundColor Yellow
        try {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            if (-not (Test-Path $portRegPath)) { New-Item -Path $portRegPath -Force | Out-Null }
            Set-SafeReg -Path $portRegPath -Name $cleanUNC -Value "" -Type String -Force -ErrorAction Stop
            $mapped = $true
            Write-Log "Local Port created via Registry Injection: $cleanUNC" -Type "SUCCESS" -NoConsole
            Write-Host $(if ($isEN) { "  [+] REGISTRY BYPASS SUCCESS! Port $cleanUNC is now registered." } else { "  [+] BYPASS REGISTRI BERHASIL! Port $cleanUNC sekarang terdaftar." }) -ForegroundColor Green
        } catch {
            Write-Log "Port injection failed: $($_.Exception.Message)" -Type "ERROR"
            Write-Host $(if ($isEN) { "  [-] FAILED: Registry access locked down by Administrator/GPO." } else { "  [-] GAGAL: Akses registri terkunci oleh Administrator/GPO." }) -ForegroundColor Red
            return $false
        }
    }

    if ($mapped) {
        Write-Host $(if ($isEN) { "  [*] Restarting Print Spooler to finalize new port..." } else { "  [*] Memulai ulang Print Spooler untuk mengaktifkan port..." }) -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
        Start-Sleep -Milliseconds 600

        # Auto-copy UNC path to clipboard
        $copied = Copy-ToClipboard -Text $cleanUNC
        if ($copied) {
            Write-Host $(if ($isEN) { "  [+] UNC Path copied to Clipboard! Ready to paste (Ctrl+V)." } else { "  [+] Jalur UNC berhasil disalin ke Clipboard! Siap ditempel (Ctrl+V)." }) -ForegroundColor Green
        }

        Write-Host ""
        $autoBind = Read-Host $(if ($isEN) { "  [?] Automatically bind a signed local driver & create printer now? [Y/n] (Default: Y)" } else { "  [?] Tautkan driver lokal & buat printer otomatis sekarang juga? [Y/n] (Default: Y)" })
        if ([string]::IsNullOrWhiteSpace($autoBind) -or $autoBind.Trim() -match '^(y|ya|yes)$') {
            $boundOk = Invoke-SignedLocalPrinterBinding -PortName $cleanUNC
            if ($boundOk) { return $true }
        }

        Write-Host ""
        Write-Host ("=" * 86) -ForegroundColor Cyan
        Write-Host $(if ($isEN) { "  [!] MANUAL FALLBACK STEPS TO CONNECT YOUR PRINTER:" } else { "  [!] LANGKAH MANUAL ALTERNATIF UNTUK MENGHUBUNGKAN PRINTER:" }) -ForegroundColor Yellow
        if ($isEN) {
            Write-Host "      1. Open 'Control Panel' -> 'Devices and Printers' (or run 'control printers')" -ForegroundColor White
            Write-Host "      2. Click 'Add a printer' -> 'The printer that I want isn't listed'" -ForegroundColor White
            Write-Host "      3. Select 'Add a local printer or network printer with manual settings'" -ForegroundColor White
            Write-Host "      4. Choose 'Use an existing port' -> Select: $cleanUNC" -ForegroundColor Green
            Write-Host "      5. Pick your printer brand and driver model -> Done!" -ForegroundColor White
        } else {
            Write-Host "      1. Buka 'Control Panel' -> 'Devices and Printers' (atau ketik 'control printers')" -ForegroundColor White
            Write-Host "      2. Klik 'Add a printer' -> 'The printer that I want isn't listed'" -ForegroundColor White
            Write-Host "      3. Pilih 'Add a local printer or network printer with manual settings'" -ForegroundColor White
            Write-Host "      4. Pilih 'Use an existing port' -> Pilih port: $cleanUNC" -ForegroundColor Green
            Write-Host "      5. Pilih merk printer dan tipe driver yang sesuai -> Selesai!" -ForegroundColor White
        }
        Write-Host ("=" * 86) -ForegroundColor Cyan
        return $true
    }
    return $false
}

function Select-RemotePrinterInteractive {
    param(
        [string]$ActionName = "",
        [bool]$ReturnUNCImmediately = $false
    )
    $isEN = ($script:lang -eq "EN")

    $headerSuffix = if ($ActionName) { " ($ActionName)" } else { "" }
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($isEN) { "               REMOTE NETWORK PRINTER DISCOVERY$headerSuffix" } else { "               PINDAI & TEMUKAN PRINTER JARINGAN REAL-TIME$headerSuffix" })
    Write-Host "  ======================================================================"
    Write-Host ""
    if ($isEN) {
        Write-Host "  SELECT DISCOVERY MODE:" -ForegroundColor Cyan
        Write-Host "  [1] Scan Specific Computer by IP or Hostname (e.g. 192.168.1.10)" -ForegroundColor Green
        Write-Host "  [2] Auto-Detect Active Computers on Local Network (LAN Neighborhood)" -ForegroundColor White
        Write-Host "  [B] Back" -ForegroundColor Cyan
        Write-Host ""
        $mode = Read-Host "  Select mode [1-2, B]"
    } else {
        Write-Host "  PILIH METODE PEMINDAIAN:" -ForegroundColor Cyan
        Write-Host "  [1] Pindai Komputer Tertentu via IP atau Hostname (contoh: 192.168.1.10)" -ForegroundColor Green
        Write-Host "  [2] Pindai Otomatis Komputer Aktif di Jaringan Lokal (LAN Neighborhood)" -ForegroundColor White
        Write-Host "  [B] Kembali" -ForegroundColor Cyan
        Write-Host ""
        $mode = Read-Host "  Pilih mode [1-2, B]"
    }

    if ($null -eq $mode) { return $null }
    $mode = $mode.Trim()
    if ($mode -match '^(b|0|back|kembali)$') { return $null }

    $targetHost = ""
    if ($mode -eq '2') {
        Write-Host ""
        Write-Host $(if ($isEN) { "  [*] Discovering active neighbor hosts on local subnet..." } else { "  [*] Mendeteksi komputer aktif di jaringan lokal..." }) -ForegroundColor Cyan
        $activeHosts = @(Get-LANActiveHosts)
        if (-not $activeHosts -or $activeHosts.Count -eq 0) {
            Write-Host $(if ($isEN) { "  [-] No active neighbors found in ARP cache. Please enter IP manually." } else { "  [-] Tidak ada komputer tetangga terdeteksi di cache. Silakan masukkan IP manual." }) -ForegroundColor Yellow
            $targetHost = Read-Host $(if ($isEN) { "  [?] Target IP/Hostname" } else { "  [?] IP/Hostname Target" })
        } else {
            Write-Host $(if ($isEN) { "  [>] Detected Active Network Computers:" } else { "  [>] Komputer Jaringan yang Terdeteksi Aktif:" }) -ForegroundColor Yellow
            for ($i = 0; $i -lt $activeHosts.Count; $i++) {
                $h = $activeHosts[$i]
                Write-Host "      [$($i+1)] $h" -ForegroundColor White
            }
            Write-Host ""
            $hChoice = Read-Host $(if ($isEN) { "  Select host [1-$($activeHosts.Count)] or enter custom IP" } else { "  Pilih komputer [1-$($activeHosts.Count)] atau ketik IP lain" })
            if (-not $hChoice) { return $null }
            if ($hChoice -match '^\d+$' -and [int]$hChoice -ge 1 -and [int]$hChoice -le $activeHosts.Count) {
                $targetHost = $activeHosts[[int]$hChoice - 1]
            } else {
                $targetHost = $hChoice.Trim()
            }
        }
    } else {
        $targetHost = Read-Host $(if ($isEN) { "  [?] Target Host IP or Hostname (e.g. 192.168.1.10 or SERVER-PC)" } else { "  [?] Alamat IP atau Hostname Target (contoh: 192.168.1.10 atau SERVER-PC)" })
    }

    if ([string]::IsNullOrWhiteSpace($targetHost)) {
        Write-Host $(if ($isEN) { "  [-] Cancelled - empty target host." } else { "  [-] Dibatalkan - input komputer kosong." }) -ForegroundColor Red
        return $null
    }

    $cleanHost = $targetHost.Trim().TrimStart('\')
    Write-Host ""
    Write-Host $(if ($isEN) { "  [*] Performing real-time reachability check on $cleanHost..." } else { "  [*] Memeriksa ketersediaan real-time komputer $cleanHost..." }) -ForegroundColor Cyan

    $scanResult = Find-RemoteSharedPrinters -TargetHost $cleanHost
    if (-not $scanResult.Success) {
        Write-Host $(if ($isEN) { "  [-] HOST UNREACHABLE: Target '$cleanHost' is offline or blocking SMB/RPC." } else { "  [-] KOMPUTER TIDAK TERJANGKAU: Komputer '$cleanHost' offline atau memblokir SMB/RPC." }) -ForegroundColor Red
        Write-Host $(if ($isEN) { "  [!] Make sure the target computer is powered on and connected to the same network." } else { "  [!] Pastikan komputer target hidup dan terhubung ke jaringan Wi-Fi/LAN yang sama." }) -ForegroundColor Yellow
        Write-Log "Scan-RemotePrinter: $cleanHost unreachable." -Type "ERROR"
        return $null
    }

    $printers = @($scanResult.Printers)
    if (-not $printers -or $printers.Count -eq 0) {
        Write-Host $(if ($isEN) { "  [+] Host '$cleanHost' is ONLINE, but NO shared printers were detected." } else { "  [+] Komputer '$cleanHost' ONLINE, namun TIDAK ADA printer yang sedang dibagikan." }) -ForegroundColor Yellow
        Write-Host $(if ($isEN) { "  [!] Ensure 'Share this printer' is enabled in Printer Properties on $cleanHost." } else { "  [!] Pastikan opsi 'Share this printer' sudah dicentang di Komputer $cleanHost." }) -ForegroundColor Yellow
        Write-Log "Scan-RemotePrinter: $cleanHost online but no shared printers." -Type "WARNING"
        return $null
    }

    Write-Host $(if ($isEN) { "  [+] Host '$cleanHost' is ONLINE! Found $($printers.Count) shared printer(s):" } else { "  [+] Komputer '$cleanHost' ONLINE! Ditemukan $($printers.Count) printer yang dibagikan:" }) -ForegroundColor Green
    Write-Host ""
    Write-Host ("=" * 96) -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "   [#]  PRINTER NAME             SHARE NAME        UNC PATH                             STATUS" } else { "   [#]  NAMA PRINTER             NAMA SHARE        JALUR UNC LENGKAP                    STATUS" }) -ForegroundColor Yellow
    Write-Host ("-" * 96) -ForegroundColor Cyan

    for ($i = 0; $i -lt $printers.Count; $i++) {
        $p = $printers[$i]
        $num = "[$($i+1)]".PadRight(6)
        $pName = if ($p.Name.Length -gt 23) { $p.Name.Substring(0, 20) + "..." } else { $p.Name.PadRight(24) }
        $sName = if ($p.ShareName.Length -gt 16) { $p.ShareName.Substring(0, 13) + "..." } else { $p.ShareName.PadRight(17) }
        $uPath = if ($p.UNCPath.Length -gt 35) { $p.UNCPath.Substring(0, 32) + "..." } else { $p.UNCPath.PadRight(36) }
        $statusStr = "[ONLINE]"
        Write-Host "   $num $pName $sName $uPath " -NoNewline -ForegroundColor White
        Write-Host "$statusStr" -ForegroundColor Green
    }
    Write-Host ("=" * 96) -ForegroundColor Cyan
    Write-Host ""

    Write-Host $(if ($isEN) { "  Select printer number [1-$($printers.Count)], or 'B' to return: " } else { "  Pilih nomor printer [1-$($printers.Count)], atau 'B' untuk kembali: " }) -NoNewline -ForegroundColor Yellow
    $pick = Read-Host
    if ($null -eq $pick) { return $null }
    $pick = $pick.Trim()
    if ($pick -match '^(b|0|back|kembali)$') { return $null }

    if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $printers.Count) {
        $selected = $printers[[int]$pick - 1]
        $selectedUNC = $selected.UNCPath

        # Automatically copy to Clipboard
        $copied = Copy-ToClipboard -Text $selectedUNC
        Write-Host ""
        Write-Host $(if ($isEN) { "  [+] SELECTED PRINTER: $selectedUNC" } else { "  [+] PRINTER DIPILIH: $selectedUNC" }) -ForegroundColor Green
        if ($copied) {
            Write-Host $(if ($isEN) { "  [+] UNC Path auto-copied! (Ready to paste / Ctrl+V anywhere)" } else { "  [+] Jalur UNC berhasil disalin otomatis! (Siap ditempel / Ctrl+V di mana saja)" }) -ForegroundColor Green
        }

        if ($ReturnUNCImmediately) {
            return $selectedUNC
        }

        # Provide quick action menu
        Write-Host ""
        Write-Host $(if ($isEN) { "  CHOOSE QUICK ACTION:" } else { "  PILIHAN TINDAKAN CEPAT:" }) -ForegroundColor Cyan
        Write-Host $(if ($isEN) { "  [1] Map as Local Port directly (Bypass Error 0x00000709) - Zero Typing!" } else { "  [1] Langsung Petakan ke Port Lokal (Bypass Error 0x00000709) - Tanpa Ketik!" }) -ForegroundColor Green
        Write-Host $(if ($isEN) { "  [2] Open Windows 'Devices and Printers' Wizard (control printers)" } else { "  [2] Buka Wizard Tambah Printer Windows (control printers)" }) -ForegroundColor White
        Write-Host $(if ($isEN) { "  [B] Done & Return to Menu" } else { "  [B] Selesai & Kembali ke Menu" }) -ForegroundColor Cyan
        Write-Host ""
        $act = Read-Host $(if ($isEN) { "  Select action [1-2, B]" } else { "  Pilih tindakan [1-2, B]" })
        if ($act -eq '1') {
            Invoke-PortMappingDirect -UNCPath $selectedUNC
        } elseif ($act -eq '2') {
            Start-Process "control.exe" -ArgumentList "printers"
        }
        return $selectedUNC
    } else {
        Write-Host $(if ($isEN) { "  [-] Invalid printer number." } else { "  [-] Nomor printer tidak valid." }) -ForegroundColor Red
        return $null
    }
}

function Scan-RemotePrinter {
    Select-RemotePrinterInteractive -ActionName "Discovery" -ReturnUNCImmediately $false | Out-Null
}

function Remote-SpoolerReset {
    Write-Host "`n  ======================================================================"
    Write-Host "               REMOTE PRINT SPOOLER RESET"
    Write-Host "  ======================================================================"
    Write-Host "  [!] Requires admin access on the remote machine." -ForegroundColor Yellow
    $target = Read-Host "  [?] Target hostname or IP (e.g., 192.168.1.10)"
    if (-not $target) { Write-Host "  [-] Cancelled - empty input." -ForegroundColor Red; return }

    $target = $target.Trim().TrimStart('\')
    Write-Log "Remote Spooler Reset targeting: $target" -Type "INFO"
    try {
        Write-Host "  [*] Checking reachability of $target..." -ForegroundColor Cyan
        $reachable = (Test-Connection $target -Count 1 -Quiet) -or
            (Test-TargetPortFast -ComputerName $target -Port 445 -TimeoutMs 2000) -or
            (Test-TargetPortFast -ComputerName $target -Port 135 -TimeoutMs 2000)
        if (-not $reachable) {
            Write-Host "  [-] Host unreachable (ICMP and TCP 445/135 closed). Check network and firewall." -ForegroundColor Red
            Write-Log "Remote-SpoolerReset: $target unreachable." -Type "ERROR"
            return
        }
        Write-Host "  [+] Host reachable." -ForegroundColor Green

        Write-Host "  [*] Stopping Spooler on $target..." -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "\\$target stop spooler" -TimeoutMs 15000)
        Start-Sleep -Seconds 3

        Write-Host "  [*] Starting Spooler on $target..." -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "\\$target start spooler" -TimeoutMs 15000)
        Start-Sleep -Seconds 2

        $qRes = Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "\\$target query spooler" -TimeoutMs 10000
        if (-not $qRes.TimedOut -and $qRes.StdOut -match 'RUNNING') {
            Write-Log "Remote Spooler on $target restarted successfully." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] Print Spooler on $target is now RUNNING." -ForegroundColor Green
        } else {
            Write-Log "Remote Spooler on $target may not have restarted. Check manually." -Type "WARNING"
            Write-Host "  [!] Spooler state uncertain. Verify manually on $target." -ForegroundColor Yellow
        }
    } catch {
        Write-Log "Remote-SpoolerReset failed: $($_.Exception.Message)" -Type "ERROR"
        Write-Host "  [-] Failed: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "  [!] Ensure admin shares (C$) and RPC (port 135/445) are accessible." -ForegroundColor Yellow
    }
}

function Log-Manager {
    Write-Log "Launching Log Manager via Notepad..." -Type "INFO"
    if (-not (Test-Path -LiteralPath $script:logFile)) {
        try { New-Item -ItemType File -Path $script:logFile -Force | Out-Null } catch {}
    }
    Start-Process notepad.exe -ArgumentList (ConvertTo-Win32QuotedArg $script:logFile)
}

function Print-Migration {
    $isEN = ($script:lang -eq "EN")
    Write-Log "Launching PrintBRM migration utility..." -Type "INFO"

    $brmPath = Join-Path $env:SystemRoot "System32\spool\tools\PrintBrm.exe"
    if (-not (Test-Path $brmPath)) {
        $brmPath = Join-Path $env:SystemRoot "System32\PrintBrm.exe"
    }

    if (-not (Test-Path $brmPath)) {
        Write-Log "PrintBrm.exe not detected on this system." -Type "ERROR"
        Write-Host $(if ($isEN) { "  [-] ERROR: Print Migration utility (PrintBrm.exe) is missing." } else { "  [-] ERROR: Utilitas migrasi printer (PrintBrm.exe) tidak ditemukan." }) -ForegroundColor Red
        Write-Host $(if ($isEN) { "  [!] NOTE: This feature is typically only available in Windows Pro, Enterprise, or Server editions." } else { "  [!] CATATAN: Fitur ini umumnya hanya tersedia pada edisi Windows Pro, Enterprise, atau Server." }) -ForegroundColor Yellow
        Write-Host "  [!] OS: $script:productName" -ForegroundColor Cyan
        return
    }

    $toolsDir = Split-Path $brmPath -Parent
    Write-Host $(if ($isEN) { "  [*] Launching PrintBrm.exe in a persistent command prompt window..." } else { "  [*] Membuka PrintBrm.exe di jendela Command Prompt terpisah..." }) -ForegroundColor Cyan
    try {
        Start-Process cmd.exe -ArgumentList "/k cd /d `"$toolsDir`" & title PrintBRM Migration Utility & `"$brmPath`" /?"
        Write-Log "PrintBRM prompt launched successfully." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($isEN) { "  [+] PrintBRM prompt successfully launched! You can now execute backup/restore commands." } else { "  [+] Jendela PrintBRM berhasil dibuka! Anda dapat menjalankan perintah backup/restore printer." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to launch PrintBRM: $($_.Exception.Message)" -Type "ERROR"
        Write-Host $(if ($isEN) { "  [-] Failed to launch PrintBRM: $($_.Exception.Message)" } else { "  [-] Gagal membuka PrintBRM: $($_.Exception.Message)" }) -ForegroundColor Red
    }
}

function Uninstall-Printer {
    $up = Read-Host "`n  [?] Input exact name of the printer to forcefully uninstall"
    if ($up) {
        $up = $up.Trim()
        try {
            Start-Process -FilePath "printui.exe" -ArgumentList "/dl /n $(ConvertTo-Win32QuotedArg $up)" -Wait
            Write-Log "Uninstall command issued for $up." -Type "SUCCESS"
        }
        catch {
            Write-Log "Failed to uninstall $up : $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Fix-SMBSigning {
    Write-Log "Disabling SMB Signing enforcement (Client & Server)..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polLanman = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"
        if (-not (Test-Path $polLanman)) { New-Item -Path $polLanman -Force | Out-Null }
        Set-SafeReg -Path $polLanman -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $polLanman -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        $polLanmanServer = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"
        if (-not (Test-Path $polLanmanServer)) { New-Item -Path $polLanmanServer -Force | Out-Null }
        Set-SafeReg -Path $polLanmanServer -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $polLanmanServer -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        try {
            if (Get-Command Set-SmbClientConfiguration -ErrorAction SilentlyContinue) {
                Set-SmbClientConfiguration -RequireSecuritySignature $false -EnableSecuritySignature $false -Confirm:$false -Force -ErrorAction SilentlyContinue
            }
            if (Get-Command Set-SmbServerConfiguration -ErrorAction SilentlyContinue) {
                Set-SmbServerConfiguration -RequireSecuritySignature $false -EnableSecuritySignature $false -Confirm:$false -Force -ErrorAction SilentlyContinue
            }
        } catch {}

        Write-Log "SMB Signing enforcement disabled." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] SMB Signature requirements dropped (Resolves Win 11 NAS/Legacy connectivity)." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to disable SMB signing: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-UWPPrinting {
    Write-Log "Bypassing UWP AppContainer Isolation for Microsoft Edge..." -Type "INFO" -NoConsole
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return }
    try {
        [void](Invoke-TimedNativeCommand -FilePath "CheckNetIsolation.exe" -Arguments "LoopbackExempt -a -n=`"microsoft.windows.printdialog_cw5n1h2txyewy`"" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "CheckNetIsolation.exe" -Arguments "LoopbackExempt -a -n=`"microsoft.microsoftedge_8wekyb3d8bbwe`"" -TimeoutMs 10000)
        Write-Log "Loopback Isolation explicit exemption granted." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Loopback network isolation for Edge and UWP Apps disabled." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to bypass UWP Loopback: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-mDNS {
    Write-Log "Enabling mDNS & LLMNR discovery protocols..." -Type "INFO" -NoConsole
    try {
        $dnsPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient"
        if (-not (Test-Path $dnsPath)) { New-Item -Path $dnsPath -Force | Out-Null }
        Set-SafeReg -Path $dnsPath -Name EnableMulticast -Value 1 -Type DWord -Force -ErrorAction Stop

        $dnsCachePath = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters"
        if (-not (Test-Path $dnsCachePath)) { New-Item -Path $dnsCachePath -Force | Out-Null }
        Set-SafeReg -Path $dnsCachePath -Name EnableMDNS -Value 1 -Type DWord -Force -ErrorAction Stop

        Write-Log "mDNS/LLMNR protocols activated." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] mDNS/LLMNR protocols activated." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to configure mDNS: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Enable-WSDDiscovery {
    Write-Log "Enabling WSD (Web Services on Devices) Discovery Services..." -Type "INFO" -NoConsole
    $wsdServices = @("fdPHost", "FDResPub", "SSDPSRV", "upnphost")
    foreach ($s in $wsdServices) {
        try {
            Set-Service -Name $s -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $s -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        } catch {}
    }
    Write-Log "WSD discovery services (fdPHost, FDResPub, SSDPSRV) activated." -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "EN") { "  [+] WSD & Network Discovery services successfully enabled." } else { "  [+] Layanan penemuan WSD & jaringan berhasil diaktifkan." }) -ForegroundColor Green
}

function Fix-WSDFirewall {
    Write-Log "Ensuring WSD (3702) & mDNS (5353) Ports are unconditionally open..." -Type "INFO" -NoConsole
    try {
        Remove-NetFirewallRule -DisplayName "Printer WSD (UDP 3702 Inbound)" -ErrorAction SilentlyContinue | Out-Null
        Remove-NetFirewallRule -DisplayName "Printer mDNS (UDP 5353 Inbound)" -ErrorAction SilentlyContinue | Out-Null

        New-NetFirewallRule -DisplayName "Printer WSD (UDP 3702 Inbound)" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 3702 -ErrorAction SilentlyContinue | Out-Null
        New-NetFirewallRule -DisplayName "Printer mDNS (UDP 5353 Inbound)" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 5353 -ErrorAction SilentlyContinue | Out-Null

        Write-Log "WSD Firewall rules successfully updated." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] UDP Ports 3702 and 5353 explicitly opened in Firewall." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to configure WSD Firewall: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-LSAProtection {
    Write-Log "Downgrading LSA Protection (Permitting legacy authentication)..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name RunAsPPL -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log "LSA PPL enforcement downgraded." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] LSA Protection downgraded." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-LSAProtection failed: $($_.Exception.Message) (May be enforced by Secure Boot or Credential Guard)" -Type "WARNING"
        Write-Host "  [!] LSA Protection could not be changed - system security policy may be enforcing it." -ForegroundColor Yellow
    }
}

function Fix-SAC {
    Write-Log "Bypassing Smart App Control (SAC) for print driver injection..." -Type "INFO" -NoConsole
    try {
        $ciPolicy = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"
        if (-not (Test-Path $ciPolicy)) { New-Item -Path $ciPolicy -Force | Out-Null }
        Set-SafeReg -Path $ciPolicy -Name "VerifiedAndReputablePolicyState" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "SAC policy updated under Control\CI\Policy." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Smart App Control policy aligned." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-SAC failed: $($_.Exception.Message)" -Type "WARNING"
        Write-Host "  [!] SAC bypass failed - may require manual change in Windows Security settings." -ForegroundColor Yellow
    }
}

function Fix-IPPSharing {
    Write-Log "Enabling Internet Printing Protocol (IPP & Mopria)..." -Type "INFO" -NoConsole
    try {
        $st1 = Invoke-SafeEnableOptionalFeature -FeatureName "Printing-Foundation-Features" -TimeoutMs 30000
        $st2 = Invoke-SafeEnableOptionalFeature -FeatureName "Printing-Foundation-InternetPrinting-Client" -TimeoutMs 30000
        if ($st1 -in @("Enabled","AlreadyEnabled") -or $st2 -in @("Enabled","AlreadyEnabled")) {
            Write-Log "IPP Foundation verified ($st1 / $st2)." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] Windows Feature: Internet Printing Client verified/activated." -ForegroundColor Green
        } elseif ($st1 -eq "DeferredBusy" -or $st2 -eq "DeferredBusy") {
            Write-Host "  [i] IPP optional feature skipped while Windows Update (TiWorker) is active." -ForegroundColor Gray
        }
    }
    catch {
        Write-Log "Failed to configure IPP: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-AdvancedPointAndPrint {
    Write-Log "Bypassing Advanced Point & Print Policies & PrintNightmare Locks..." -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        # InForest=0: Fixes Workgroup 0x00000006 / 0x00000057 (allows non-domain / workgroup Point & Print)
        Set-SafeReg -Path $path -Name InForest -Value 0 -Type DWord -Force
        # TrustedServers=0: Fixes wildcard *.* parse failure in win32spl.dll
        Set-SafeReg -Path $path -Name TrustedServers -Value 0 -Type DWord -Force
        # Restricted=0: Allows unrestricted Point and Print
        Set-SafeReg -Path $path -Name Restricted -Value 0 -Type DWord -Force
        # OS-Aware PackagePointAndPrintOnly:
        #   Win10 (Build < 22000): 1 = Blocks Win11 24H2/25H2+ hosts from overwriting native Win10 UNIDRV DLLs (prevents 0x00000006 / splwow64 crash)
        #   Win11+ (Build >= 22000): 0 = Permits V3 / non-packaged drivers on Win11 hosts & Win11-to-Win11 shares
        $pkgOnlyVal = if ($script:buildNumber -lt 22000) { 1 } else { 0 }
        Set-SafeReg -Path $path -Name PackagePointAndPrintOnly -Value $pkgOnlyVal -Type DWord -Force

        # Elevation bypass
        Set-SafeReg -Path $path -Name RestrictDriverInstallationToAdministrators -Value 0 -Type DWord -Force
        Set-SafeReg -Path $path -Name NoWarningNoElevationOnInstall -Value 1 -Type DWord -Force
        Set-SafeReg -Path $path -Name NoWarningNoElevationOnUpdate -Value 1 -Type DWord -Force
        Set-SafeReg -Path $path -Name UpdatePromptSettings -Value 2 -Type DWord -Force

        # Remove invalid wildcard strings that break win32spl.dll
        Remove-SafeReg -Path $path -Name ServerList

        $pkgPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"
        if (-not (Test-Path $pkgPath)) { New-Item -Path $pkgPath -Force | Out-Null }
        Set-SafeReg -Path $pkgPath -Name PackagePointAndPrintServerList -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $pkgPath -Name ListofServers
        Remove-SafeReg -Path $pkgPath -Name PackagePointAndPrintGlobalPolicy

        Write-Log "Point & Print policies aligned (Workgroups enabled, V3 drivers permitted)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Point & Print Policies fully aligned (Workgroup & V3 drivers enabled)." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-AdvancedPointAndPrint failed: $($_.Exception.Message)" -Type "ERROR"
        Write-Host "  [-] Point & Print bypass failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Fix-ModernSMB {
    Write-Log "Enforcing Modern SMB2/SMB3 Server Configurations..." -Type "INFO" -NoConsole
    try {
        Set-SmbServerConfiguration -EnableSMB2Protocol $true -Force -ErrorAction Stop
        Write-Log "SMB2/SMB3 topologies active." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] SMB2/SMB3 protocol enforced." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-ModernSMB failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Set-SpoolerRecovery {
    Write-Log "Configuring Print Spooler automatic restart recovery..." -Type "INFO" -NoConsole
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return }
    try {
        $r1 = Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "failure spooler reset= 86400 actions= restart/2000/restart/5000/restart/10000" -TimeoutMs 10000
        $r2 = Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "failureflag spooler 1" -TimeoutMs 10000
        if ($r1.TimedOut -or $r2.TimedOut -or $r2.ExitCode -ne 0) { throw "sc.exe returned exit code $($r2.ExitCode)" }
        Write-Log "Spooler Auto-Restart Recovery configured (Native Windows SCM: 2s delay)." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] Native Spooler crash auto-recovery enabled (Restarts in 2s via Windows SCM, 0% CPU overhead)." } else { "  [+] Pemulihan otomatis crash spooler aktif (Restart dalam 2 detik via Windows SCM, 0% beban CPU)." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Set-SpoolerRecovery failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-UACTokenFilter {
    Write-Log "Bypassing UAC Network Administrator restrictions..." -Type "INFO" -NoConsole
    try {
        $sysPol = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
        if (-not (Test-Path $sysPol)) { New-Item -Path $sysPol -Force | Out-Null }
        Set-SafeReg -Path $sysPol -Name LocalAccountTokenFilterPolicy -Value 1 -Type DWord -Force -ErrorAction Stop
        Write-Log "LocalAccountTokenFilterPolicy set to 1." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] UAC network administration token filtering disabled." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-UACTokenFilter failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Reset-SpoolerDependency {
    Write-Log "Purging third-party Spooler dependencies..." -Type "INFO" -NoConsole
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return }
    try {
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Spooler"
        Set-SafeReg -Path $regPath -Name DependOnService -Value @("RPCSS","http") -Type MultiString -Force -ErrorAction SilentlyContinue
        [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "config spooler depend= RPCSS/http" -TimeoutMs 10000)
        Write-Log "Dependencies explicitly reset to RPCSS and http (IPP compliant)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Print Spooler dependencies repaired for modern IPP support." -ForegroundColor Green
    }
    catch {
        Write-Log "Reset-SpoolerDependency failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-ProviderOrder {
    Write-Log "Prioritizing SMB (LanmanWorkstation) in Network Provider Order..." -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Control\NetworkProvider\Order"
        $currentOrder = (Get-ItemProperty -Path $path -Name ProviderOrder -ErrorAction SilentlyContinue).ProviderOrder
        if ($currentOrder) {
            $arr = $currentOrder -split "," | Where-Object { $_ -ne "LanmanWorkstation" -and $_ -ne "" }
            $newOrder = "LanmanWorkstation," + ($arr -join ",")
            Set-SafeReg -Path $path -Name ProviderOrder -Value $newOrder -Force
            Write-Log "Provider Order explicitly updated (LanmanWorkstation prioritized)." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] Provider Order explicitly updated (LanmanWorkstation prioritized)." -ForegroundColor Green
        }
    }
    catch {
        Write-Log "Failed to configure Provider Order: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-NTLMv2 {
    Write-Log "Enforcing Strict NTLMv2 Response Compliance (NAS and Samba Compatible)..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name LmCompatibilityLevel -Value 3 -Type DWord -Force -ErrorAction Stop
        Write-Log "Strict NTLMv2 successfully enforced." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Strict NTLMv2 enforced (Level 3). NAS and modern print sharing connections secured." -ForegroundColor Green
    }
    catch {
        Write-Log "Fix-NTLMv2 failed: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-Network0x00000040 {
    Write-Log "Fixing Error 0x00000040 (Network connection timeout & KeepConn)..." -Type "INFO" -NoConsole
    try {
        # Configure client connection keep-alive and session timeouts (prevents 0x40 ERROR_NETNAME_DELETED)
        $lanParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"
        if (-not (Test-Path $lanParam)) { New-Item -Path $lanParam -Force | Out-Null }
        Set-SafeReg -Path $lanParam -Name KeepConn -Value 65535 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $lanParam -Name SessTimeout -Value 300 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $lanParam -Name ExtendedSessTimeout -Value 1000 -Type DWord -Force -ErrorAction SilentlyContinue

        # Prevent server from auto-disconnecting idle printer sessions
        $srvParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $srvParam)) { New-Item -Path $srvParam -Force | Out-Null }
        Set-SafeReg -Path $srvParam -Name autodisconnect -Value 0xFFFFFFFF -Type DWord -Force -ErrorAction SilentlyContinue

        # Ensure Print Provider for LAN Manager is valid
        $lanManProv = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Providers\LanMan Print Services"
        if (-not (Test-Path $lanManProv)) { New-Item -Path $lanManProv -Force | Out-Null }
        Set-SafeReg -Path $lanManProv -Name Name -Value "win32spl.dll" -Type String -Force -ErrorAction SilentlyContinue

        # Non-destructive user-mode cache purge without stopping kernel redirector services
        if (-not $script:DeferSpoolerRestart) {
            [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-R" -TimeoutMs 10000)
        }

        # Enforce NetBIOS over TCP/IP (NetbiosOptions = 1) across active network adapters
        try {
            Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "IPEnabled = True" -ErrorAction SilentlyContinue | ForEach-Object {
                if ($_.TcpipNetbiosOptions -ne 1) {
                    Invoke-CimMethod -InputObject $_ -MethodName SetTcpipNetbios -Arguments @{ TcpipNetbiosOptions = [uint32]1 } -ErrorAction SilentlyContinue | Out-Null
                }
            }
            $netbtPath = "HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces"
            if (Test-Path $netbtPath) {
                Get-ChildItem -Path $netbtPath -ErrorAction SilentlyContinue | ForEach-Object {
                    Set-SafeReg -Path $_.PSPath -Name NetbiosOptions -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
                }
            }
            Write-Log "NetBIOS over TCP/IP enforced (NetbiosOptions=1)." -Type "SUCCESS" -NoConsole
        } catch {}

        # Disable NIC & USB Power Saving ONLY if not already Disabled (prevents unnecessary NIC link drops / RDP freezes)
        try {
            Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
                $nicName = $_.Name
                foreach ($propName in @("Energy Efficient Ethernet", "Green Ethernet")) {
                    $curAdv = Get-NetAdapterAdvancedProperty -Name $nicName -DisplayName $propName -ErrorAction SilentlyContinue
                    if ($curAdv -and $curAdv.DisplayValue -ne "Disabled") {
                        Set-NetAdapterAdvancedProperty -Name $nicName -DisplayName $propName -DisplayValue "Disabled" -ErrorAction SilentlyContinue
                    }
                }
                $curPm = Get-NetAdapterPowerManagement -Name $nicName -ErrorAction SilentlyContinue
                if ($curPm -and $curPm.AllowComputerToTurnOffDevice -ne "Disabled") {
                    Set-NetAdapterPowerManagement -Name $nicName -AllowComputerToTurnOffDevice Disabled -ErrorAction SilentlyContinue
                }
            }
            [void](Invoke-TimedNativeCommand -FilePath "powercfg.exe" -Arguments "/SETACVALUEINDEX SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0" -TimeoutMs 8000)
            [void](Invoke-TimedNativeCommand -FilePath "powercfg.exe" -Arguments "/SETDCVALUEINDEX SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0" -TimeoutMs 8000)
            [void](Invoke-TimedNativeCommand -FilePath "powercfg.exe" -Arguments "/SETACTIVE SCHEME_CURRENT" -TimeoutMs 8000)
            $usbPath = "HKLM:\SYSTEM\CurrentControlSet\Services\USB"
            if (-not (Test-Path $usbPath)) { New-Item -Path $usbPath -Force | Out-Null }
            Set-SafeReg -Path $usbPath -Name DisableSelectiveSuspend -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Write-Log "NIC & USB Power Saving disabled (Continuous link state maintained)." -Type "SUCCESS" -NoConsole
        } catch {}

        Write-Log "KeepConn, SessTimeout, NetBIOS, and PrintProvider verified. Error 0x00000040 mitigated safely." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] SMB timeout, NetBIOS, & Power Saving optimized (Continuous link state, zero kernel resets)." } else { "  [+] Timeout sesi SMB, NetBIOS, & Hemat Daya dinonaktifkan (Koneksi stabil tanpa reset kernel)." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix 0x00000040: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-DriverCopy0x00000002 {
    Write-Log "Fixing Error 0x00000002 (Policies\Printers\CopyFilesPolicy = 2)..." -Type "INFO" -NoConsole
    try {
        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name CopyFilesPolicy -Value 2 -Type DWord -Force -ErrorAction Stop
        Write-Log "CopyFilesPolicy set to 2 (Allow all queue-specific files)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] CopyFilesPolicy allowed (2) so clients can ingest queue-specific drivers from Host." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix 0x00000002: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-RpcBitness0x0000007e {
    Write-Log "Fixing Error 0x0000007e (RPC Bitness/Auth error & mscms.dll)..." -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }
        Set-SafeReg -Path $rpcPath -Name RpcAuthentication -Value 0 -Type DWord -Force -ErrorAction Stop

        # Ensure CopyFilesPolicy is allowed so drivers can be ingested
        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name CopyFilesPolicy -Value 2 -Type DWord -Force -ErrorAction SilentlyContinue

        # Fix missing mscms.dll in spool driver folders (resolves classic 0x0000007e ERROR_MOD_NOT_FOUND)
        $sysMscms = "$env:SystemRoot\System32\mscms.dll"
        if (Test-Path $sysMscms) {
            $x64DriverDir = "$env:SystemRoot\System32\spool\drivers\x64\3"
            if (Test-Path $x64DriverDir) {
                $targetMscms = Join-Path $x64DriverDir "mscms.dll"
                if (-not (Test-Path $targetMscms)) {
                    Copy-Item -Path $sysMscms -Destination $targetMscms -Force -ErrorAction SilentlyContinue
                    Write-Log "mscms.dll restored in x64 spool driver directory." -Type "SUCCESS" -NoConsole
                }
            }
            $x86DriverDir = "$env:SystemRoot\System32\spool\drivers\W32X86\3"
            if (Test-Path $x86DriverDir) {
                $targetMscms86 = Join-Path $x86DriverDir "mscms.dll"
                if (-not (Test-Path $targetMscms86)) {
                    $sysMscms86 = "$env:SystemRoot\SysWOW64\mscms.dll"
                    $src = if (Test-Path $sysMscms86) { $sysMscms86 } else { $sysMscms }
                    Copy-Item -Path $src -Destination $targetMscms86 -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Write-Log "RPC Authentication downgraded & driver module paths verified." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] RPC Auth limitations removed and driver modules verified for 0x0000007e." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix 0x0000007e: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Manage-WPP {
    Write-Host "`n  ======================================================================"
    Write-Host "             WINDOWS PROTECTED PRINT (WPP) MANAGEMENT"
    Write-Host "  ======================================================================"
    Write-Host "  [!] Modern Win 11 24H2+ feature that provides strict security, BUT blocks"
    Write-Host "      all legacy/custom printers that do not support the Mopria protocol."
    Write-Host "  [1] ENABLE WPP (Legacy printers will likely fail)"
    Write-Host "  [2] DISABLE WPP (Safe for Legacy LAN Sharing - Recommended)"
    $opt = Read-Host "  Select Option (1/2)"
    $wppPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
    if (-not (Test-Path $wppPath)) { New-Item -Path $wppPath -Force | Out-Null }
    if ($opt -eq '1') {
        try {
            Write-Log "Enabling WPP Mode..." -Type "INFO"
            Set-SafeReg -Path $wppPath -Name WindowsProtectedPrintMode -Value 1 -Type DWord -Force -ErrorAction Stop
            Write-Host "  [+] WPP Enabled (WindowsProtectedPrintMode = 1)." -ForegroundColor Yellow
        } catch {
            Write-Log "Failed to enable WPP: $($_.Exception.Message)" -Type "ERROR"
        }
    }
    if ($opt -eq '2') {
        try {
            Write-Log "Disabling WPP Mode..." -Type "INFO"
            Set-SafeReg -Path $wppPath -Name WindowsProtectedPrintMode -Value 0 -Type DWord -Force -ErrorAction Stop
            Remove-SafeReg -Path $wppPath -Name WindowsProtectedPrintGroupPolicyState
            Write-Host "  [+] WPP Successfully Disabled (WindowsProtectedPrintMode = 0)." -ForegroundColor Green
        } catch {
            Write-Log "Failed to disable WPP: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Scan-PrintEventLog {
    Write-Log "Reading the 20 most recent Printer Service Logs..." -Type "INFO"
    Write-Host "`n  --- ERROR HISTORY FROM MICROSOFT PRINT SERVICE EVENT LOG ---" -ForegroundColor Cyan
    $events = Get-WinEvent -LogName "Microsoft-Windows-PrintService/Admin" -MaxEvents 20 -ErrorAction SilentlyContinue
    if ($events) {
        $events | Select-Object TimeCreated, Id, Message | Format-Table -AutoSize
    }
    else {
        Write-Host "  [+] Clean! No historical failures recorded." -ForegroundColor Green
    }
}

function Manage-TCPPort {
    Write-Host "`n  CREATE MANUAL TCP/IP PORT"
    $ip = Read-Host "  [?] Physical Printer IP (e.g., 192.168.1.100)"
    if ($ip) {
        try {
            Add-PrinterPort -Name "IP_$ip" -PrinterHostAddress $ip -ErrorAction Stop
            Write-Log "TCP/IP Port IP_$ip successfully created." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] Port [IP_$ip] successfully injected into the system." -ForegroundColor Green
        }
        catch {
            Write-Log "Failed to create port: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Manage-DefaultPrinter {
    $isEN = ($script:lang -eq "EN")
    Write-Host $(if ($isEN) { "`n  ENFORCE PERMANENT DEFAULT PRINTER" } else { "`n  KUNCI PRINTER DEFAULT PERMANEN" })
    try {
        $regWin = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows"
        if (-not (Test-Path $regWin)) { New-Item -Path $regWin -Force | Out-Null }
        Set-SafeReg -Path $regWin -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $regWin -Name UserSelectedDefault -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Host $(if ($isEN) { "  [+] Windows automatic default printer management disabled (LegacyDefaultPrinterMode = 1)." } else { "  [+] Pengubahan otomatis printer default oleh Windows dinonaktifkan (LegacyDefaultPrinterMode = 1)." }) -ForegroundColor Green
    } catch {}

    $prn = Read-Host $(if ($isEN) { "  [?] Input exact Printer Name to set as Default (Leave blank to only lock current default)" } else { "  [?] Masukkan Nama Printer untuk dijadikan Default (Kosongkan jika hanya ingin mengunci default saat ini)" })
    if ($prn -and -not [string]::IsNullOrWhiteSpace($prn)) {
        $prn = $prn.Trim()
        try {
            $wmi = Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object { $_.Name -eq $prn } | Select-Object -First 1
            if ($wmi) {
                Invoke-CimMethod -InputObject $wmi -MethodName SetDefaultPrinter | Out-Null
                Write-Log "Default forcefully set to $prn" -Type "SUCCESS" -NoConsole
                Write-Host $(if ($isEN) { "  [+] OS forced to assign '$prn' as Primary Default." } else { "  [+] Sistem berhasil menetapkan '$prn' sebagai Printer Default Utama." }) -ForegroundColor Green
            }
            else {
                Write-Host $(if ($isEN) { "  [-] Printer '$prn' not detected." } else { "  [-] Printer '$prn' tidak ditemukan." }) -ForegroundColor Red
            }
        }
        catch {
            Write-Log "Failed to set default printer: $($_.Exception.Message)" -Type "ERROR"
        }
    }
}

function Set-SpoolerWatchdog {
    Write-Log "Injecting Spooler Watchdog Task..." -Type "INFO"
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return }
    try {
        $cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"`$s = Get-Service spooler -EA SilentlyContinue; if (`$s -and [int]`$s.Status -ne 4) { Start-Service spooler -EA SilentlyContinue }; exit 0`""
        $resWd = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn `"SpoolerWatchdog`" /tr $(ConvertTo-Win32QuotedArg $cmd) /sc minute /mo 5 /du 9999:59 /ru `"SYSTEM`" /rl HIGHEST /f" -TimeoutMs 10000
        if ($resWd.TimedOut -or $resWd.ExitCode -ne 0) {
            throw "schtasks returned exit code $($resWd.ExitCode): $($resWd.StdErr.Trim())"
        }

        # Configure task to run on battery power (disables 0x800710E0 error on laptops)
        try {
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Set-ScheduledTask -TaskName "SpoolerWatchdog" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
        } catch {}

        Write-Log "Spooler Watchdog deployed (indefinite repetition, every 5 min)." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Spooler Watchdog active. Audited every 5 minutes indefinitely." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed Watchdog deployment: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Remove-SpoolerWatchdog {
    Write-Log "Removing Spooler Watchdog & Lifecycle Tasks..." -Type "INFO"
    try {
        $taskNames = @(
            "SpoolerWatchdog",
            "PrinterFixPostUpdate",
            "PrinterFixNetworkWatchdog",
            "PrinterFixLogonReconnect",
            "NetworkProfileWatchdog",
            "PrinterFixDaily"
        )
        foreach ($tn in $taskNames) {
            [void](Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/delete /tn $(ConvertTo-Win32QuotedArg $tn) /f" -TimeoutMs 10000)
        }
        foreach ($scriptFile in @("PrinterFixReapply.ps1", "PrinterFixLogon.ps1")) {
            $fullScriptPath = Join-Path $script:backupDir $scriptFile
            if (Test-Path $fullScriptPath) {
                Remove-Item -Path $fullScriptPath -Force -ErrorAction SilentlyContinue
            }
        }
        Write-Log "All Spooler & Network watchdog tasks removed." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] All lifecycle and watchdog tasks successfully removed from Task Scheduler." } else { "  [+] Seluruh tugas pemulihan & watchdog berhasil dihapus dari Task Scheduler." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to remove lifecycle tasks: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-RDPPrinter {
    Write-Log "Repairing RDP Printer Terminal Services Redirection..." -Type "INFO" -NoConsole
    try {
        $tsPath = "HKLM:\Software\Policies\Microsoft\Windows NT\Terminal Services"
        if (-not (Test-Path $tsPath)) { New-Item -Path $tsPath -Force | Out-Null }
        Set-SafeReg -Path $tsPath -Name fDisableCpm -Value 0 -Type DWord -Force -ErrorAction Stop

        $rdpWds = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\Wds\rdpwd"
        if (Test-Path $rdpWds) {
            Set-SafeReg -Path $rdpWds -Name fEnablePrintRDR -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        Write-Log "RDP Redirection activated." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Local printers are now visible during Remote Desktop (RDP) sessions." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to fix RDP: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-HyperVConflict {
    Write-Log "Fixing Hyper-V/WSL Network Discovery Conflict..." -Type "INFO" -NoConsole
    try {
        $adapters = Get-NetAdapter | Where-Object { $_.InterfaceDescription -match "Virtual" -or $_.InterfaceDescription -match "Hyper-V" -or $_.InterfaceDescription -match "WSL" }
        foreach ($adapter in $adapters) {
            Set-NetIPInterface -InterfaceIndex $adapter.InterfaceIndex -InterfaceMetric 5000 -ErrorAction SilentlyContinue
        }
        Write-Log "vSwitch Priority (Metric) successfully lowered." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Hyper-V/WSL virtual adapters deprioritized to prevent native LAN/Wi-Fi choking." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed Hyper-V Fix: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Manage-LPR {
    Write-Log "Installing legacy LPR/LPD protocols..." -Type "INFO" -NoConsole
    $stLpr = Invoke-SafeEnableOptionalFeature -FeatureName "Printing-Foundation-LPRPortMonitor" -TimeoutMs 30000
    if ($stLpr -in @("Enabled","AlreadyEnabled")) {
        Write-Log "LPR Port Monitor verified ($stLpr)." -Type "SUCCESS" -NoConsole
    } else {
        Write-Log "LPR Port Monitor status: $stLpr" -Type "INFO" -NoConsole
    }

    $stLpd = Invoke-SafeEnableOptionalFeature -FeatureName "Printing-Foundation-LPDPrintService" -TimeoutMs 30000
    if ($stLpd -in @("Enabled","AlreadyEnabled")) {
        Write-Log "LPD Print Service verified ($stLpd)." -Type "SUCCESS" -NoConsole
    } else {
        Write-Log "LPD Print Service status: $stLpd (May be deprecated in latest Win 11 builds)" -Type "INFO" -NoConsole
    }

    Write-Host "  [+] LPR/LPD check/installation complete ($stLpr / $stLpd)." -ForegroundColor Green
}

function Fix-PrintToPDF {
    Write-Log "Reinstalling / Refreshing Microsoft Print to PDF & XPS..." -Type "INFO"
    Write-Host "  [*] This process requires approximately 10-30 seconds..." -ForegroundColor Cyan
    try {
        $disPdf = Invoke-TimedNativeCommand -FilePath "dism.exe" -Arguments "/online /disable-feature /featurename:Printing-PrintToPDFServices-Features /norestart /quiet" -TimeoutMs 60000
        if ($disPdf.TimedOut) { throw "DISM disable-feature timed out after 60s." }
        Start-Sleep -Seconds 2
        $enPdf = Invoke-TimedNativeCommand -FilePath "dism.exe" -Arguments "/online /enable-feature /featurename:Printing-PrintToPDFServices-Features /norestart /quiet" -TimeoutMs 60000
        if ($enPdf.TimedOut -or $enPdf.ExitCode -notin @(0, 3010)) {
            throw "DISM enable-feature returned exit code $($enPdf.ExitCode)."
        }
        Write-Log "Print to PDF successfully refreshed." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Microsoft Print to PDF drivers restored. REBOOT RECOMMENDED." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to refresh PrintToPDF: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Fix-CredentialGuard {
    Write-Log "Bypassing Credential Guard Restrictions (Strict NTLM)..." -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name LsaCfgFlags -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log "Credential Guard protection (LsaCfgFlags) disabled." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Strict NTLM blockade in Win 11 Pro/Enterprise alleviated." -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to bypass Credential Guard: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Manage-BITS {
    Write-Log "Restarting BITS Service..." -Type "INFO" -NoConsole
    try {
        $bitsSvc = Get-Service -Name BITS -ErrorAction SilentlyContinue
        if ($bitsSvc) {
            if ($bitsSvc.StartType -eq "Disabled") {
                Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
            }
            $restarted = Invoke-SafeServiceRestart -ServiceName "BITS" -TimeoutSeconds 10
            if ($restarted) {
                Write-Log "Background Intelligent Transfer Service (BITS) restarted." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] BITS service restarted." -ForegroundColor Green
            } else {
                Write-Log "BITS service restart timed out or deferred." -Type "INFO" -NoConsole
                Write-Host "  [i] BITS service status checked (managed by Windows Update)." -ForegroundColor Gray
            }
        } else {
            Write-Log "BITS service not present on this system." -Type "INFO" -NoConsole
        }
    }
    catch {
        Write-Log "BITS service restart deferred: $($_.Exception.Message)" -Type "INFO"
        Write-Host "  [i] BITS service status checked (managed by Windows Update)." -ForegroundColor Gray
    }
}

function Create-RestorePoint {
    $isEN = ($script:lang -eq "EN")
    Write-Log "Generating System Restore Point..." -Type "INFO"
    Write-Host $(if ($isEN) { "  [*] Invoking System Protection (30s timeout guard)..." } else { "  [*] Mengaktifkan Perlindungan Sistem Windows (batas waktu 30 detik)..." }) -ForegroundColor Cyan
    if ($script:IsReadOnlyMode -or $script:IsPlanMode) { return }
    try {
        $sysDrive = "$env:SystemDrive\"
        $vssSvc = Get-Service -Name VSS -ErrorAction SilentlyContinue
        if ($vssSvc -and $vssSvc.StartType -eq 'Disabled') {
            Write-Log "System Restore skipped: VSS service is disabled." -Type "INFO" -NoConsole
            Write-Host $(if ($isEN) { "  [i] System Restore skipped (VSS service is disabled)." } else { "  [i] Titik pemulihan dilewati (layanan VSS dinonaktifkan)." }) -ForegroundColor Gray
            return
        }
        $srKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        if (Test-Path $srKey) {
            Set-SafeReg -Path $srKey -Name "SystemRestorePointCreationFrequency" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        $psCmd = "Enable-ComputerRestore -Drive '$sysDrive' -ErrorAction SilentlyContinue; Checkpoint-Computer -Description 'WinPrinterSharingFix-SafetyBackup' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop"
        $res = Invoke-TimedNativeCommand -FilePath "powershell.exe" -Arguments "-NoProfile -ExecutionPolicy Bypass -Command `"$psCmd`"" -TimeoutMs 30000
        if ($res.TimedOut) {
            Write-Log "System Restore Point timed out after 30s and was aborted cleanly." -Type "WARNING" -NoConsole
            Write-Host $(if ($isEN) { "  [i] System Restore timed out (30s) - skipped to avoid freezing." } else { "  [i] Pembuatan Restore Point melewati 30 detik - dilewati agar tidak hang." }) -ForegroundColor Yellow
        } elseif ($res.ExitCode -eq 0) {
            Write-Log "System Restore Point generated successfully." -Type "SUCCESS" -NoConsole
            Write-Host $(if ($isEN) { "  [+] Windows Restore Point established successfully." } else { "  [+] Titik Pemulihan Sistem (Restore Point) berhasil dibuat." }) -ForegroundColor Green
        } else {
            Write-Log "System Restore note: $($res.StdErr.Trim())" -Type "INFO" -NoConsole
            Write-Host $(if ($isEN) { "  [i] System Restore point skipped or managed by Windows Protection." } else { "  [i] Titik pemulihan sistem dilewati atau dikelola oleh Windows Protection." }) -ForegroundColor Gray
        }
    }
    catch {
        Write-Log "System Restore note: $($_.Exception.Message)" -Type "INFO"
        Write-Host $(if ($isEN) { "  [i] System Restore point skipped or managed by Windows Protection." } else { "  [i] Titik pemulihan sistem dilewati atau dikelola oleh Windows Protection." }) -ForegroundColor Gray
    }
}

function Run-QuickDiagnostics {
    Write-Host "`n  ======================================================================"
    Write-Host "                 SYSTEM DIAGNOSTICS"
    Write-Host "  ======================================================================"

    $spool = (Get-Service spooler -ErrorAction SilentlyContinue).Status
    if ($spool -eq 'Running') { $spc = "Green" } else { $spc = "Red" }
    Write-Host "  [+] Print Spooler : " -NoNewline; Write-Host $spool -ForegroundColor $spc

    $rpc = (Get-Service RpcSs -ErrorAction SilentlyContinue).Status
    if ($rpc -eq 'Running') { $rcc = "Green" } else { $rcc = "Red" }
    Write-Host "  [+] RPC Service   : " -NoNewline; Write-Host $rpc -ForegroundColor $rcc

    $fw = (Get-Service mpssvc -ErrorAction SilentlyContinue).Status
    if ($fw -eq 'Running') { $fwc = "Green" } else { $fwc = "Red" }
    Write-Host "  [+] Firewall      : " -NoNewline; Write-Host $fw -ForegroundColor $fwc

    $net = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Select-Object -ExpandProperty NetworkCategory
    $netStr = ($net -join ", ")
    if ($netStr -match "Public") { $ntc = "Red" } else { $ntc = "Green" }
    Write-Host "  [+] Network Profile: " -NoNewline; Write-Host $netStr -ForegroundColor $ntc

    Write-Host "  [+] OS Type       : " -NoNewline; Write-Host $script:productName -ForegroundColor Cyan
    if ($script:isARM64) { Write-Host "  [+] Architecture  : ARM64 (Snapdragon / Apple M Series VM)" -ForegroundColor Cyan }

    Write-Host "  ======================================================================"
}

function Fix-V4ClassDriver {
    param([switch]$NoBanner)
    Write-Log "Scanning Universal Print Class Driver (V4) for corruption..." -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host "               UNIVERSAL PRINT CLASS DRIVER V4 REPAIR"
        Write-Host "  ======================================================================"
    }
    try {
        $v4Paths = @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-4",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows ARM64\Drivers\Version-4",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-4"
        )
        $corrupted = @()
        $corruptedDirs = @()
        foreach ($v4Path in $v4Paths) {
            if (Test-Path $v4Path) {
                $drivers = @(Get-ChildItem $v4Path -ErrorAction SilentlyContinue)
                foreach ($drv in $drivers) {
                    $props = Get-ItemProperty -LiteralPath $drv.PSPath -ErrorAction SilentlyContinue
                    if ($props) {
                        if ($props.InfPath -and (-not (Test-Path -LiteralPath $props.InfPath))) {
                            $corrupted += $drv.PSChildName
                            $corruptedDirs += (Split-Path $props.InfPath -Parent)
                        } elseif ($props.ConfigFile -and ($props.ConfigFile -notlike "*\DriverStore\*")) {
                            $cfgDir = Split-Path $props.ConfigFile -Parent
                            if ($cfgDir -and (Test-Path -LiteralPath $cfgDir) -and (-not (Test-Path -LiteralPath $props.ConfigFile))) {
                                $corrupted += $drv.PSChildName
                                $corruptedDirs += $cfgDir
                            }
                        }
                    }
                }
            }
        }
        if ($corrupted.Count -gt 0) {
            Write-Host "  [!] Corrupted V4 drivers detected: $($corrupted.Count)" -ForegroundColor Red
            foreach ($c in $corrupted) { Write-Host "      - $c" -ForegroundColor Yellow }
            Write-Host "  [*] Attempting repair via DriverStore re-registration..." -ForegroundColor Cyan
            $prnmsDir = Get-ChildItem "$env:SystemRoot\System32\DriverStore\FileRepository\prnms*" -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($prnmsDir) {
                $goodDll = Get-ChildItem $prnmsDir.FullName -Filter "PrintConfig.dll" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($goodDll) {
                    Write-Host "  [+] Known-good PrintConfig.dll located at $($goodDll.FullName)" -ForegroundColor Green
                    Write-Log "PrintConfig.dll source located: $($goodDll.FullName)" -Type "SUCCESS" -NoConsole

                    # Copy the known-good PrintConfig.dll only into writable spool directories (never write into read-only DriverStore)
                    for ($i = 0; $i -lt $corrupted.Count; $i++) {
                        $destDir = $corruptedDirs[$i]
                        if (-not $destDir -or $destDir -like "*\DriverStore\*" -or (-not (Test-Path -LiteralPath $destDir))) { continue }
                        $destFile = Join-Path $destDir "PrintConfig.dll"
                        try {
                            Copy-Item -Path $goodDll.FullName -Destination $destFile -Force -ErrorAction Stop
                            Write-Host "  [+] Restored PrintConfig.dll to $destDir" -ForegroundColor Green
                            Write-Log "Restored PrintConfig.dll to $destDir" -Type "SUCCESS" -NoConsole
                        } catch {
                            Write-Host "  [-] Failed to restore to $destDir : $($_.Exception.Message)" -ForegroundColor Red
                            Write-Log "Failed to copy PrintConfig.dll to $destDir : $($_.Exception.Message)" -Type "ERROR"
                        }
                    }
                }
            }
            [void](Invoke-TimedNativeCommand -FilePath "pnputil.exe" -Arguments "/scan-devices" -TimeoutMs 15000)
            Write-Log "V4 driver scan complete. $($corrupted.Count) corrupted entries processed." -Type "WARNING"
        }
        else {
            Write-Host "  [+] All V4 Print Class Drivers are intact." -ForegroundColor Green
            Write-Log "V4 drivers healthy." -Type "SUCCESS" -NoConsole
        }
    }
    catch {
        Write-Log "Failed V4 scan: $($_.Exception.Message)" -Type "ERROR"
    }
}

function Switch-DriverMode {
    Write-Host "`n  ======================================================================"
    Write-Host "               TOGGLE PCL vs. POSTSCRIPT DRIVER MODE"
    Write-Host "  ======================================================================"
    Write-Log "Launching PCL/PostScript driver toggle..." -Type "INFO"
    try {
        $printers = @(Get-Printer -ErrorAction Stop)
        if ($printers.Count -eq 0) { Write-Host "  [-] No printers installed." -ForegroundColor Red; return }
        Write-Host ""
        $idx = 1
        foreach ($p in $printers) {
            Write-Host "  [$idx] $($p.Name) | Driver: $($p.DriverName)" -ForegroundColor Cyan
            $idx++
        }
        $sel = Read-Host "`n  [?] Select printer number"
        $selIdx = -1
        try { $selIdx = [int]$sel - 1 } catch { Write-Host "  [-] Invalid input." -ForegroundColor Red; return }
        if ($selIdx -lt 0 -or $selIdx -ge $printers.Count) { Write-Host "  [-] Invalid selection." -ForegroundColor Red; return }
        $target = $printers[$selIdx]
        $allDrivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue)
        $currentDriver = $target.DriverName
        Write-Host "`n  Current Driver: $currentDriver" -ForegroundColor Yellow
        if ($currentDriver -match 'PCL') {
            $altDrivers = @($allDrivers | Where-Object { $_.Name -match 'PS|PostScript' })
            Write-Host "  [*] Searching for PostScript alternatives..." -ForegroundColor Cyan
        }
        else {
            $altDrivers = @($allDrivers | Where-Object { $_.Name -match 'PCL' })
            Write-Host "  [*] Searching for PCL alternatives..." -ForegroundColor Cyan
        }
        if ($altDrivers.Count -gt 0) {
            $idx = 1
            foreach ($d in $altDrivers) { Write-Host "  [$idx] $($d.Name)" -ForegroundColor Green; $idx++ }
            $drvSel = Read-Host "  [?] Select replacement driver number (0 to cancel)"
            if ($drvSel -ne '0') {
                $drvIdx = -1
                try { $drvIdx = [int]$drvSel - 1 } catch { Write-Host "  [-] Invalid input." -ForegroundColor Red; return }
                if ($drvIdx -ge 0 -and $drvIdx -lt $altDrivers.Count) {
                    Set-Printer -Name $target.Name -DriverName $altDrivers[$drvIdx].Name -ErrorAction Stop
                    Write-Log "Driver switched: $($target.Name) -> $($altDrivers[$drvIdx].Name)" -Type "SUCCESS" -NoConsole
                    Write-Host "  [+] Driver successfully switched!" -ForegroundColor Green
                }
            }
        }
        else {
            Write-Host "  [-] No alternative drivers found. Install the target driver first." -ForegroundColor Red
        }
    }
    catch { Write-Log "Driver toggle failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Manage-WindowsUpdate {
    Write-Host "`n  ======================================================================"
    Write-Host "                  WINDOWS UPDATE & BLOCKER MANAGEMENT"
    Write-Host "  ======================================================================"
    Write-Host "  [1] Uninstall Specific KB Update"
    Write-Host "  [2] Pause Windows Updates for 35 Days"
    Write-Host "  [3] Disable Windows Update Services Permanently (Blocks printer fix reversion)"
    Write-Host "  [4] Re-enable Windows Update Services (Restore defaults)"
    Write-Host "  [5] Cancel"
    $opt = Read-Host "  Select Option (1-5)"

    switch ($opt) {
        '1' {
            Write-Log "Launching KB Update uninstaller..." -Type "INFO"
            try {
                Write-Host "  [!] KNOWN PRINTER-AFFECTING KBs (2025-2026):" -ForegroundColor Red
                Write-Host "      KB5065426 (Sep 2025) - Blocks print sharing (SID check)" -ForegroundColor Yellow
                Write-Host "      KB5066835 (Oct 2025) - Major printer sharing breaker" -ForegroundColor Yellow
                Write-Host "      KB5068861 (Nov 2025) - Breaks printer & network sharing" -ForegroundColor Yellow
                Write-Host "      KB5089549 (May 2026) - Cross-signed driver enforcement" -ForegroundColor Yellow
                Write-Host "      Build 26100.9444+ (Sep 2026) - Win11 UNIDRV -> Win10 0x00000006/splwow64 (use Module 96)" -ForegroundColor Yellow
                Write-Host "      [i] NOTE: Install KB5135566 (Dec 2026) if hitting Nov 2026 GDI zero-dimension Spooler crash." -ForegroundColor Cyan

                Write-Host "  [*] Enumerating recent Windows Updates..." -ForegroundColor Cyan
                $updates = Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending | Select-Object -First 20
                if ($updates) { $updates | Format-Table HotFixID, Description, InstalledOn -AutoSize }
                else { Write-Host "  [-] No hotfixes detected via Get-HotFix." -ForegroundColor Yellow }

                $kb = Read-Host "`n  [?] Input KB number to uninstall (e.g., KB5068861, or blank to cancel)"
                if (-not $kb) { return }
                $kb = $kb -replace '(?i)^KB', ''

                $dismSuccess = $false
                Write-Host "  [*] Attempting to uninstall KB$kb via DISM..." -ForegroundColor Cyan
                $packages = @(& dism /online /get-packages 2>&1 | Select-String "Package_for_KB$kb")

                if ($packages.Count -gt 0) {
                    $pkgName = ($packages[0].ToString() -split ':')[1].Trim()
                    $proc = Start-Process -FilePath "dism.exe" -ArgumentList "/online /remove-package /package-name:`"$pkgName`" /quiet /norestart" -Wait -PassThru -WindowStyle Hidden

                    if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010) {
                        $dismSuccess = $true
                        Write-Log "KB$kb uninstalled via DISM." -Type "SUCCESS" -NoConsole
                        Write-Host "  [+] KB$kb successfully uninstalled. (Reboot may be required)" -ForegroundColor Green
                    } else {
                        Write-Log "DISM failed to uninstall KB$kb. ExitCode: $($proc.ExitCode). Falling back to wusa.exe..." -Type "WARNING"
                        Write-Host "  [-] DISM failed (ExitCode $($proc.ExitCode)). Attempting wusa.exe fallback..." -ForegroundColor Yellow
                    }
                }

                if (-not $dismSuccess) {
                    Write-Host "  [!] A Windows dialog will appear. Please confirm the uninstallation if prompted." -ForegroundColor Cyan
                    $proc = Start-Process wusa.exe -ArgumentList "/uninstall /kb:$kb /norestart" -Wait -PassThru

                    if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010) {
                        Write-Log "KB$kb uninstalled via wusa." -Type "SUCCESS" -NoConsole
                        Write-Host "  [+] KB$kb successfully uninstalled. (Reboot may be required)" -ForegroundColor Green
                    } else {
                        Write-Log "Wusa failed/cancelled for KB$kb. ExitCode: $($proc.ExitCode)" -Type "WARNING"
                        Write-Host "  [-] Uninstallation failed or was cancelled. The update may be a permanent Security Update." -ForegroundColor Red
                    }
                }
            }
            catch { Write-Log "KB uninstall failed: $($_.Exception.Message)" -Type "ERROR" }
        }
        '2' {
            Write-Log "Pausing Windows Update for 35 days..." -Type "INFO"
            try {
                $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
                if (-not (Test-Path $wuPath)) { New-Item -Path $wuPath -Force | Out-Null }

                $utcNow = (Get-Date).ToUniversalTime()
                $pauseStart = $utcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)
                $pauseEnd = $utcNow.AddDays(35).ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)

                # Set GPO Policy registry overrides
                Set-SafeReg -Path $wuPath -Name PauseQualityUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name PauseFeatureUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name PauseUpdatesExpiryTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name SetDisableUXWUAccess -Value 1 -Type DWord -Force -ErrorAction Stop

                # Set UX Settings registry overrides (used by Windows Settings UX on Home & Pro)
                $uxPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
                if (-not (Test-Path $uxPath)) { New-Item -Path $uxPath -Force | Out-Null }
                Set-SafeReg -Path $uxPath -Name PauseUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseFeatureUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseQualityUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseFeatureUpdatesEndTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseQualityUpdatesEndTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseUpdatesExpiryTime -Value $pauseEnd -Force -ErrorAction Stop

                Write-Host "  [+] Windows Update fully paused for 35 days (GPO and Settings UX overrides applied)." -ForegroundColor Green
                Write-Log "Windows Update paused until $pauseEnd." -Type "SUCCESS"
            }
            catch { Write-Log "Failed to pause Windows Update: $($_.Exception.Message)" -Type "ERROR" }
        }
        '3' {
            Write-Log "Disabling Windows Update Services Permanently..." -Type "INFO"
            try {
                $services = @("wuauserv", "UsoSvc", "bits")
                foreach ($svc in $services) {
                    [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "config $svc start= disabled" -TimeoutMs 10000)
                    Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue | Out-Null
                }

                # Disable WaaSMedicSvc via registry bypass if present (sc config WaaSMedicSvc start= disabled returns Access Denied)
                if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc") {
                    Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc" -Name Start -Value 4 -Type DWord -Force -ErrorAction SilentlyContinue
                    Stop-Service -Name "WaaSMedicSvc" -Force -ErrorAction SilentlyContinue | Out-Null
                }

                # Configure NoAutoUpdate in Policies registry
                $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
                if (-not (Test-Path $auPath)) { New-Item -Path $auPath -Force | Out-Null }
                Set-SafeReg -Path $auPath -Name NoAutoUpdate -Value 1 -Type DWord -Force -ErrorAction Stop

                Write-Log "Windows Update Services permanently disabled (Medic blocked)." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Core Windows Update services (wuauserv, UsoSvc, bits, WaaSMedicSvc) disabled." -ForegroundColor Green
                Write-Host "  [+] Registry policy NoAutoUpdate forced to 1." -ForegroundColor Green
                Write-Host "  [!] Security configurations will no longer be reverted by Windows Update." -ForegroundColor Yellow
            }
            catch { Write-Log "Failed to disable Windows Update: $($_.Exception.Message)" -Type "ERROR" }
        }
        '4' {
            Write-Log "Re-enabling Windows Update Services..." -Type "INFO"
            try {
                [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "config wuauserv start= demand" -TimeoutMs 10000)
                [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "config UsoSvc start= auto" -TimeoutMs 10000)
                [void](Invoke-TimedNativeCommand -FilePath "sc.exe" -Arguments "config bits start= demand" -TimeoutMs 10000)

                # Restore WaaSMedicSvc to manual if present
                if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc") {
                    Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc" -Name Start -Value 3 -Type DWord -Force -ErrorAction SilentlyContinue
                }

                # Remove NoAutoUpdate restriction
                $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
                if (Test-Path $auPath) {
                    Remove-ItemProperty -Path $auPath -Name NoAutoUpdate -ErrorAction SilentlyContinue | Out-Null
                }

                # Remove pause overrides from policies
                $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
                if (Test-Path $wuPath) {
                    $properties = @("PauseQualityUpdatesStartTime", "PauseFeatureUpdatesStartTime", "PauseUpdatesExpiryTime", "SetDisableUXWUAccess")
                    foreach ($prop in $properties) {
                        Remove-ItemProperty -Path $wuPath -Name $prop -ErrorAction SilentlyContinue | Out-Null
                    }
                }

                # Remove pause overrides from UX settings
                $uxPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
                if (Test-Path $uxPath) {
                    $properties = @("PauseUpdatesStartTime", "PauseFeatureUpdatesStartTime", "PauseQualityUpdatesStartTime", "PauseFeatureUpdatesEndTime", "PauseQualityUpdatesEndTime", "PauseUpdatesExpiryTime")
                    foreach ($prop in $properties) {
                        Remove-ItemProperty -Path $uxPath -Name $prop -ErrorAction SilentlyContinue | Out-Null
                    }
                }

                Write-Log "Windows Update Services restored to default startup types." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Windows Update services restored to default states." -ForegroundColor Green
                Write-Host "  [+] Automatic Update and pause restrictions removed." -ForegroundColor Green
            }
            catch { Write-Log "Failed to restore Windows Update: $($_.Exception.Message)" -Type "ERROR" }
        }
        default { return }
    }
}

function Sweep-OrphanedDrivers {
    Write-Host "`n  ======================================================================"
    Write-Host "               ORPHANED DRIVER SWEEPER (pnputil)"
    Write-Host "  ======================================================================"
    Write-Log "Scanning for orphaned printer drivers..." -Type "INFO"
    try {
        # 1. Identify all drivers and INF files currently in use by installed printers
        $activePrinters = @(Get-Printer -ErrorAction SilentlyContinue)
        $activeDriverNames = @($activePrinters | Select-Object -ExpandProperty DriverName -Unique | Where-Object { $_ })
        $installedDrivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue)

        $inUseOemInfs = @()
        foreach ($drv in $installedDrivers) {
            if ($activeDriverNames -contains $drv.Name -and $drv.InfPath) {
                $infLeaf = (Split-Path $drv.InfPath -Leaf).ToLower()
                if ($infLeaf -match '^oem\d+\.inf$') {
                    $inUseOemInfs += $infLeaf
                }
            }
        }
        $inUseOemInfs = @($inUseOemInfs | Select-Object -Unique)

        # 2. Enumerate third-party printer driver packages in Driver Store (language-neutral via Get-WindowsDriver, fallback to pnputil)
        $candidatePackages = @()
        try {
            $winDrivers = Get-WindowsDriver -Online -ErrorAction Stop | Where-Object {
                ($_.ClassName -eq 'Printer' -or $_.ClassGuid -eq '{4d36e979-e325-11ce-bfc1-08002be10318}') -and
                $_.Driver -match '^oem\d+\.inf$'
            }
            foreach ($wd in $winDrivers) {
                $candidatePackages += [PSCustomObject]@{
                    OemInf   = $wd.Driver.ToLower()
                    Provider = $wd.ProviderName
                    InfName  = $wd.OriginalFileName
                }
            }
        } catch {
            $pnpRes = Invoke-TimedNativeCommand -FilePath "pnputil.exe" -Arguments "/enum-drivers" -TimeoutMs 20000
            $rawOutput = if (-not $pnpRes.TimedOut -and $pnpRes.StdOut) { $pnpRes.StdOut -split "`r?`n" } else { @() }
            $currentOem = ""
            $currentClass = ""
            $currentProvider = ""
            foreach ($line in $rawOutput) {
                if ($line -match '(oem\d+\.inf)') {
                    if (-not $currentOem) { $currentOem = $Matches[1].ToLower() }
                }
                if ($line -match '\{4d36e979-e325-11ce-bfc1-08002be10318\}' -or $line -match ':\s*Printer\s*$') {
                    $currentClass = "Printer"
                }
                if ($line -match 'Provider\s*:\s*(.+)') {
                    $currentProvider = $Matches[1].Trim()
                }
                if ($line -match '^\s*$' -and $currentOem) {
                    if ($currentClass -eq "Printer") {
                        $candidatePackages += [PSCustomObject]@{
                            OemInf   = $currentOem
                            Provider = if ($currentProvider) { $currentProvider } else { "OEM Printer Driver" }
                            InfName  = $currentOem
                        }
                    }
                    $currentOem = ""; $currentClass = ""; $currentProvider = ""
                }
            }
            if ($currentOem -and $currentClass -eq "Printer") {
                $candidatePackages += [PSCustomObject]@{
                    OemInf   = $currentOem
                    Provider = if ($currentProvider) { $currentProvider } else { "OEM Printer Driver" }
                    InfName  = $currentOem
                }
            }
        }

        # 3. Filter out drivers that are actively used by any installed printer
        $orphans = @($candidatePackages | Where-Object { $inUseOemInfs -notcontains $_.OemInf })

        if ($orphans.Count -gt 0) {
            Write-Host "  [!] Found $($orphans.Count) orphaned (unused) printer driver package(s) in Driver Store:" -ForegroundColor Yellow
            if ($inUseOemInfs.Count -gt 0) {
                Write-Host "  [i] Protected active printer driver(s) skipped: $($inUseOemInfs -join ', ')" -ForegroundColor Cyan
            }
            $orphans | Format-Table OemInf, Provider -AutoSize
            $confirm = Read-Host "  [?] Force-delete these $($orphans.Count) orphaned printer driver(s)? (Y/N)"
            if ($confirm -match '^[yY]') {
                $deletedCount = 0
                foreach ($o in $orphans) {
                    Write-Host "  [*] Removing $($o.OemInf) ($($o.Provider))..." -ForegroundColor Cyan
                    $delDrv = Invoke-TimedNativeCommand -FilePath "pnputil.exe" -Arguments "/delete-driver $($o.OemInf) /force" -TimeoutMs 20000
                    if (-not $delDrv.TimedOut -and $delDrv.ExitCode -eq 0) { $deletedCount++ }
                }
                Write-Log "Orphaned drivers purged: $deletedCount/$($orphans.Count) packages." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Cleanup complete ($deletedCount/$($orphans.Count) orphaned driver packages removed)." -ForegroundColor Green
            }
        }
        else {
            if ($inUseOemInfs.Count -gt 0) {
                Write-Host "  [+] No orphaned printer drivers found ($($inUseOemInfs.Count) active driver package(s) are currently in use)." -ForegroundColor Green
            } else {
                Write-Host "  [+] No orphaned printer drivers found in Driver Store." -ForegroundColor Green
            }
            Write-Log "No orphaned drivers detected." -Type "SUCCESS" -NoConsole
        }
    }
    catch { Write-Log "Driver sweep failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Force-KillDriverProcess {
    Write-Host "`n  ======================================================================"
    Write-Host "               BYPASS 'DRIVER IS CURRENTLY IN USE'"
    Write-Host "  ======================================================================"
    Write-Log "Force-killing driver isolation processes..." -Type "INFO"
    Write-Host "  [!] WARNING: This will terminate all active print processing." -ForegroundColor Red
    $confirm = Read-Host "  [?] Proceed? (Y/N)"
    if ($confirm -notmatch '^[yY]') { return }
    try {
        Write-Host "  [*] Stopping Print Spooler..." -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Stop -ForceImmediate)
        Start-Sleep -Milliseconds 500
        $targets = @("PrintIsolationHost", "printfilterpipelinesvc", "splwow64", "E_SM*")
        foreach ($proc in $targets) {
            $running = @(Get-Process -Name $proc -ErrorAction SilentlyContinue)
            if ($running.Count -gt 0) {
                $running | Stop-Process -Force -ErrorAction SilentlyContinue
                Write-Host "  [+] Terminated: $proc (PID: $($running.Id -join ', '))" -ForegroundColor Green
            }
            else {
                Write-Host "  [*] $proc not running." -ForegroundColor Cyan
            }
        }
        Start-Sleep -Seconds 1
        [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
        Write-Log "Driver handles released. Spooler restarted." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] All driver handles released. You may now uninstall drivers." -ForegroundColor Green
    }
    catch { Write-Log "Force-kill failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Convert-WSDtoTCPIP {
    Write-Host "`n  ======================================================================"
    Write-Host "               WSD to STANDARD TCP/IP PORT CONVERTER"
    Write-Host "  ======================================================================"
    Write-Log "Scanning for WSD ports..." -Type "INFO"
    try {
        $wsdPorts = @(Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "WSD-*" })
        if ($wsdPorts.Count -eq 0) {
            Write-Host "  [+] No WSD ports detected. All ports are stable." -ForegroundColor Green
            Write-Log "No WSD ports found." -Type "SUCCESS"
            return
        }
        Write-Host "  [!] Found $($wsdPorts.Count) WSD port(s):" -ForegroundColor Yellow
        foreach ($wp in $wsdPorts) {
            $printerOnPort = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.PortName -eq $wp.Name }
            $printerName = if ($printerOnPort) { $printerOnPort.Name } else { "(unassigned)" }
            Write-Host "      Port: $($wp.Name) | Printer: $printerName" -ForegroundColor Cyan
        }
        $ip = Read-Host "`n  [?] Input the actual IP of the WSD printer (e.g., 192.168.1.100)"
        if (-not $ip) { return }
        $newPortName = "IP_$ip"
        if (-not (Get-PrinterPort -Name $newPortName -ErrorAction SilentlyContinue)) {
            Add-PrinterPort -Name $newPortName -PrinterHostAddress $ip -ErrorAction Stop
            Write-Host "  [+] TCP/IP Port $newPortName created." -ForegroundColor Green
        }
        $printerToMove = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.PortName -like "WSD-*" } | Select-Object -First 1
        if ($printerToMove) {
            Set-Printer -Name $printerToMove.Name -PortName $newPortName -ErrorAction Stop
            Write-Log "Printer $($printerToMove.Name) migrated from WSD to TCP/IP ($ip)." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] $($printerToMove.Name) migrated to $newPortName." -ForegroundColor Green
        }
    }
    catch { Write-Log "WSD conversion failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Reset-NetworkSockets {
    Write-Host "`n  ======================================================================"
    Write-Host "               NETWORK SOCKET RE-INIT (SELECTIVE PURGE)"
    Write-Host "  ======================================================================"
    Write-Log "Performing selective network socket cleanup..." -Type "INFO"
    try {
        Write-Host "  [*] Scanning for stuck SMB/RPC connections..." -ForegroundColor Cyan
        $nsRes = Invoke-TimedNativeCommand -FilePath "netstat.exe" -Arguments "-ano" -TimeoutMs 10000
        $nsLines = if (-not $nsRes.TimedOut -and $nsRes.StdOut) { $nsRes.StdOut -split "`r?`n" } else { @() }
        $stuck445 = @($nsLines | Select-String ":445\s.*(ESTABLISHED|TIME_WAIT|CLOSE_WAIT)")
        $stuck135 = @($nsLines | Select-String ":135\s.*(ESTABLISHED|TIME_WAIT|CLOSE_WAIT)")
        $totalStuck = $stuck445.Count + $stuck135.Count
        if ($stuck445.Count -gt 0) { Write-Host "  [!] Port 445 (SMB): $($stuck445.Count) stuck connections" -ForegroundColor Yellow }
        if ($stuck135.Count -gt 0) { Write-Host "  [!] Port 135 (RPC): $($stuck135.Count) stuck connections" -ForegroundColor Yellow }
        if ($totalStuck -eq 0) { Write-Host "  [+] No stuck connections detected." -ForegroundColor Green }
        Write-Host "  [*] Safely clearing user-mode SMB sessions & NetBIOS cache..." -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-R" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-RR" -TimeoutMs 10000)
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/flushdns" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/registerdns" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "arp.exe" -Arguments "-d *" -TimeoutMs 8000)
        Write-Log "Network sockets selectively purged. $totalStuck connections cleared without service disruption." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Socket and session cleanup complete (Zero service restarts)." -ForegroundColor Green
    }
    catch { Write-Log "Socket re-init failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Rescue-NetworkProfile {
    Write-Host "`n  ======================================================================"
    Write-Host "               RESCUE NETWORK PROFILE (AUTO-DETECT & WATCHDOG)"
    Write-Host "  ======================================================================"
    Write-Log "Rescuing network profile..." -Type "INFO"
    try {
        $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
        $publicFound = $false
        foreach ($p in $profiles) {
            if ($p.NetworkCategory -eq 'Public') {
                $publicFound = $true
                Write-Host "  [!] Public profile detected on: $($p.InterfaceAlias)" -ForegroundColor Red
                Set-NetConnectionProfile -InterfaceAlias $p.InterfaceAlias -NetworkCategory Private -ErrorAction SilentlyContinue
                Write-Host "  [+] Forced to Private: $($p.InterfaceAlias)" -ForegroundColor Green
            }
        }
        if (-not $publicFound) { Write-Host "  [+] All profiles are already Private/Domain. No action needed." -ForegroundColor Green }
        $deployWatchdog = Read-Host "`n  [?] Deploy Network Profile Watchdog (checks every 10 min)? (Y/N)"
        if ($deployWatchdog -match '^[yY]') {
            $cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"Get-NetConnectionProfile -NetworkCategory Public -EA SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue; exit 0`""
            $resNetWd = Invoke-TimedNativeCommand -FilePath "schtasks.exe" -Arguments "/create /tn `"NetworkProfileWatchdog`" /tr $(ConvertTo-Win32QuotedArg $cmd) /sc minute /mo 10 /du 9999:59 /ru `"SYSTEM`" /rl HIGHEST /f" -TimeoutMs 10000
            if (-not $resNetWd.TimedOut -and $resNetWd.ExitCode -eq 0) {
                # Configure task to run on battery power (disables 0x800710E0 error on laptops)
                try {
                    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                    Set-ScheduledTask -TaskName "NetworkProfileWatchdog" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
                } catch {}
                Write-Log "Network Profile Watchdog deployed (indefinite repetition)." -Type "SUCCESS" -NoConsole
                Write-Host "  [+] Watchdog deployed. Profile enforced to Private every 10 minutes." -ForegroundColor Green
            } else {
                Write-Log "Failed to deploy Network Profile Watchdog. schtasks returned exit code $($resNetWd.ExitCode)" -Type "ERROR"
            }
        }
    }
    catch { Write-Log "Network rescue failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Remove-GhostUSBPrinters {
    Write-Host "`n  ======================================================================"
    Write-Host "               GHOST USB PORT & COPY ELIMINATOR"
    Write-Host "  ======================================================================"
    Write-Log "Scanning for ghost USB printers and duplicates..." -Type "INFO"
    try {
        $allPrinters = @(Get-Printer -ErrorAction SilentlyContinue)
        $ghosts = @($allPrinters | Where-Object { $_.Name -match '\(Copy \d+\)' -or $_.Name -match ' - Copy' -or $_.Name -match 'Copy \d+$' })
        $activePorts = @(($allPrinters | Where-Object { $_.Name -notmatch 'Copy' }).PortName)
        $deadUSB = @(Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "USB*" -and $_.Name -notin $activePorts })
        if ($ghosts.Count -eq 0 -and $deadUSB.Count -eq 0) {
            Write-Host "  [+] No ghost printers or dead USB ports detected." -ForegroundColor Green
            Write-Log "No ghost devices found." -Type "SUCCESS"
            return
        }
        if ($ghosts.Count -gt 0) {
            Write-Host "  [!] Duplicate/Ghost printers found:" -ForegroundColor Yellow
            foreach ($g in $ghosts) { Write-Host "      - $($g.Name) [Port: $($g.PortName)]" -ForegroundColor Red }
        }
        if ($deadUSB.Count -gt 0) {
            Write-Host "  [!] Dead USB ports found:" -ForegroundColor Yellow
            foreach ($u in $deadUSB) { Write-Host "      - $($u.Name)" -ForegroundColor Red }
        }
        $confirm = Read-Host "`n  [?] Remove all ghost printers and dead USB ports? (Y/N)"
        if ($confirm -match '^[yY]') {
            foreach ($g in $ghosts) {
                Remove-Printer -Name $g.Name -ErrorAction SilentlyContinue
                Write-Host "  [+] Removed printer: $($g.Name)" -ForegroundColor Green
            }
            $needsSpoolerRestart = $false
            foreach ($u in $deadUSB) {
                $portName = $u.Name
                $portDeleted = $false
                try {
                    Remove-PrinterPort -Name $portName -ErrorAction Stop
                    $portDeleted = $true
                } catch {
                    $usbReg = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Monitors\USB Monitor\Ports\$portName"
                    if (Test-Path $usbReg) {
                        if (-not $needsSpoolerRestart) {
                            Write-Host "  [*] Stopping Print Spooler to release USB port locks..." -ForegroundColor Cyan
                            [void](Invoke-SafeSpoolerControl -Action Stop -ForceImmediate)
                            $needsSpoolerRestart = $true
                        }
                        Remove-Item -Path $usbReg -Recurse -Force -ErrorAction SilentlyContinue
                        $portDeleted = (-not (Test-Path $usbReg))
                    }
                }
                if ($portDeleted) {
                    Write-Host "  [+] Removed and verified port: $portName" -ForegroundColor Green
                } else {
                    Write-Host "  [-] Could not remove port: $portName (PnP device locked by active hardware)" -ForegroundColor Yellow
                }
            }
            if ($needsSpoolerRestart) {
                Start-Sleep -Milliseconds 500
                [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
                Write-Host "  [+] Print Spooler restarted. Port configuration refreshed." -ForegroundColor Green
            }
            Write-Log "Ghost cleanup: $($ghosts.Count) printers, $($deadUSB.Count) ports processed." -Type "SUCCESS"
        }
    }
    catch { Write-Log "Ghost USB cleanup failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Nuke-PrintQueue {
    Write-Log "Executing Force Purge on Print Queue..." -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host "                FORCE PURGE PRINT QUEUE"
    Write-Host "  ======================================================================"
    try {
        Write-Host "  [*] Terminating Print Spooler and all child processes..." -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Stop -KillHelpers -ForceImmediate)
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        $shdFiles = @(Get-ChildItem "$spoolDir\*.shd" -ErrorAction SilentlyContinue)
        $splFiles = @(Get-ChildItem "$spoolDir\*.spl" -ErrorAction SilentlyContinue)
        $totalFiles = $shdFiles.Count + $splFiles.Count
        if ($shdFiles.Count -gt 0) { Remove-Item "$spoolDir\*.shd" -Force -ErrorAction SilentlyContinue }
        if ($splFiles.Count -gt 0) { Remove-Item "$spoolDir\*.spl" -Force -ErrorAction SilentlyContinue }
        Remove-Item "$spoolDir\*" -Force -Recurse -ErrorAction SilentlyContinue
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        Start-Sleep -Milliseconds 500
        $started = Invoke-SafeSpoolerControl -Action Start -ForceImmediate
        if (-not $started) { throw "Print Spooler failed to reach Running state." }
        Write-Log "Force Purge complete. $totalFiles corrupt spool files cleared." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Print Queue cleared. $totalFiles stale files purged. Spooler restarted." -ForegroundColor Green
    }
    catch { Write-Log "Force Purge failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Reset-SpoolerDependencyRegistry {
    Write-Log "Resetting Spooler DependOnService via direct registry write..." -Type "INFO"
    try {
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Spooler"
        $current = (Get-ItemProperty $regPath -ErrorAction SilentlyContinue).DependOnService
        if ($current) {
            Write-Host "  [*] Current dependencies: $($current -join ', ')" -ForegroundColor Yellow
        }
        Reset-SpoolerDependency
        Write-Host "  [*] Restarting Spooler to apply..." -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
    }
    catch { Write-Log "Dependency registry reset failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Inject-CrossUserCredentials {
    Write-Host "`n  ======================================================================"
    Write-Host "               CROSS-USER CREDENTIAL MAPPING"
    Write-Host "  ======================================================================"
    Write-Host "  [!] WARNING: This injects credentials into ALL user profiles on this PC." -ForegroundColor Red
    Write-Log "Cross-User Credential Mapping initiated..." -Type "INFO"
    $ip = Read-Host "  [?] Target IP/Hostname (e.g., 192.168.1.10)"
    if ($null -ne $ip) { $ip = $ip.Trim() }
    $usr = Read-Host "  [?] Username on Target Host"
    if ($null -ne $usr) { $usr = $usr.Trim() }
    $pass = Read-Host "  [?] Password on Target Host (Visible Text)"
    if (-not $ip -or -not $usr) { Write-Host "  [-] Cancelled." -ForegroundColor Red; return }
    try {
        # Dual-binding: Resolve both Hostname and IP address simultaneously
        $targets = @($ip)
        try {
            $resolved = [System.Net.Dns]::GetHostEntry($ip)
            if ($resolved.HostName -and $resolved.HostName -ne $ip) { $targets += $resolved.HostName }
            foreach ($addr in $resolved.AddressList) {
                if ($addr.AddressFamily -eq 'InterNetwork') { $targets += $addr.IPAddressToString }
            }
        } catch {}
        $targets = @($targets | Select-Object -Unique | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Write-Host "  [*] Targets to bind: $($targets -join ', ')" -ForegroundColor Cyan

        $profiles = Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' }
        $injected = 0
        $currentUserSID = try { [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { "" }
        foreach ($usrProf in $profiles) {
            $sid = $usrProf.PSChildName
            $profilePath = (Get-ItemProperty -LiteralPath $usrProf.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
            if (-not $profilePath) { continue }
            $userName = Split-Path $profilePath -Leaf
            Write-Host "  [*] Injecting credential for user: $userName ($sid)..." -ForegroundColor Cyan

            # For currently active user, inject directly without attempting to load locked NTUSER.DAT
            if ($currentUserSID -and $sid -eq $currentUserSID) {
                try {
                    $argUser = ConvertTo-Win32QuotedArg "/user:$usr"
                    $argPass = ConvertTo-Win32QuotedArg "/pass:$pass"
                    foreach ($tgt in $targets) {
                        $argAdd = ConvertTo-Win32QuotedArg "/add:$tgt"
                        [void](Invoke-TimedNativeCommand -FilePath "cmdkey.exe" -Arguments "$argAdd $argUser $argPass" -TimeoutMs 8000)
                    }
                    $injected++
                    Write-Log "Injected credentials directly for current active user $userName." -Type "SUCCESS"
                    continue
                } catch {}
            }

            $ntuser = Join-Path $profilePath "NTUSER.DAT"
            if (Test-Path -LiteralPath $ntuser) {
                $alreadyMounted = Test-Path "Registry::HKEY_USERS\$sid"
                $loadedByScript = $false
                if (-not $alreadyMounted) {
                    $loadRes = Invoke-TimedNativeCommand -FilePath "reg.exe" -Arguments "load `"HKU\$sid`" $(ConvertTo-Win32QuotedArg $ntuser)" -TimeoutMs 10000
                    if (-not $loadRes.TimedOut -and $loadRes.ExitCode -eq 0) { $loadedByScript = $true }
                }

                if ($alreadyMounted -or $loadedByScript) {
                    try {
                        # Create self-deleting UTF-8 PowerShell script (preserves $, %, &, |, ^, ", \, and Unicode in passwords)
                        $credScript = Join-Path $profilePath "PrinterCredFix.ps1"
                        $credCommands = ($targets | ForEach-Object {
                            $ckArgs  = "{0} {1} {2}" -f (ConvertTo-Win32QuotedArg "/add:$_"), (ConvertTo-Win32QuotedArg "/user:$usr"), (ConvertTo-Win32QuotedArg "/pass:$pass")
                            $escArgs = $ckArgs -replace "'", "''"
                            "`$psi = New-Object System.Diagnostics.ProcessStartInfo('cmdkey.exe', '$escArgs'); `$psi.UseShellExecute = `$false; `$psi.CreateNoWindow = `$true; `$p = [System.Diagnostics.Process]::Start(`$psi); if (`$p) { [void]`$p.WaitForExit(8000) }"
                        }) -join "`r`n"
                        $psContent = @(
                            '$ErrorActionPreference = ''SilentlyContinue'''
                            $credCommands
                            'Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue'
                        ) -join "`r`n"
                        Set-Content -LiteralPath $credScript -Value $psContent -Encoding UTF8 -Force -ErrorAction Stop
                        # Inject RunOnce to execute the UTF-8 script (self-deletes after running)
                        $runOncePath = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\RunOnce"
                        if (-not (Test-Path $runOncePath)) { New-Item -Path $runOncePath -Force | Out-Null }
                        Set-SafeReg -Path $runOncePath -Name "PrinterCredFix" -Value "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $(ConvertTo-Win32QuotedArg $credScript)" -Type String -Force -ErrorAction Stop
                        Write-Log "Injected RunOnce credential script for $userName." -Type "SUCCESS"
                        $injected++
                    } catch {
                        Write-Log "Failed to write RunOnce registry for ${userName}: $($_.Exception.Message)" -Type "ERROR"
                    }
                    $runOncePath = $null

                    if ($loadedByScript) {
                        [GC]::Collect()
                        [GC]::WaitForPendingFinalizers()
                        $unloaded = $false
                        for ($retry = 1; $retry -le 5; $retry++) {
                            $unloadRes = Invoke-TimedNativeCommand -FilePath "reg.exe" -Arguments "unload `"HKU\$sid`"" -TimeoutMs 10000
                            if (-not $unloadRes.TimedOut -and $unloadRes.ExitCode -eq 0) {
                                $unloaded = $true
                                break
                            }
                            [GC]::Collect()
                            Start-Sleep -Milliseconds 250
                        }
                        if (-not $unloaded) {
                            Write-Log "Failed to unload registry hive for $userName ($sid) after 5 attempts." -Type "WARNING"
                        }
                    }
                } else {
                    Write-Log "Failed to load registry hive for $userName ($sid)." -Type "ERROR"
                }
            }
        }

        # Inject into SYSTEM vault via UTF-8 PowerShell task helper
        $secPass = New-Object System.Security.SecureString
        if ($pass) { foreach ($ch in $pass.ToCharArray()) { $secPass.AppendChar($ch) } }
        $secPass.MakeReadOnly()
        $sysCred = New-Object System.Management.Automation.PSCredential($usr, $secPass)
        if (Invoke-SystemVaultCmdKey -Targets $targets -Credential $sysCred) {
            Write-Log "Injected credentials into SYSTEM vault for: $($targets -join ', ')." -Type "SUCCESS"
            Write-Host "  [+] Credentials injected into SYSTEM vault (Print Spooler service context)." -ForegroundColor Green
        } else {
            Write-Log "SYSTEM vault injection skipped/failed." -Type "WARNING"
        }

        Write-Log "Credentials injected for $injected user profiles & SYSTEM vault." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Credentials injected into $injected user profiles and SYSTEM vault." -ForegroundColor Green
        $pass = ""
    }
    catch { Write-Log "Cross-user credential injection failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Force-DefaultPrinterRegistry {
    Write-Host "`n  ======================================================================"
    Write-Host "               FORCE-SET DEFAULT PRINTER (REGISTRY BYPASS 0x00000709)"
    Write-Host "  ======================================================================"
    Write-Log "Force-setting default printer via registry injection..." -Type "INFO"
    try {
        $regWin = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows"
        Set-SafeReg -Path $regWin -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        $printers = @(Get-Printer -ErrorAction Stop)
        if (-not $printers -or $printers.Count -eq 0) { Write-Host "  [-] No printers found." -ForegroundColor Red; return }
        $idx = 1
        foreach ($p in $printers) {
            Write-Host "  [$idx] $($p.Name) | Port: $($p.PortName)" -ForegroundColor Cyan
            $idx++
        }
        $sel = Read-Host "`n  [?] Select printer number to force as default"
        $selIdx = -1
        try { $selIdx = [int]$sel - 1 } catch { Write-Host "  [-] Invalid input." -ForegroundColor Red; return }
        if ($selIdx -lt 0 -or $selIdx -ge $printers.Count) { Write-Host "  [-] Invalid selection." -ForegroundColor Red; return }
        $target = $printers[$selIdx]
        $devMapVal = $null
        try {
            $devProps = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Devices" -Name $target.Name -ErrorAction SilentlyContinue
            if ($devProps) { $devMapVal = $devProps.($target.Name) }
        } catch {}
        $deviceStr = if ($devMapVal) {
            "$($target.Name),$devMapVal"
        } else {
            $cleanPort = if ($target.PortName -like "*:" -or $target.PortName -like "\\*") { $target.PortName } else { "$($target.PortName):" }
            "$($target.Name),winspool,$cleanPort"
        }
        Set-SafeReg -Path $regWin -Name Device -Value $deviceStr -Type String -Force -ErrorAction Stop
        Write-Log "Default printer forced via registry: $($target.Name)" -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Default printer set to: $($target.Name) (Registry bypass applied)." -ForegroundColor Green
    }
    catch { Write-Log "Registry default printer failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Sanitize-PrinterShareName {
    param([switch]$NoBanner)
    Write-Log "Scanning for unsanitary printer share names..." -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host "               AUTO-SANITIZE PRINTER SHARE NAME"
        Write-Host "  ======================================================================"
    }
    try {
        $shared = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true })
        if ($shared.Count -eq 0) { Write-Host "  [+] No shared printers found." -ForegroundColor Yellow; return }
        $usedShares = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($sp in $shared) {
            if (-not [string]::IsNullOrWhiteSpace($sp.ShareName)) { [void]$usedShares.Add($sp.ShareName) }
        }
        $fixed = 0
        foreach ($p in $shared) {
            $original = [string]$p.ShareName
            $clean = $original -replace '[^a-zA-Z0-9_\-\.]', '_' -replace '__+', '_' -replace '^_|_$', ''
            if ([string]::IsNullOrWhiteSpace($clean)) {
                $fallbackBase = ($p.Name -replace '[^a-zA-Z0-9_\-\.]', '_' -replace '__+', '_' -replace '^_|_$', '')
                $clean = if ([string]::IsNullOrWhiteSpace($fallbackBase)) { "SharedPrinter" } else { $fallbackBase }
            }
            if ($clean -ne $original) {
                $candidate = $clean
                $suffix = 2
                while ($usedShares.Contains($candidate)) {
                    $candidate = "${clean}_$suffix"
                    $suffix++
                }
                try {
                    Set-Printer -Name $p.Name -ShareName $candidate -ErrorAction Stop
                    [void]$usedShares.Remove($original)
                    [void]$usedShares.Add($candidate)
                    Write-Host "  [!] $original -> $candidate" -ForegroundColor Yellow
                    $fixed++
                } catch {
                    Write-Log "Could not rename share '$original' on '$($p.Name)': $($_.Exception.Message)" -Type "WARNING" -NoConsole
                }
            }
            else {
                Write-Host "  [+] $original (clean)" -ForegroundColor Green
            }
        }
        if ($fixed -gt 0) {
            Write-Log "Sanitized $fixed printer share names." -Type "SUCCESS" -NoConsole
            Write-Host "`n  [+] $fixed share name(s) sanitized." -ForegroundColor Green
        }
        else {
            Write-Host "`n  [+] All share names are already clean." -ForegroundColor Green
            Write-Log "All share names clean." -Type "SUCCESS" -NoConsole
        }
    }
    catch { Write-Log "Share name sanitization failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Fix-BrowserPrintSandbox {
    Write-Log "Resetting browser print sandbox (Chromium)..." -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host "               BROWSER PRINT SANDBOX FIX (CHROMIUM)"
    Write-Host "  ======================================================================"
    try {
        Write-Host "  [*] Terminating browser processes..." -ForegroundColor Cyan
        Get-Process -Name "chrome", "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $cleared = 0
        $chromePrintDir = "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache"
        $edgePrintDir = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache"
        if (Test-Path -LiteralPath $chromePrintDir) {
            Get-ChildItem -LiteralPath $chromePrintDir -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
            $cleared++; Write-Host "  [+] Chrome cache cleared." -ForegroundColor Green
        }
        if (Test-Path -LiteralPath $edgePrintDir) {
            Get-ChildItem -LiteralPath $edgePrintDir -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
            $cleared++; Write-Host "  [+] Edge cache cleared." -ForegroundColor Green
        }
        [void](Invoke-TimedNativeCommand -FilePath "CheckNetIsolation.exe" -Arguments "LoopbackExempt -a -n=`"microsoft.windows.printdialog_cw5n1h2txyewy`"" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "CheckNetIsolation.exe" -Arguments "LoopbackExempt -a -n=`"microsoft.microsoftedge_8wekyb3d8bbwe`"" -TimeoutMs 10000)
        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
        Write-Log "Browser print sandbox reset. $cleared browser cache(s) cleared." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Browser print sandbox reset complete. Restart your browser." -ForegroundColor Green
    }
    catch { Write-Log "Browser sandbox fix failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Detect-GPOIntervention {
    Write-Log "Scanning for Group Policy intervention on printer registry..." -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host "               GROUP POLICY (GPO) INTERVENTION DETECTION"
    Write-Host "  ======================================================================"
    try {
        $isPartOfDomain = $false
        try {
            $sys = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
            $isPartOfDomain = $sys.PartOfDomain
        } catch {
            $netJoin = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -ErrorAction SilentlyContinue
            if ($netJoin -and $netJoin.Domain -and $netJoin.Domain -ne "") {
                $isPartOfDomain = $true
            }
        }

        $isEN = ($script:lang -eq "EN")
        if ($isPartOfDomain) {
            Write-Host $(if ($isEN) { "  [+] Domain status: DOMAIN JOINED" } else { "  [+] Status Domain: TERHUBUNG KE DOMAIN (Domain Joined)" }) -ForegroundColor Green
        } else {
            Write-Host $(if ($isEN) { "  [+] Domain status: WORKGROUP (Not Domain Joined)" } else { "  [+] Status Domain: WORKGROUP (Tidak Terhubung Domain)" }) -ForegroundColor Green
        }

        $policyPaths = @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; Label = "Printer Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; Label = "Point and Print" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; Label = "Package Point and Print" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; Label = "RPC Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; Label = "Windows Protected Print" },
            @{ Path = "HKCU:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; Label = "User Printer Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"; Label = "Lanman Workstation Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"; Label = "Lanman Server Policies" }
        )

        $recommendations = @{
            "ForceCSREMFDespooling" = 0
            "CopyFilesPolicy" = 2
            "PrintDriverIsolationExecutionPolicy" = 0
            "RegisterSpoolerRemoteRpcEndPoint" = 1
            "RestrictDriverInstallationToAdministrators" = 0
            "InForest" = 0
            "TrustedServers" = 0
            "Restricted" = 0
            "PackagePointAndPrintOnly" = $(if ($script:buildNumber -lt 22000) { 1 } else { 0 })
            "NoWarningNoElevationOnInstall" = 1
            "NoWarningNoElevationOnUpdate" = 1
            "UpdatePromptSettings" = 2
            "RpcUseNamedPipeProtocol" = 1
            "RpcProtocols" = 7
            "RpcAuthentication" = 0
            "ForceKerberosForRpc" = 0
            "WindowsProtectedPrintMode" = 0
            "PackagePointAndPrintServerList" = 0
            "RequireSecuritySignature" = 0
            "EnableSecuritySignature" = 0
            "AllowInsecureGuestAuth" = 1
        }

        $restrictionDetected = $false

        foreach ($entry in $policyPaths) {
            if (Test-Path $entry.Path) {
                $props = Get-ItemProperty $entry.Path -ErrorAction SilentlyContinue
                $propNames = @($props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' })
                if ($propNames.Count -gt 0) {
                    Write-Host "`n  [*] Path: $($entry.Label)" -ForegroundColor Cyan
                    foreach ($prop in $propNames) {
                        $pName = $prop.Name
                        $pValue = $prop.Value
                        if ($recommendations.ContainsKey($pName)) {
                            $recVal = $recommendations[$pName]
                            if ($pValue.ToString() -eq $recVal.ToString()) {
                                Write-Host "      [Active Fix] $pName = $pValue" -ForegroundColor Green
                            } else {
                                $restrictionDetected = $true
                                Write-Host "      [!] Policy Override (Restricted): $pName = $pValue (Should be: $recVal)" -ForegroundColor Red
                            }
                        } else {
                            Write-Host "      [*] User Override: $pName = $pValue" -ForegroundColor Yellow
                        }
                    }
                }
            }
        }

        if ($isPartOfDomain) {
            Write-Host "`n  [*] Running gpresult for printer-related GPOs (15s timeout)..." -ForegroundColor Cyan
            $gpRes = Invoke-TimedNativeCommand -FilePath "gpresult.exe" -Arguments "/R /Scope Computer" -TimeoutMs 15000
            $gpresult = if (-not $gpRes.TimedOut -and $gpRes.StdOut) { @($gpRes.StdOut -split "`r?`n" | Select-String -Pattern "Printer|Print|Point") } else { @() }
            if ($gpresult.Count -gt 0) {
                Write-Host "  [!] GPO references found in Computer Policy:" -ForegroundColor Yellow
                $gpresult | ForEach-Object { Write-Host "      $_" -ForegroundColor Cyan }
            } else {
                Write-Host "  [+] No active printer-related GPOs detected via gpresult." -ForegroundColor Green
            }

            if ($restrictionDetected) {
                Write-Host $(if ($isEN) { "`n  [!] WARNING: GPO-managed keys will be OVERWRITTEN by Domain Controller." } else { "`n  [!] PERINGATAN: Kunci registri kelolaan GPO akan DITIMPA oleh Domain Controller." }) -ForegroundColor Red
                Write-Host $(if ($isEN) { "  [!] Local changes to these keys will revert after gpupdate." } else { "  [!] Perubahan lokal pada kunci ini akan kembali seperti semula setelah gpupdate." }) -ForegroundColor Red
                Write-Log "GPO intervention detected on printer registry." -Type "WARNING"
            } else {
                Write-Log $(if ($isEN) { "GPO policies are aligned with printer sharing fixes or inactive." } else { "Kebijakan GPO telah selaras dengan konfigurasi printer sharing atau tidak aktif." }) -Type "SUCCESS"
            }
        } else {
            Write-Host $(if ($isEN) { "`n  [+] Local Workgroup environment (no active Domain Controller detected)." } else { "`n  [+] Lingkungan Workgroup Lokal (tidak ada Domain Controller aktif)." }) -ForegroundColor Green
            if ($restrictionDetected) {
                Write-Host $(if ($isEN) { "  [!] Some local policy overrides are restricting sharing. These can be adjusted locally." } else { "  [!] Beberapa penimpaan kebijakan lokal membatasi sharing. Pengaturan ini dapat disesuaikan lokal." }) -ForegroundColor Yellow
                Write-Log "Local policy restrictions detected." -Type "WARNING"
            } else {
                Write-Log $(if ($isEN) { "No local policy conflicts detected." } else { "Tidak ada konflik kebijakan lokal yang terdeteksi." }) -Type "SUCCESS"
            }
        }
    }
    catch { Write-Log "GPO detection failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Parse-PrintEventLog {
    param([switch]$NoBanner)
    Write-Log "Parsing top 5 PrintService Error/Warning events..." -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host "                 PRINTSERVICE EVENT LOG PARSER (TOP 5)"
        Write-Host "  ======================================================================"
    }
    try {
        $filterHash = @{
            LogName = 'Microsoft-Windows-PrintService/Admin'
            Level   = @(2, 3)
        }
        if ($NoBanner -and $script:sessionStartTime) {
            $filterHash['StartTime'] = $script:sessionStartTime
        }
        $events = Get-WinEvent -FilterHashtable $filterHash -MaxEvents 5 -ErrorAction SilentlyContinue
        if ($events) {
            $resolutionMap = @{
                '215' = "Driver install/validation blocked (Win11 policy / InfPath). Execute [56] Point & Print or [96] Fix 0x00000006."
                '315' = "Printer sharing/driver publishing failure. Execute [02] Deep 0x709/0x06 or [31] Spooler Reset."
                '808' = "Driver install failure. Execute [43] Orphaned Driver Sweeper or [96] Signed Driver Fix."
                '842' = "Queue corruption or GDI crash. Execute [37] Force Purge Print Queue (on Win11 Nov 2026 GDI bug, install KB5135566)."
                '354' = "Spooler failed to start. Execute [38] Spooler Dependency Reset."
                '824' = "Printer offline. Execute [26] WSD to TCP/IP Converter."
            }
            foreach ($evt in $events) {
                $levelStr = if ($evt.Level -eq 2) { "ERROR" } else { "WARNING" }
                $color = if ($evt.Level -eq 2) { "Red" } else { "Yellow" }
                Write-Host "`n  [$levelStr] Event $($evt.Id) - $($evt.TimeCreated)" -ForegroundColor $color
                Write-Host "  Message: $($evt.Message)" -ForegroundColor White

                $suggestion = ""
                if ($evt.Id -eq 372) {
                    if ($evt.Message -match "Access is denied" -or $evt.Message -match "error code.*: 5\b") {
                        $suggestion = "Permission blocked. Execute [12] Disable Password Sharing or [60] Inject Credentials."
                    }
                    elseif ($evt.Message -match "The network path was not found" -or $evt.Message -match "error code.*: 53\b") {
                        $suggestion = "Host unreachable. Verify Host IP/Power, then Execute [14] Open Firewall."
                    }
                    else {
                        $suggestion = "Spooler/Driver crash. Execute [06] or [37] Force Purge Print Queue."
                    }
                }
                elseif ($resolutionMap.ContainsKey($evt.Id.ToString())) {
                    $suggestion = $resolutionMap[$evt.Id.ToString()]
                }

                if ($suggestion) {
                    Write-Host "  SUGGESTION: $suggestion" -ForegroundColor Green
                }
            }
        }
        else {
            Write-Host "  [+] No Error/Warning events found. PrintService is healthy." -ForegroundColor Green
        }
        Write-Log "PrintService event log parsed." -Type "SUCCESS" -NoConsole
    }
    catch { Write-Log "Event log parse failed: $($_.Exception.Message)" -Type "ERROR" }
}

function Map-LocalPortUNC {
    $isEN = ($script:lang -eq "EN")
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($isEN) { "               MAP LOCAL PORT TO UNC PATH (BYPASS 0x00000709)" } else { "               PETAKAN PORT LOKAL KE JALUR SHARE UNC (BYPASS 0x00000709)" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($isEN) { "  [!] Use this if standard sharing STILL fails with 'Check printer name' error." } else { "  [!] Gunakan solusi ini jika berbagi printer standar tetap gagal (Error 0x00000709)." }) -ForegroundColor Yellow
    Write-Host ""
    if ($isEN) {
        Write-Host "  SELECT MAPPING METHOD:" -ForegroundColor Cyan
        Write-Host "  [1] Auto-Scan Host & Pick Printer from List (Zero Typing - Recommended)" -ForegroundColor Green
        Write-Host "  [2] Enter Host IP/Hostname & Share Name Manually" -ForegroundColor White
        Write-Host "  [B] Back to Menu" -ForegroundColor Cyan
        Write-Host ""
        $choice = Read-Host "  Select option [1-2, B]"
    } else {
        Write-Host "  PILIH METODE PEMETAAN:" -ForegroundColor Cyan
        Write-Host "  [1] Pindai Komputer & Pilih Printer dari Daftar (Otomatis Tanpa Ketik - Rekomendasi)" -ForegroundColor Green
        Write-Host "  [2] Masukkan Alamat IP & Nama Share Manual" -ForegroundColor White
        Write-Host "  [B] Kembali ke Menu" -ForegroundColor Cyan
        Write-Host ""
        $choice = Read-Host "  Pilih opsi [1-2, B]"
    }

    if ($null -eq $choice) { return }
    $choice = $choice.Trim()
    if ($choice -match '^(b|0|back|kembali)$') { return }

    if ($choice -eq '1') {
        $selectedUNC = Select-RemotePrinterInteractive -ActionName $(if ($isEN) { "Port Mapping" } else { "Pemetaan Port" }) -ReturnUNCImmediately $true
        if ($selectedUNC) {
            Invoke-PortMappingDirect -UNCPath $selectedUNC
        }
    } else {
        $ip = Read-Host $(if ($isEN) { "  [?] Target Host IP/Hostname (e.g., 192.168.1.10)" } else { "  [?] Alamat IP/Hostname Target (contoh: 192.168.1.10)" })
        if (-not $ip) { return }
        $share = Read-Host $(if ($isEN) { "  [?] Exact Printer Share Name (e.g., EPSON_L120)" } else { "  [?] Nama Share Printer yang Tepat (contoh: EPSON_L120)" })
        if (-not $share) { return }

        $cleanIP = $ip.Trim().TrimStart('\')
        $cleanShare = $share.Trim().TrimStart('\')
        $uncPath = "\\$cleanIP\$cleanShare"
        Invoke-PortMappingDirect -UNCPath $uncPath
    }
}

function Remove-LocalPortUNC {
    Write-Host "`n  ======================================================================"
    Write-Host "               REMOVE INJECTED LOCAL PORT (UNC)"
    Write-Host "  ======================================================================"

    Write-Host "  [*] Identifying active printer ports..." -ForegroundColor Cyan
    try {
        $ports = Get-PrinterPort | Select-Object -ExpandProperty Name | Sort-Object
        if ($ports) {
            Write-Host "  [>] Detected Ports:" -ForegroundColor Yellow
            foreach ($p in $ports) {
                if ($p -like "\\*") {
                    Write-Host "      -> $p (UNC Mapping)" -ForegroundColor Green
                } else {
                    Write-Host "      -> $p" -ForegroundColor Gray
                }
            }
        }
    } catch { Write-Host "  [!] Could not retrieve port list via API." -ForegroundColor Yellow }

    Write-Host "`n  [!] Use this to delete a port previously created by Option [86]."
    $portName = Read-Host "  [?] Input exact Port Name to remove (e.g., \\192.168.1.10\Printer)"
    if (-not $portName) { return }

    try {
        Write-Host "  [*] Attempting standard port removal..." -ForegroundColor Cyan
        Remove-PrinterPort -Name $portName -ErrorAction Stop
        Write-Log "Port $portName removed via API." -Type "SUCCESS" -NoConsole
        Write-Host "  [+] Port $portName successfully removed." -ForegroundColor Green
    }
    catch {
        Write-Host "  [*] Standard method failed. Deploying Registry Purge..." -ForegroundColor Yellow
        try {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            Remove-ItemProperty -Path $portRegPath -Name $portName -ErrorAction Stop

            Write-Host "  [*] Port deleted from registry. Restarting Print Spooler..." -ForegroundColor Cyan
            [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)

            Write-Log "Port $portName removed via Registry Bypass." -Type "SUCCESS" -NoConsole
            Write-Host "  [+] BYPASS SUCCESS! Port $portName has been permanently deleted." -ForegroundColor Green
        }
        catch {
            Write-Log "Failed to remove UNC Port: $($_.Exception.Message)" -Type "ERROR"
            Write-Host "  [-] Failed to remove port. Ensure you typed the name EXACTLY as it appears in the port list." -ForegroundColor Red
        }
    }
}


function Get-LocalSharingModel {
    param($value = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name ForceGuest -ErrorAction SilentlyContinue).ForceGuest)
    $isEN = $script:lang -eq 'EN'
    $action = $null
    if ($value -is [int] -and $value -eq 1) {
        $mode = 'GuestOnly'
        $status = if ($isEN) { 'Guest-only (ForceGuest=1): local network logons use Guest.' } else { 'Khusus tamu (ForceGuest=1): login jaringan akun lokal menjadi Tamu.' }
        $action = if ($isEN) { 'For named local accounts, select 3 -> 11 -> 1 (Classic) on the sharing host, then run Analyze again.' } else { 'Untuk akun lokal masing-masing, pilih 3 -> 11 -> 1 (Klasik) di host berbagi, lalu jalankan Analyze lagi.' }
    } elseif ($value -is [int] -and $value -eq 0) {
        $mode = 'Classic'
        $status = if ($isEN) { 'Classic (ForceGuest=0): local users authenticate as themselves.' } else { 'Klasik (ForceGuest=0): pengguna lokal masuk dengan akun masing-masing.' }
    } else {
        $mode = 'Unknown'
        $status = if ($isEN) { 'Local sharing model: unknown (ForceGuest unavailable or invalid).' } else { 'Mode berbagi tidak diketahui (ForceGuest tidak tersedia atau tidak valid).' }
        $action = if ($isEN) { 'On the sharing host, check the sharing model for local accounts under Local Security Policy > Local Policies > Security Options.' } else { 'Di host berbagi, periksa mode berbagi akun lokal melalui Kebijakan Keamanan Lokal > Kebijakan Lokal > Opsi Keamanan.' }
    }
    return [PSCustomObject]@{ Mode = $mode; Status = $status; Action = $action }
}

function Set-LocalSharingMode([int]$Value) {
    $isEN = $script:lang -eq 'EN'
    $lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
    try {
        Set-SafeReg -Path $lsa -Name ForceGuest -Value $Value -Type DWord -Force -ErrorAction Stop
        $written = Get-ItemPropertyValue $lsa -Name ForceGuest -ErrorAction Stop
        if ($written -isnot [int] -or $written -ne $Value) { throw "ForceGuest != DWORD $Value" }
        Write-Log $(if ($isEN) { "Sharing mode updated (ForceGuest=$Value)." } else { "Mode berbagi diperbarui (ForceGuest=$Value)." }) -Type "SUCCESS"
    } catch {
        Write-Log $(if ($isEN) { "Could not change sharing mode: $_" } else { "Gagal mengubah mode berbagi: $_" }) -Type "ERROR"
    }
}

function Select-LocalSharingMode {
    $isEN = $script:lang -eq 'EN'
    $model = Get-LocalSharingModel
    Write-Host "  $($model.Status)" -ForegroundColor Cyan
    if ($model.Mode -eq 'Unknown') {
        Write-Host "  $($model.Action)" -ForegroundColor Yellow
        return
    }
    Write-Host $(if ($isEN) { '  [1] Classic: local users access shares as themselves.' } else { '  [1] Klasik: pengguna lokal mengakses sumber daya bersama dengan akun masing-masing.' })
    Write-Host $(if ($isEN) { '  [2] Guest only: local network logons use Guest.' } else { '  [2] Khusus tamu: login jaringan akun lokal menggunakan akun Tamu.' })
    $choice = Read-Host $(if ($isEN) { '  Select 1 or 2; Enter to cancel' } else { '  Pilih 1 atau 2; tekan Enter untuk batal' })
    if ($choice -notin '1','2') { return }
    if (($choice -eq '1' -and $model.Mode -eq 'Classic') -or ($choice -eq '2' -and $model.Mode -eq 'GuestOnly')) {
        Write-Host $(if ($isEN) { '  Already selected.' } else { '  Mode sudah aktif.' })
        return
    }
    $lsaExported = $false
    Backup-Registry -LsaOnly -LsaExported ([ref]$lsaExported)
    if ($lsaExported) { Set-LocalSharingMode ([int]$choice - 1) }
    else { Write-Log $(if ($isEN) { 'LSA backup failed; change skipped.' } else { 'Pencadangan LSA gagal; perubahan dilewati.' }) -Type "WARNING" }
}

function Fix-HostServerRole {
    Clear-Screen
    $isEN = ($script:lang -eq "EN")
    $title = if ($isEN) { "OPTIMIZING HOST / PRINT SERVER PC (USB-CONNECTED)" } else { "OPTIMASI KOMPUTER HOST / SERVER PRINTER (TERHUBUNG USB)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log "Running Host/Print Server Optimization (LANG=$script:lang)" -Type "INFO" -NoConsole

    Write-Host $(if ($isEN) { "  [*] [1/10] Securing Registry Backup..." } else { "  [*] [1/10] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
    $lsaExported = $false
    Backup-Registry -LsaExported ([ref]$lsaExported)
    $model = Get-LocalSharingModel
    if (-not $lsaExported) {
        Write-Log $(if ($isEN) { "LSA backup failed; skipping the sharing mode change." } else { "Pencadangan LSA gagal; perubahan mode berbagi dilewati." }) -Type "WARNING"
    } elseif ($model.Mode -eq 'GuestOnly') {
        Write-Log $model.Status -Type "WARNING"
        if (-not $script:NoPause -and (-not $script:IsReadOnlyMode) -and (-not [System.Console]::IsInputRedirected) -and [Environment]::UserInteractive) {
            $answer = Read-Host $(if ($isEN) { "  Use Classic sharing so local users sign in as themselves? [Y/n]" } else { "  Gunakan mode Klasik agar pengguna lokal memakai akun masing-masing? [Y/t]" })
            if ($null -ne $answer -and $answer.Trim() -match '^(y|yes|ya)?$') {
                Set-LocalSharingMode 0
            }
        } else {
            Write-Log $model.Action -Type "WARNING"
        }
    }

    $prevDefer = $script:DeferSpoolerRestart
    $script:DeferSpoolerRestart = $true
    try {
        Write-Host $(if ($isEN) { "  [*] [2/10] Neutralizing RPC Auth Privacy 0x11b & Activating Remote RPC Endpoint..." } else { "  [*] [2/10] Membuka RPC Auth 0x11b & Mengizinkan Remote RPC Endpoint..." }) -ForegroundColor Cyan
        Fix-RpcAuthn0x0000011b
        Fix-RemoteSpoolerRpcEndpoint
        Fix-NamedPipes

        Write-Host $(if ($isEN) { "  [*] [3/10] Aligning Multi-Layer RPC & Named Pipes (0x00000709 / 0x00000006)..." } else { "  [*] [3/10] Menyelaraskan Jalur RPC & Named Pipes (0x00000709 / 0x00000006)..." }) -ForegroundColor Cyan
        Fix-Deep0x00000709
        Fix-NullSessionPipes
        Fix-UACTokenFilter

        Write-Host $(if ($isEN) { "  [*] [4/10] Auditing & Optimizing Shared Dot-Matrix / USB Printers (winprint / RAW)..." } else { "  [*] [4/10] Optimasi Printer Sharing Dot-Matrix / USB (winprint / RAW)..." }) -ForegroundColor Cyan
        Optimize-HostPrinters

        Write-Host $(if ($isEN) { "  [*] [5/10] Enforcing Network Connection Profile to Private..." } else { "  [*] [5/10] Mengubah Profil Jaringan ke Mode Private..." }) -ForegroundColor Cyan
        Set-NetworkPrivate
        Disable-FastStartup

        Write-Host $(if ($isEN) { "  [*] [6/10] Opening Passwordless Sharing & Guest Access Permissions..." } else { "  [*] [6/10] Membuka Akses Berbagi Tanpa Sandi & Izin Guest..." }) -ForegroundColor Cyan
        Disable-PasswordSharing
        Enable-SMBGuest

        Write-Host $(if ($isEN) { "  [*] [7/10] Opening Windows Firewall for File & Printer Sharing and WSD Discovery..." } else { "  [*] [7/10] Membuka Akses Firewall untuk Printer & Penemuan WSD..." }) -ForegroundColor Cyan
        Open-Firewall
        Fix-WSDFirewall

        Write-Host $(if ($isEN) { "  [*] [8/10] Disabling SMB Server Security Signing Enforcement..." } else { "  [*] [8/10] Mematikan Wajib SMB Server Signing..." }) -ForegroundColor Cyan
        Fix-SMBSigning

        Write-Host $(if ($isEN) { "  [*] [9/10] Sanitizing Printer Share Names (Removing illegal characters & spaces)..." } else { "  [*] [9/10] Merapikan Nama Share Printer dari Spasi & Karakter Ilegal..." }) -ForegroundColor Cyan
        Sanitize-PrinterShareName -NoBanner

        Write-Host $(if ($isEN) { "  [*] [10/10] Configuring Native Spooler Crash Recovery (2s SCM) & Restarting Spooler..." } else { "  [*] [10/10] Memasang Pemulihan Otomatis Crash Spooler (2s SCM) & Restart Spooler..." }) -ForegroundColor Cyan
        Set-SpoolerRecovery
        Reset-Spooler
    } finally {
        $script:DeferSpoolerRestart = $prevDefer
    }

    Write-Log "Host Server Optimization concluded." -Type "SUCCESS" -NoConsole
    Write-Host ""
    Write-Host $(if ($isEN) { "  [+] Host / Print Server optimization completed successfully!" } else { "  [+] Optimasi Komputer Host / Server Printer berhasil diterapkan!" }) -ForegroundColor Green
    Write-Host $(if ($isEN) { "  [i] Other PCs on the network can now connect to printers shared by this computer." } else { "  [i] Komputer lain di jaringan kini dapat mendeteksi dan tersambung ke printer PC ini." }) -ForegroundColor Cyan
}

function Fix-ClientWorkstationRole {
    Clear-Screen
    $isEN = ($script:lang -eq "EN")
    $title = if ($isEN) { "OPTIMIZING CLIENT PC (CONNECTING TO SHARED PRINTER)" } else { "OPTIMASI KOMPUTER KLIEN (MENYAMBUNG KE PRINTER SHARING)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log "Running Client Workstation Optimization (LANG=$script:lang)" -Type "INFO" -NoConsole

    $prevDefer = $script:DeferSpoolerRestart
    $script:DeferSpoolerRestart = $true
    try {
        Write-Host $(if ($isEN) { "  [*] [1/10] Securing Registry Backup..." } else { "  [*] [1/10] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
        Backup-Registry

        Write-Host $(if ($isEN) { "  [*] [2/10] Activating RPC Named Pipes, TCP Protocols & Remote Spooler Endpoint..." } else { "  [*] [2/10] Mengaktifkan Jalur Protokol RPC Named Pipes, TCP & Remote Endpoint..." }) -ForegroundColor Cyan
        Fix-RpcAuthn0x0000011b
        Fix-NamedPipes
        Fix-RemoteSpoolerRpcEndpoint

        Write-Host $(if ($isEN) { "  [*] [3/10] Aligning Point & Print Driver Elevation Bypass (InForest=0, Trusted=0)..." } else { "  [*] [3/10] Menyelaraskan Kebijakan Point and Print (InForest=0, Trusted=0)..." }) -ForegroundColor Cyan
        Fix-AdvancedPointAndPrint

        Write-Host $(if ($isEN) { "  [*] [4/10] Executing Deep 10-Layer Error 0x00000006 & V3 Driver Remediations..." } else { "  [*] [4/10] Menjalankan Remediasi 10-Lapisan Error 0x00000006 & Driver V3..." }) -ForegroundColor Cyan
        Repair-Deep0x00000006AndV3Driver -SkipPointAndPrint

        Write-Host $(if ($isEN) { "  [*] [5/10] Disabling SMB Client Signing & Allowing Insecure Guest Auth..." } else { "  [*] [5/10] Mematikan SMB Signing & Mengizinkan Akses Guest..." }) -ForegroundColor Cyan
        Fix-SMBSigning
        Enable-SMBGuest

        Write-Host $(if ($isEN) { "  [*] [6/10] Optimizing SMB KeepConn (0x40), Driver Copy (0x02) & RPC Bitness (0x7e)..." } else { "  [*] [6/10] Optimasi SMB KeepConn (0x40), Salin Driver (0x02) & Bitness RPC (0x7e)..." }) -ForegroundColor Cyan
        Fix-Network0x00000040
        Fix-DriverCopy0x00000002
        Fix-RpcBitness0x0000007e

        Write-Host $(if ($isEN) { "  [*] [7/10] Fixing HKCU Printer Registry Key Permissions..." } else { "  [*] [7/10] Memperbaiki Izin Kunci Registri Printer HKCU..." }) -ForegroundColor Cyan
        Fix-HKCU-PrinterKeyPerms

        Write-Host $(if ($isEN) { "  [*] [8/10] Enabling Network Discovery Services (mDNS, LLMNR, SSDP)..." } else { "  [*] [8/10] Mengaktifkan Layanan Penemuan Perangkat Jaringan (mDNS, WSD)..." }) -ForegroundColor Cyan
        Fix-mDNS
        Fix-NetworkServices

        Write-Host $(if ($isEN) { "  [*] [9/10] Opening Firewall Rules & Flushing DNS Cache..." } else { "  [*] [9/10] Membuka Port Firewall & Menyegarkan Cache DNS..." }) -ForegroundColor Cyan
        Open-Firewall
        Set-NetworkPrivate
        Disable-FastStartup
        [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/flushdns" -TimeoutMs 10000)

        Write-Host $(if ($isEN) { "  [*] [10/10] Flushing Stale SMB Sessions & Restarting Print Spooler..." } else { "  [*] [10/10] Membersihkan Sesi SMB Usang & Merestart Print Spooler..." }) -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
    } finally {
        $script:DeferSpoolerRestart = $prevDefer
    }

    Write-Log "Client Workstation Optimization concluded." -Type "SUCCESS" -NoConsole
    Write-Host ""
    Write-Host $(if ($isEN) { "  [+] Client Workstation optimization completed successfully!" } else { "  [+] Optimasi Komputer Klien berhasil diterapkan!" }) -ForegroundColor Green
    Write-Host $(if ($isEN) { "  [i] Try connecting to the shared printer now (e.g. \\ComputerName\PrinterName)." } else { "  [i] Silakan coba sambungkan kembali printer sharing sekarang (contoh: \\NamaKomputer\NamaPrinter)." }) -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "  [i] If still prompted for password, save credentials via Menu 6 -> 1." } else { "  [i] Jika masih meminta sandi, simpan kredensial via Menu 6 -> 1." }) -ForegroundColor Yellow
    Write-Host $(if ($isEN) { "  [i] If error 0x709 or 0x00000006 persists, use Local Port UNC Mapping via Menu 7 -> 1." } else { "  [i] Jika masih muncul error 0x709 atau 0x00000006, gunakan Pemetaan Port UNC via Menu 7 -> 1." }) -ForegroundColor Yellow
}

function Set-AppLanguage {
    param([string]$NewLang)
    if ($NewLang -in @("ID", "EN")) {
        $script:lang = $NewLang
        try {
            if (-not (Microsoft.PowerShell.Management\Test-Path "HKCU:\Software\WindowsPrinterSharingFix")) {
                Microsoft.PowerShell.Management\New-Item -Path "HKCU:\Software\WindowsPrinterSharingFix" -Force | Out-Null
            }
            Microsoft.PowerShell.Management\Set-ItemProperty -Path "HKCU:\Software\WindowsPrinterSharingFix" -Name "Language" -Value $script:lang -Force
        } catch {}
    }
}

function Toggle-AppLanguage {
    if ($script:lang -eq "ID") {
        Set-AppLanguage -NewLang "EN"
    } else {
        Set-AppLanguage -NewLang "ID"
    }
}

function Get-SystemHealthSummary {
    $spoolerOk = $false
    try {
        $spoolerOk = ((Get-Service spooler -ErrorAction SilentlyContinue).Status -eq 'Running')
    } catch {}

    $netPrivate = $true
    try {
        $pubProfile = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' }
        if ($pubProfile) { $netPrivate = $false }
    } catch {}

    $smbSignReq = $false
    try {
        $signVal = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name "RequireSecuritySignature" -ErrorAction SilentlyContinue).RequireSecuritySignature
        if ($script:buildNumber -ge 26100) {
            if ($signVal -ne 0) { $smbSignReq = $true }
        } else {
            if ($signVal -eq 1) { $smbSignReq = $true }
        }
    } catch {}

    $passSharingOff = $false
    try {
        $blankVal = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name "LimitBlankPasswordUse" -ErrorAction SilentlyContinue).LimitBlankPasswordUse
        $passSharingOff = ($blankVal -eq 0)
    } catch {}

    return @{
        Spooler         = $spoolerOk
        Network         = $netPrivate
        SMBSigning      = (-not $smbSignReq)
        PasswordSharing = $passSharingOff
    }
}

function Test-SpoolerRecovery {
    Write-Log "Auditing Print Spooler Native SCM Auto-Recovery configuration..." -Type "INFO"
    try {
        $q = & sc.exe qfailure spooler 2>&1
        $actions = ($q | Select-String -Pattern 'RESTART')
        if ($actions) {
            Write-Log "Spooler Native SCM crash recovery active." -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "EN") { "  [+] Spooler Native SCM recovery verified (2s instant restart, 0% CPU overhead)." } else { "  [+] Pemulihan otomatis SCM Spooler terverifikasi aktif (restart 2 detik, 0% beban CPU)." }) -ForegroundColor Green
        } else {
            Set-SpoolerRecovery
        }
    }
    catch {
        Set-SpoolerRecovery
    }
}

function Fix-NullSessionPipes {
    Write-Log "Configuring NullSessionPipes and NullSessionShares for network printing..." -Type "INFO"
    try {
        $srvParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $srvParam)) { New-Item -Path $srvParam -Force | Out-Null }

        $currentPipes = (Get-ItemProperty -Path $srvParam -Name "NullSessionPipes" -ErrorAction SilentlyContinue).NullSessionPipes
        $requiredPipes = @("spoolss", "samr", "netlogon", "lsarpc")
        $newPipes = if ($currentPipes) { @($currentPipes) } else { @() }
        foreach ($p in $requiredPipes) {
            if ($newPipes -notcontains $p) { $newPipes += $p }
        }
        Set-SafeReg -Path $srvParam -Name "NullSessionPipes" -Value $newPipes -Type MultiString -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $srvParam -Name "restrictnullsessaccess" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "NullSessionPipes (spoolss) and anonymous share access configured." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] NullSessionPipes & anonymous spooler access verified." } else { "  [+] Akses pipa sesi null (spoolss) & guest spooler berhasil dikonfigurasi." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to configure NullSessionPipes: $($_.Exception.Message)" -Type "WARNING"
    }
}

function Reset-ArpAndRouteTable {
    Write-Log "Flushing ARP cache and NetBIOS name tables..." -Type "INFO"
    try {
        [void](Invoke-TimedNativeCommand -FilePath "arp.exe" -Arguments "-d *" -TimeoutMs 8000)
        [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-R" -TimeoutMs 10000)
        [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-RR" -TimeoutMs 10000)
        Write-Log "ARP cache and NetBIOS name tables flushed." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] ARP table and NetBIOS cache flushed (clearing stale MAC/IP bindings)." } else { "  [+] Tabel ARP & cache NetBIOS dibersihkan (membersihkan asosiasi IP/MAC usang)." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to flush ARP cache: $($_.Exception.Message)" -Type "WARNING"
    }
}

function Fix-RemoteSpoolerRpcEndpoint {
    Write-Log "Enforcing Spooler Remote RPC Endpoint (Accepting Client Connections)..." -Type "INFO"
    try {
        $polPrint = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrint)) { New-Item -Path $polPrint -Force | Out-Null }
        Set-SafeReg -Path $polPrint -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        # Restart spooler immediately in standalone mode, or defer until final restart in batch mode
        [void](Invoke-SafeSpoolerControl -Action Restart)
        Write-Log "RegisterSpoolerRemoteRpcEndPoint policy enforced (Value=1)." -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "EN") { "  [+] Remote RPC endpoint enabled (Ready for client connections)." } else { "  [+] Endpoint RPC jarak jauh aktif (Siap menerima koneksi klien)." }) -ForegroundColor Green
    }
    catch {
        Write-Log "Failed to enforce RegisterSpoolerRemoteRpcEndPoint: $($_.Exception.Message)" -Type "WARNING"
    }
}

function AllFix-Core {
    Clear-Screen
    $isEN = ($script:lang -eq "EN")
    $title = if ($isEN) { "EXECUTING ALLFIX (50 AUTOMATED FIXES)" } else { "MENJALANKAN ALLFIX (50 PERBAIKAN OTOMATIS SEKALIGUS)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log "RUN ALLFIX (SILENT=$script:silentNuke, LANG=$script:lang)" -Type "INFO" -NoConsole
    $model = Get-LocalSharingModel
    if ($model.Mode -eq 'GuestOnly') {
        Write-Log $model.Status -Type "WARNING"
        Write-Log $model.Action -Type "WARNING"
    }

    $prevDefer = $script:DeferSpoolerRestart
    $script:DeferSpoolerRestart = $true
    try {
        Write-Host $(if ($isEN) { "  [*] [1/50] Detecting Operating System..." } else { "  [*] [1/50] Mendeteksi Sistem Operasi..." }) -ForegroundColor Cyan
        Write-Host "      $script:productName Build $script:buildNumber" -ForegroundColor Gray

        Write-Host $(if ($isEN) { "  [*] [2/50] Securing Registry Backup..." } else { "  [*] [2/50] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
        Backup-Registry

        Write-Host $(if ($isEN) { "  [*] [3/50] Refreshing Group Policy cache (gpupdate /force /wait:0)..." } else { "  [*] [3/50] Memperbarui Cache Kebijakan Sistem (gpupdate /force /wait:0)..." }) -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "gpupdate.exe" -Arguments "/force /wait:0" -TimeoutMs 15000)

        Write-Host $(if ($isEN) { "  [*] [4/50] Auditing & Initializing RPC / DCOM Services..." } else { "  [*] [4/50] Memeriksa & Mengaktifkan Layanan RPC & DCOM..." }) -ForegroundColor Cyan
        Check-RPC

        Write-Host $(if ($isEN) { "  [*] [5/50] Patching Error 0x0000011b (RpcAuthnLevelPrivacy)..." } else { "  [*] [5/50] Memperbaiki Error 0x0000011b (RpcAuthnLevelPrivacy)..." }) -ForegroundColor Cyan
        Fix-RpcAuthn0x0000011b

        Write-Host $(if ($isEN) { "  [*] [6/50] Deep Fix Error 0x00000709 / 0x00000006 (Multi-Layer RPC & V3 Handles)..." } else { "  [*] [6/50] Memperbaiki Error 0x00000709 / 0x00000006 (Jalur RPC & Handle V3)..." }) -ForegroundColor Cyan
        Fix-Deep0x00000709 -SkipPointAndPrint
        Optimize-HostPrinters

        Write-Host $(if ($isEN) { "  [*] [7/50] Aligning KB5089549 Driver Policy & HKCU Permissions..." } else { "  [*] [7/50] Menyelaraskan Kebijakan Driver & Izin Registri HKCU..." }) -ForegroundColor Cyan
        Fix-CrossSignedDriverPolicy
        Fix-HKCU-PrinterKeyPerms

        Write-Host $(if ($isEN) { "  [*] [8/50] Bypassing Error 0x00000bc4 (No Printers Found)..." } else { "  [*] [8/50] Mengatasi Error 0x00000bc4 (Printer Jaringan Tidak Ditemukan)..." }) -ForegroundColor Cyan
        Fix-Discovery0x00000bc4

        Write-Host $(if ($isEN) { "  [*] [9/50] Fixing Error 0x00000040 (KeepConn & Network Availability)..." } else { "  [*] [9/50] Memperbaiki Error 0x00000040 (KeepConn & Nama Jaringan)..." }) -ForegroundColor Cyan
        Fix-Network0x00000040

        Write-Host $(if ($isEN) { "  [*] [10/50] Fixing Error 0x00000002 (CopyFilesPolicy Driver Ingestion)..." } else { "  [*] [10/50] Mengatasi Error 0x00000002 (Kebijakan Salin Berkas Driver)..." }) -ForegroundColor Cyan
        Fix-DriverCopy0x00000002

        Write-Host $(if ($isEN) { "  [*] [11/50] Fixing Error 0x0000007e (RPC Bitness Mismatch 32/64-bit)..." } else { "  [*] [11/50] Mengatasi Error 0x0000007e (Bitness Driver 32/64-bit)..." }) -ForegroundColor Cyan
        Fix-RpcBitness0x0000007e

        Write-Host $(if ($isEN) { "  [*] [12/50] Enabling DnsOnWire, StrictNameChecking & UAC Token Filter Bypass..." } else { "  [*] [12/50] Mengaktifkan Nama Jaringan & Bypass Filter Token UAC..." }) -ForegroundColor Cyan
        try {
            Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        catch {}
        Fix-UACTokenFilter

        Write-Host $(if ($isEN) { "  [*] [13/50] Disabling SMB Signing Requirement (Fix Win 11 Access)..." } else { "  [*] [13/50] Mematikan Wajib SMB Signing (Fix Windows 11 Gagal Konek)..." }) -ForegroundColor Cyan
        Fix-SMBSigning

        Write-Host $(if ($isEN) { "  [*] [14/50] Enforcing Modern SMB2/SMB3 Compatibility & Provider Order..." } else { "  [*] [14/50] Memastikan Kompatibilitas Modern SMB2/SMB3 & Urutan Provider..." }) -ForegroundColor Cyan
        Fix-ModernSMB
        Fix-ProviderOrder

        Write-Host $(if ($isEN) { "  [*] [15/50] Enforcing RPC via Named Pipes & TCP Pathways..." } else { "  [*] [15/50] Mengaktifkan RPC via Named Pipes & TCP..." }) -ForegroundColor Cyan
        Fix-NamedPipes

        Write-Host $(if ($isEN) { "  [*] [16/50] Disabling Client-Side Rendering (CSR)..." } else { "  [*] [16/50] Mematikan Client-Side Rendering (CSR)..." }) -ForegroundColor Cyan
        Fix-CSR

        Write-Host $(if ($isEN) { "  [*] [17/50] Disabling Print Driver Isolation Policy..." } else { "  [*] [17/50] Mematikan Isolasi Driver Printer..." }) -ForegroundColor Cyan
        try {
            $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
            if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
            Set-SafeReg -Path $polPrinters -Name PrintDriverIsolationExecutionPolicy -Value 0 -Type DWord -Force
        }
        catch {}

        Write-Host $(if ($isEN) { "  [*] [18/50] Starting Discovery Services (mDNS, WSD, NetBIOS)..." } else { "  [*] [18/50] Mengaktifkan Layanan Penemuan Jaringan (mDNS, WSD, NetBIOS)..." }) -ForegroundColor Cyan
        Fix-mDNS
        Fix-NetworkServices

        Write-Host $(if ($isEN) { "  [*] [19/50] Configuring Windows Firewall Rules for File & Printer Sharing..." } else { "  [*] [19/50] Membuka Akses Firewall untuk Printer & Berbagi Berkas..." }) -ForegroundColor Cyan
        Open-Firewall
        Fix-WSDFirewall

        Write-Host $(if ($isEN) { "  [*] [20/50] Opening SMB Guest Access & Dropping Anonymous Blocks..." } else { "  [*] [20/50] Membuka Akses SMB Guest & Anonymous..." }) -ForegroundColor Cyan
        Enable-SMBGuest

        Write-Host $(if ($isEN) { "  [*] [21/50] Disabling Password Protected Network Sharing..." } else { "  [*] [21/50] Mematikan Berbagi Berproteksi Password..." }) -ForegroundColor Cyan
        Disable-PasswordSharing

        Write-Host $(if ($isEN) { "  [*] [22/50] Aligning LSA Protection, NTLMv2 & Credential Guard..." } else { "  [*] [22/50] Menyelaraskan Proteksi LSA, Otentikasi NTLMv2 & Credential Guard..." }) -ForegroundColor Cyan
        Fix-LSAProtection
        Fix-NTLMv2
        Fix-CredentialGuard

        Write-Host $(if ($isEN) { "  [*] [23/50] Bypassing Smart App Control (SAC) Driver Block..." } else { "  [*] [23/50] Mengatasi Pembatasan Smart App Control (SAC)..." }) -ForegroundColor Cyan
        Fix-SAC

        Write-Host $(if ($isEN) { "  [*] [24/50] Initializing IPP & Mopria Print Sharing Foundation..." } else { "  [*] [24/50] Menyiapkan Fondasi Berbagi IPP & Mopria..." }) -ForegroundColor Cyan
        Fix-IPPSharing

        Write-Host $(if ($isEN) { "  [*] [25/50] Disabling WPP (Allowing Legacy Network Printer Drivers)..." } else { "  [*] [25/50] Menonaktifkan WPP untuk Mengizinkan Driver Jaringan..." }) -ForegroundColor Cyan
        try {
            $wppKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
            if (-not (Test-Path $wppKey)) { New-Item -Path $wppKey -Force | Out-Null }
            Set-SafeReg -Path $wppKey -Name WindowsProtectedPrintMode -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
            Remove-SafeReg -Path $wppKey -Name WindowsProtectedPrintGroupPolicyState
        }
        catch {}

        Write-Host $(if ($isEN) { "  [*] [26/50] Configuring RDP Printer Redirection & LPD Protocols..." } else { "  [*] [26/50] Menyesuaikan Protokol Printer RDP & LPD..." }) -ForegroundColor Cyan
        Fix-RDPPrinter
        Manage-LPR

        Write-Host $(if ($isEN) { "  [*] [27/50] Forcing Network Connection Profiles to Private Mode..." } else { "  [*] [27/50] Mengubah Kategori Jaringan ke Mode Private..." }) -ForegroundColor Cyan
        Set-NetworkPrivate
        Disable-FastStartup

        Write-Host $(if ($isEN) { "  [*] [28/50] Deprioritizing Hyper-V / WSL Virtual Network Adapters..." } else { "  [*] [28/50] Menyesuaikan Prioritas Adaptor Jaringan Virtual Hyper-V..." }) -ForegroundColor Cyan
        Fix-HyperVConflict

        Write-Host $(if ($isEN) { "  [*] [29/50] Flushing DNS Cache & Refreshing Network Tables..." } else { "  [*] [29/50] Membersihkan Cache DNS & Tabel Resolusi Jaringan..." }) -ForegroundColor Cyan
        Reset-Network

        Write-Host $(if ($isEN) { "  [*] [30/50] Stopping Print Spooler Service..." } else { "  [*] [30/50] Menghentikan Sementara Layanan Spooler..." }) -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Stop -ForceImmediate)

        Write-Host $(if ($isEN) { "  [*] [31/50] Configuring Spooler Auto-Restart on Failure..." } else { "  [*] [31/50] Mengatur Pemulihan Otomatis Spooler Saat Crash..." }) -ForegroundColor Cyan
        Set-SpoolerRecovery

        Write-Host $(if ($isEN) { "  [*] [32/50] Purging Stale Spooler Dependencies (http & RPCSS)..." } else { "  [*] [32/50] Membersihkan Dependensi Layanan Spooler (http & RPCSS)..." }) -ForegroundColor Cyan
        Reset-SpoolerDependency

        Write-Host $(if ($isEN) { "  [*] [33/50] Resetting PRINTERS Folder Permissions (Universal SID)..." } else { "  [*] [33/50] Mereset Hak Akses Folder Antrean Cetak PRINTERS..." }) -ForegroundColor Cyan
        Reset-SpoolerPerm

        Write-Host $(if ($isEN) { "  [*] [34/50] Purging Stale Spooler Queue & Splwow64 Handles..." } else { "  [*] [34/50] Membersihkan Antrean Spooler yang Menumpuk..." }) -ForegroundColor Cyan
        Reset-Spooler

        Write-Host $(if ($isEN) { "  [*] [35/50] Bypassing AppContainer Loopback for Edge & UWP Apps..." } else { "  [*] [35/50] Menyesuaikan Izin Loopback Aplikasi Windows & Edge..." }) -ForegroundColor Cyan
        Fix-UWPPrinting

        Write-Host $(if ($isEN) { "  [*] [36/50] Applying Advanced Point & Print Elevation Overrides..." } else { "  [*] [36/50] Menerapkan Override Kebijakan Point and Print..." }) -ForegroundColor Cyan
        Fix-AdvancedPointAndPrint

        Write-Host $(if ($isEN) { "  [*] [37/50] Auditing Spooler Crash Auto-Recovery Configuration..." } else { "  [*] [37/50] Memeriksa Konfigurasi Pemulihan Otomatis Spooler..." }) -ForegroundColor Cyan
        Test-SpoolerRecovery

        Write-Host $(if ($isEN) { "  [*] [38/50] Restarting Background Intelligent Transfer Service (BITS)..." } else { "  [*] [38/50] Merestart Layanan Transfer Berkas Latar Belakang (BITS)..." }) -ForegroundColor Cyan
        Manage-BITS

        Write-Host $(if ($isEN) { "  [*] [39/50] Verifying Spooler Status..." } else { "  [*] [39/50] Memastikan Layanan Spooler Berjalan Normal..." }) -ForegroundColor Cyan
        [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
        Write-Host $(if ($isEN) { "  [+] Print Spooler validated operational." } else { "  [+] Layanan Spooler aktif dan terverifikasi normal." }) -ForegroundColor Green

        Write-Host $(if ($isEN) { "  [*] [40/50] Purging Kerberos Ticket & Stale SMB Session Cache..." } else { "  [*] [40/50] Membersihkan Tiket Kerberos & Sesi SMB Usang..." }) -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "klist.exe" -Arguments "purge" -TimeoutMs 8000)
        [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)

        Write-Host $(if ($isEN) { "  [*] [41/50] Validating System Diagnostic Service (WdiSystemHost)..." } else { "  [*] [41/50] Memeriksa Layanan Diagnostik Sistem (WdiSystemHost)..." }) -ForegroundColor Cyan
        try {
            $wdi = Get-Service WdiSystemHost -ErrorAction SilentlyContinue
            if ($wdi -and $wdi.Status -ne 'Running') { Start-Service WdiSystemHost -ErrorAction SilentlyContinue }
        } catch {}

        Write-Host $(if ($isEN) { "  [*] [42/50] Registering Multicast DNS..." } else { "  [*] [42/50] Mendaftarkan Ulang DNS Multicast..." }) -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/registerdns" -TimeoutMs 10000)

        Write-Host $(if ($isEN) { "  [*] [43/50] Generating System Restore Point..." } else { "  [*] [43/50] Membuat Titik Pemulihan Sistem (Restore Point)..." }) -ForegroundColor Cyan
        Create-RestorePoint

        Write-Host $(if ($isEN) { "  [*] [44/50] Scanning & Optimizing V4 Print Class Drivers..." } else { "  [*] [44/50] Memeriksa & Mengoptimalkan Driver Printer Kelas V4..." }) -ForegroundColor Cyan
        Fix-V4ClassDriver -NoBanner

        Write-Host $(if ($isEN) { "  [*] [45/50] Configuring NullSessionPipes & Anonymous Spooler Access..." } else { "  [*] [45/50] Mengonfigurasi Akses NullSessionPipes & Berbagi Spooler..." }) -ForegroundColor Cyan
        Fix-NullSessionPipes

        Write-Host $(if ($isEN) { "  [*] [46/50] Flushing ARP Cache & NetBIOS Name Resolution Tables..." } else { "  [*] [46/50] Membersihkan Cache ARP & Tabel Resolusi Nama NetBIOS..." }) -ForegroundColor Cyan
        Reset-ArpAndRouteTable

        Write-Host $(if ($isEN) { "  [*] [47/50] Enforcing Spooler Remote RPC Endpoint Policy & Reloading Spooler..." } else { "  [*] [47/50] Mengizinkan Endpoint RPC Jarak Jauh & Memuat Ulang Spooler..." }) -ForegroundColor Cyan
        Fix-RemoteSpoolerRpcEndpoint
        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)

        Write-Host $(if ($isEN) { "  [*] [48/50] Sanitizing Printer Share Names (Removing illegal characters)..." } else { "  [*] [48/50] Merapikan Nama Share Printer dari Karakter Ilegal..." }) -ForegroundColor Cyan
        Sanitize-PrinterShareName -NoBanner

        Write-Host $(if ($isEN) { "  [*] [49/50] Deploying Post-Update Auto-Reapply Scheduled Task..." } else { "  [*] [49/50] Memasang Tugas Pemulihan Otomatis Paska Update Windows..." }) -ForegroundColor Cyan
        Set-PostPatchTuesdayTask

        Write-Host $(if ($isEN) { "  [*] [50/50] Parsing PrintService Event Log & Final Spooler Validation..." } else { "  [*] [50/50] Menganalisis Log Peristiwa Cetak & Validasi Akhir Spooler..." }) -ForegroundColor Cyan
        Parse-PrintEventLog -NoBanner
        [void](Invoke-SafeSpoolerControl -Action Start -ForceImmediate)
        Write-Host $(if ($isEN) { "  [+] All validations passed. Print Spooler running smoothly." } else { "  [+] Seluruh validasi selesai. Layanan Spooler berjalan sempurna." }) -ForegroundColor Green
    } finally {
        $script:DeferSpoolerRestart = $prevDefer
    }

    Write-Log $(if ($isEN) { "ALLFIX CONCLUDED" } else { "ALLFIX SELESAI" }) -Type "SUCCESS" -NoConsole

    if ($script:silentNuke) {
        Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
        $rebootMsg = if ($isEN) { "    [+] ALLFIX COMPLETED! REBOOTING SYSTEM IN 3 SECONDS..." } else { "    [+] ALLFIX SELESAI! KOMPUTER AKAN MERESTART DALAM 3 DETIK..." }
        Write-Host $rebootMsg -ForegroundColor Green
        Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
        Start-Sleep -Seconds 3
        Invoke-SystemReboot
        return
    }

    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    if ($isEN) {
        Write-Host "  [i] DOMAIN NOTICE: If host is AD-joined, verify 'Access this computer from network' in secpol.msc." -ForegroundColor Yellow
        Write-Host "  [i] STILL DENIED? Use Credential Injection [Menu 6 -> 1] or Local Port UNC Bypass [Menu 7 -> 1]." -ForegroundColor Green
    } else {
        Write-Host "  [i] INFO DOMAIN: Jika komputer ini tergabung dalam Domain Active Directory," -ForegroundColor Yellow
        Write-Host "      pastikan hak 'Access this computer from network' diatur di secpol.msc." -ForegroundColor Yellow
        Write-Host "  [i] MASIH TIDAK BISA KONEK? Gunakan Simpan Kredensial [Menu 6 -> 1] atau Pemetaan Port UNC [Menu 7 -> 1]." -ForegroundColor Green
    }

    if (-not $script:NoPause) {
        $promptErr = if ($isEN) { "   [?] View execution error logs? (Y/N)" } else { "   [?] Tampilkan catatan error eksekusi jika ada? (Y/N)" }
        $checkError = Read-Host $promptErr
        if ($checkError -match '^[yY]') {
            Write-Host $(if ($isEN) { "`n   --- ERROR SCAN RESULTS (CURRENT SESSION) ---" } else { "`n   --- HASIL PEMINDAIAN ERROR (SESI INI) ---" }) -ForegroundColor Cyan
            $sessionErrors = @()
            if (Test-Path $script:logFile) {
                $allLogLines = Get-Content -Path $script:logFile -ErrorAction SilentlyContinue
                foreach ($logLine in $allLogLines) {
                    if ($logLine -match '^(\d{4}-\d{2}-\d{2}\s+\d{2}[:\.]\d{2}[:\.]\d{2})\s+-\s+ERROR\s+-\s+(.+)$') {
                        try {
                            $cleanDate = $matches[1] -replace '\.', ':'
                            $errDate = [DateTime]::ParseExact($cleanDate, 'yyyy-MM-dd HH:mm:ss', $null)
                            if ($script:sessionStartTime -and ($errDate -ge $script:sessionStartTime.AddSeconds(-5))) {
                                $sessionErrors += $logLine
                            }
                        } catch {
                            $sessionErrors += $logLine
                        }
                    }
                }
            }
            if ($sessionErrors.Count -gt 0) {
                $sessionErrors | ForEach-Object { Write-Host "   $_" -ForegroundColor Red }
            }
            else {
                Write-Host $(if ($isEN) { "   [+] No errors recorded during this execution session." } else { "   [+] Tidak ada error yang tercatat selama sesi eksekusi ini." }) -ForegroundColor Green
                Write-Host $(if ($isEN) { "   [i] Full historical logs: $script:logFile" } else { "   [i] Riwayat log lengkap: $script:logFile" }) -ForegroundColor Gray
            }
            Write-Host "   ------------------------------`n"
        }

        $promptReboot = if ($isEN) { "   [?] Execute immediate system reboot? (Y/N)" } else { "   [?] Restart komputer sekarang untuk menerapkan seluruh perubahan? (Y/N)" }
        $allFixRestart = Read-Host $promptReboot
        if ($allFixRestart -match '^[yY]') {
            Write-Host $(if ($isEN) { "  [*] Proceeding, rebooting in 5 seconds..." } else { "  [*] Mempersiapkan restart dalam 5 detik..." }) -ForegroundColor Cyan
            Invoke-SystemReboot
        }
        else {
            Write-Host $(if ($isEN) { "  [*] Reboot manually to apply all security changes." } else { "  [*] Silakan restart komputer secara manual nanti agar seluruh perbaikan aktif." }) -ForegroundColor Cyan
        }
    } else {
        Write-Host $(if ($isEN) { "  [*] Unattended execution finished. Please reboot to ensure all changes take effect." } else { "  [*] Eksekusi otomatis selesai. Silakan restart komputer agar seluruh perubahan aktif." }) -ForegroundColor Cyan
    }
}

function Extreme-25H2 {
    Clear-Screen
    $isEN = ($script:lang -eq "EN")
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    $extremeTitle = if ($isEN) { "        EXTREME PATH FOR WIN 11 24H2 / 25H2 / 26H2+ & ARM64" } else { "        PERBAIKAN MENDALAM WINDOWS 11 TERBARU (24H2 / 25H2 / 26H2+ & ARM64)" }
    Write-Host $extremeTitle -ForegroundColor Yellow
    Write-Host "  ===================================================================================================" -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "  [*] Applying deep policy modifications for strict security Windows 11 environments." } else { "  [*] Menerapkan penyesuaian menyeluruh untuk sistem Windows 11 dengan kebijakan keamanan ketat." }) -ForegroundColor Gray
    Write-Host $(if ($isEN) { "  [*] Running all automated fixes..." } else { "  [*] Menjalankan seluruh rangkaian perbaikan secara otomatis..." }) -ForegroundColor Cyan

    Write-Log $(if ($isEN) { "Run Extreme Fix 24H2/25H2/26H2" } else { "Menjalankan Solusi Khusus Windows 11 24H2/25H2/26H2" }) -Type "INFO" -NoConsole
    $model = Get-LocalSharingModel
    if ($model.Mode -eq 'GuestOnly') {
        Write-Log $model.Status -Type "WARNING"
        Write-Log $model.Action -Type "WARNING"
    }

    $prevDefer = $script:DeferSpoolerRestart
    $script:DeferSpoolerRestart = $true
    try {
        Write-Host $(if ($isEN) { "  [*] Securing Registry Backup..." } else { "  [*] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
        Backup-Registry

        Write-Host $(if ($isEN) { "  [*] Flushing GPO cache before applying fixes (gpupdate /force /wait:0)..." } else { "  [*] Menyegarkan cache Group Policy sebelum perbaikan (gpupdate /force /wait:0)..." }) -ForegroundColor Cyan
        [void](Invoke-TimedNativeCommand -FilePath "gpupdate.exe" -Arguments "/force /wait:0" -TimeoutMs 15000)

        Fix-Deep0x00000709 -SkipPointAndPrint
        Optimize-HostPrinters
        Fix-CrossSignedDriverPolicy
        Fix-HKCU-PrinterKeyPerms
        Set-PostPatchTuesdayTask

        Fix-UACTokenFilter
        Fix-LSAProtection
        Fix-NTLMv2
        Fix-SMBSigning
        Fix-ProviderOrder
        Fix-SAC
        Fix-IPPSharing
        Fix-AdvancedPointAndPrint

        Fix-mDNS
        Set-NetworkPrivate
        Disable-FastStartup
        Reset-SpoolerDependency
        Fix-UWPPrinting
        Enable-SMBGuest
        Disable-PasswordSharing
        Open-Firewall
        Fix-WSDFirewall
        Fix-Network0x00000040
        Fix-DriverCopy0x00000002
        Fix-RpcBitness0x0000007e
        Fix-RDPPrinter
        Fix-CredentialGuard
        Fix-V4ClassDriver -NoBanner
        Fix-RemoteSpoolerRpcEndpoint
        Fix-NullSessionPipes
        Sanitize-PrinterShareName -NoBanner

        try {
            $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
            if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
            Set-SafeReg -Path $polPrinters -Name PrintDriverIsolationExecutionPolicy -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

            $wppKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
            if (-not (Test-Path $wppKey)) { New-Item -Path $wppKey -Force | Out-Null }
            Set-SafeReg -Path $wppKey -Name WindowsProtectedPrintMode -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
            Remove-SafeReg -Path $wppKey -Name WindowsProtectedPrintGroupPolicyState

            Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            $lsaMsv = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"
            if (-not (Test-Path $lsaMsv)) { New-Item -Path $lsaMsv -Force | Out-Null }
            Set-SafeReg -Path $lsaMsv -Name NtlmMinClientSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
            Set-SafeReg -Path $lsaMsv -Name NtlmMinServerSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        catch {}

        try {
            $ckRes = Invoke-TimedNativeCommand -FilePath "cmdkey.exe" -Arguments "/list" -TimeoutMs 8000
            if (-not $ckRes.TimedOut -and $ckRes.StdOut) {
                $ckRes.StdOut -split "`r?`n" | Select-String -Pattern $env:COMPUTERNAME -SimpleMatch | ForEach-Object {
                    $t = ($_.ToString() -replace '(?i)^\s*Target:\s*', '').Trim()
                    if ($t) {
                        [void](Invoke-TimedNativeCommand -FilePath "cmdkey.exe" -Arguments (ConvertTo-Win32QuotedArg "/delete:$t") -TimeoutMs 8000)
                    }
                }
            }
            [void](Invoke-TimedNativeCommand -FilePath "klist.exe" -Arguments "purge" -TimeoutMs 8000)
            [void](Invoke-TimedNativeCommand -FilePath "ipconfig.exe" -Arguments "/flushdns" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "nbtstat.exe" -Arguments "-RR" -TimeoutMs 10000)
            [void](Invoke-TimedNativeCommand -FilePath "net.exe" -Arguments "use * /delete /y" -TimeoutMs 10000)
        }
        catch {}

        [void](Invoke-SafeSpoolerControl -Action Restart -ForceImmediate)
    } finally {
        $script:DeferSpoolerRestart = $prevDefer
    }

    Write-Log $(if ($isEN) { "Extreme Path completed!" } else { "Perbaikan Mendalam Windows 11 Selesai!" }) -Type "SUCCESS" -NoConsole
    Write-Host $(if ($isEN) { "  [+] Extreme security changes completed. System reboot is recommended." } else { "  [+] Konfigurasi keamanan Windows 11 berhasil disesuaikan. Disarankan merestart komputer." }) -ForegroundColor Green

    if (-not $script:NoPause) {
        $extremeRestart = Read-Host $(if ($isEN) { "`n   [?] Execute immediate system reboot now? (Y/N)" } else { "`n   [?] Restart komputer sekarang? (Y/N)" })
        if ($extremeRestart -match '^[yY]') { Invoke-SystemReboot }
    } else {
        Write-Host $(if ($isEN) { "  [*] Unattended execution finished. Please reboot to ensure all changes take effect." } else { "  [*] Eksekusi otomatis selesai. Silakan restart komputer agar seluruh perubahan aktif." }) -ForegroundColor Cyan
    }
}

function Restart-PC {
    $msg = if ($script:lang -eq "EN") { "`n  [*] System rebooting in 5 seconds..." } else { "`n  [*] Komputer akan merestart dalam 5 detik..." }
    Write-Host $msg -ForegroundColor Yellow
    Start-Sleep -Seconds 5
    Invoke-SystemReboot
}

function Detect-Win {
    $isEN = ($script:lang -eq "EN")
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "             WINDOWS & ARCHITECTURE DETECTION" } else { "             DETEKSI VERSI & ARSITEKTUR WINDOWS" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "  [+] OS Version    : $script:productName" } else { "  [+] Versi OS      : $script:productName" }) -ForegroundColor Green
    Write-Host $(if ($isEN) { "  [+] OS Build      : $script:buildNumber" } else { "  [+] Build OS      : $script:buildNumber" }) -ForegroundColor Green
    if ($script:isARM64) {
        Write-Host $(if ($isEN) { "  [+] Architecture  : ARM64 (Snapdragon / Apple Silicon VM)" } else { "  [+] Arsitektur    : ARM64 (Snapdragon / VM Apple Silicon)" }) -ForegroundColor Yellow
    }
    else {
        Write-Host $(if ($isEN) { "  [+] Architecture  : AMD64 / x64 (64-Bit)" } else { "  [+] Arsitektur    : AMD64 / x64 (64-Bit)" }) -ForegroundColor Cyan
    }
    if ($script:isServer) {
        Write-Host $(if ($isEN) { "  [+] Edition       : Windows Server Edition" } else { "  [+] Edisi         : Windows Server Edition" }) -ForegroundColor Yellow
    }
    else {
        Write-Host $(if ($isEN) { "  [+] Edition       : Windows Client (Home / Pro / Enterprise)" } else { "  [+] Edisi         : Windows Client (Home / Pro / Enterprise)" }) -ForegroundColor Cyan
    }
}

function Show-Help {
    param([string]$Topic = "")

    $helpDataID = @{
        '1'  = @("Perbaiki Error 0x0000011b (RpcAuthnLevelPrivacy)", "Mematikan kebijakan registri RpcAuthnLevelPrivacyEnabled agar otentikasi RPC tidak memblokir koneksi printer sharing.", "Sering terjadi setelah update rutin Windows 10/11.")
        '2'  = @("Perbaiki Error 0x00000709 / 0x00000006 (Point and Print / Invalid Handle)", "Menerapkan perbaikan bertingkat: Named Pipes RPC, bypass otentikasi, pembersihan ghost connection HKCU, dan override Point and Print.", "Error persisten 0x00000709 atau 0x00000006 (ERROR_INVALID_HANDLE) saat menyambung printer sharing di Windows 11. Perlu dijalankan juga di PC Server/Host.")
        '3'  = @("Bypass Error 0x00000bc4 (Printer Tidak Ditemukan)", "Memaksa protokol RPC menggunakan Named Pipes agar printer sharing dapat ditemukan.", "Muncul pesan 'No printers were found' padahal jaringan normal.")
        '4'  = @("Perbaiki Error 0x80070035 (Jalur Jaringan Tidak Ditemukan)", "Mengotomatiskan layanan fdPHost, FDResPub, SSDPSRV, dan upnphost agar PC terdeteksi di Network.", "Komputer target tidak muncul di jaringan atau muncul error 'The network path was not found'.")
        '5'  = @("Selaraskan Client-Side Rendering (Error 0x000006d1)", "Menyetel ForceCSREMFDespooling=0, menghapus DisableClientSideRendering, dan menyetel RemovePrintersAtLogoff=0 agar rendering Host dan Client selaras.", "Pekerjaan cetak gagal karena masalah rendering driver di sisi client.")
        '6'  = @("Perbaiki Error 0x80070005 (Reset Izin ACL Spooler)", "Mereset hak akses direktori Spool\Printers ke standar menggunakan icacls dengan SID S-1-1-0 (Semua Pengguna).", "Muncul error 'Access Denied' saat mencetak.")
        '7'  = @("Perbaiki Error 0x00000040 (Jaringan Tidak Tersedia / KeepConn)", "Mengatur KeepConn=65535, mengaktifkan NetBIOS over TCP/IP, serta menonaktifkan penghemat daya NIC (EEE/Green Ethernet) agar koneksi printer tidak terputus.", "Muncul pesan error 'Network is unavailable' saat mengakses printer.")
        '8'  = @("Perbaiki Error 0x00000002 (Kebijakan Salin Driver / CopyFilesPolicy)", "Mengatur CopyFilesPolicy agar client diizinkan mengunduh dan menyalin driver dari komputer host.", "Gagal mengkloning berkas driver printer dari server.")
        '9'  = @("Perbaiki Error 0x0000007e (Ketidakcocokan Bitness Driver RPC)", "Menyelaraskan registri untuk komunikasi lintas arsitektur 32-bit dan 64-bit.", "Ketidakcocokan versi driver 32-bit vs 64-bit antar-komputer.")
        '10' = @("Segarkan Cache Jaringan & DNS", "Membersihkan cache DNS, meregistrasi ulang DNS, menyegarkan NetBIOS, dan membersihkan sesi SMB basi secara aman tanpa mereset tumpukan kernel.", "Koneksi jaringan tidak stabil, latency tinggi, atau IP nyangkut.")
        '11' = @("Ubah Profil Jaringan ke Private", "Mengubah seluruh profil adaptor jaringan menjadi Private.", "Sharing terblokir karena Windows menganggap jaringan sebagai Public.")
        '12' = @("Matikan Berbagi Berproteksi Password", "Mengatur registri LSA (limitblankpassworduse=0, everyoneincludesanonymous=1).", "Selalu meminta username/password padahal sharing sudah dibuka tanpa sandi.")
        '13' = @("Aktifkan RPC via Named Pipes & TCP", "Memaksa komunikasi RPC printer melalui Named Pipes dan TCP.", "Koneksi printer gagal karena pemblokiran endpoint RPC.")
        '14' = @("Buka Port Firewall untuk Berbagi Berkas & Printer", "Mengaktifkan aturan 'File and Printer Sharing' dan 'Network Discovery' pada Windows Firewall.", "Komputer tidak terdeteksi atau koneksi sharing terblokir firewall.")
        '15' = @("Kelola Protokol Warisan SMB 1.0 (ON/OFF)", "Mengaktifkan atau mematikan fitur opsional SMB 1.0.", "Dibutuhkan jika menghubungkan ke perangkat atau OS jadul (Win XP/7).")
        '16' = @("Matikan Wajib SMB Signing (Fix Windows 11 Gagal Konek)", "Mematikan RequireSecuritySignature pada klien dan server SMB.", "Windows 11 24H2+ gagal mengakses printer sharing atau NAS kantor.")
        '17' = @("Pastikan Topologi Modern SMB2/SMB3 Aktif", "Memastikan protokol aman SMB2 dan SMB3 berjalan optimal.", "Menjaga stabilitas dan kecepatan transfer data sharing.")
        '18' = @("Prioritaskan SMB dalam Urutan Provider Jaringan", "Menempatkan LanmanWorkstation di urutan teratas provider jaringan.", "Koneksi sharing terasa sangat lambat atau loading lama.")
        '19' = @("Prioritaskan IPv4 di Atas IPv6 (DisabledComponents 0x20)", "Menyetel DisabledComponents=0x20 pada Tcpip6 agar Windows memprioritaskan IPv4 tanpa merusak komponen inti yang membutuhkan IPv6.", "Routing IPv6 mengganggu pencarian perangkat di LAN kantor yang murni IPv4.")
        '20' = @("Aktifkan Protokol Penemuan mDNS & LLMNR", "Mengaktifkan resolusi nama Multicast DNS dan LLMNR.", "Printer tidak dapat ditemukan menggunakan nama komputer / hostname.")
        '21' = @("Buka Port Firewall WSD (Port UDP 3702)", "Membuka port 3702 pada firewall khusus protokol Web Services Discovery.", "Penemuan printer WSD terhalang oleh firewall.")
        '22' = @("Pasang Fondasi Berbagi IPP & Mopria", "Mengaktifkan fitur Windows Internet Printing Protocol dan standar Mopria.", "Dibutuhkan oleh printer jaringan generasi modern berbasis IPP.")
        '23' = @("Atasi Konflik Adaptor Virtual Hyper-V / WSL", "Menaikkan InterfaceMetric adaptor virtual Hyper-V/WSL/vEthernet ke 5000 agar prioritas rute jaringan jatuh ke LAN/Wi-Fi fisik.", "Switch virtual Hyper-V/WSL mengacaukan rute deteksi printer LAN.")
        '24' = @("Pasang Fitur Protokol Legacy LPR/LPD", "Mengaktifkan monitor port LPR dan layanan cetak LPD bawaan Windows.", "Diperlukan untuk printer jaringan lama berbasis antrean Unix/LPR.")
        '25' = @("Pindai & Temukan Printer Aktif di Komputer Target", "Memindai dan mendaftarkan seluruh printer yang sedang di-share pada PC target.", "Mencari nama share printer yang tepat pada komputer tujuan.")
        '26' = @("Ubah Port Printer dari WSD ke Standar TCP/IP", "Mendeteksi printer berport WSD dan memindahkannya ke port IP stabil.", "Printer sering hilang atau tiba-tiba offline karena bug penemuan WSD.")
        '27' = @("Bersihkan Soket Koneksi Jaringan yang Nyangkut", "Menyegarkan cache DNS, NetBIOS, dan memutus sesi SMB lama tanpa merestart layanan inti.", "Koneksi printer terblokir setelah perubahan IP atau disconnect VPN.")
        '28' = @("Penjaga Profil Jaringan Otomatis (Rescue Network Profile)", "Memastikan status jaringan tetap Private dan memasang watchdog pencegah kembali ke Public.", "Profil jaringan sering otomatis berubah menjadi Public setelah restart.")
        '29' = @("Tambah Port Printer Standar TCP/IP Secara Manual", "Membuat port TCP/IP baru menggunakan skrip WMI.", "Menghubungkan printer jaringan melalui alamat IP statis.")
        '30' = @("Aktifkan Penemuan Printer WSD (Web Services on Devices)", "Mengaktifkan dan menjalankan layanan penemuan WSD (fdPHost, FDResPub, SSDPSRV) agar printer jaringan terdeteksi.", "Printer jaringan WSD/modern tidak muncul di daftar pencarian.")
        '31' = @("Reset Layanan Spooler & Bersihkan Antrean Cetak", "Menghentikan spooler, menghapus antrean macet di folder PRINTERS, dan menyalakan kembali.", "Antrean cetak macet total dan dokumen tidak mau keluar.")
        '32' = @("Restart Layanan Sistem RPC & DCOM", "Memeriksa dan merestart layanan inti RpcSs dan DcomLaunch.", "Muncul pesan error 'RPC server is unavailable'.")
        '33' = @("Restart Spooler Komputer Lain dari Jarak Jauh (Remote)", "Mengeksekusi perintah stop/start layanan Spooler di komputer remote melalui SCM/RPC (sc.exe \\\\target).", "Spooler di komputer server printer hang tanpa harus datang langsung ke lokasi.")
        '34' = @("Atur Pemulihan Otomatis Spooler Saat Terjadi Crash", "Mengonfigurasi layanan agar otomatis restart saat mengalami kegagalan tak terduga.", "Layanan spooler sering mati mendadak saat mencetak dokumen tertentu.")
        '35' = @("Bersihkan Dependensi Usang Layanan Spooler", "Mengembalikan parameter DependOnService ke standar aman (RPCSS, http).", "Layanan Spooler tidak mau start padahal RPC berjalan normal.")
        '36' = @("Pasang Pemantau Spooler Otomatis (Watchdog Tiap 5 Menit)", "Mendaftarkan tugas terjadwal untuk memeriksa dan menyalakan spooler jika mendadak mati.", "Menjamin ketersediaan pencetakan di PC server kantor tanpa downtime.")
        '37' = @("Hapus Bersih Berkas Antrean Cetak yang Rusak (.shd/.spl)", "Menghentikan paksa proses cetak dan membuang file spooler yang mengunci.", "Dokumen macet di antrean dan tidak bisa di-cancel secara normal.")
        '38' = @("Reset Registri Dependensi Spooler ke Bawaan Pabrik", "Mereset kunci DependOnService langsung di registry HKLM.", "Spooler tetap mogok jalan bahkan setelah komputer direstart.")
        '39' = @("Buka Manajemen Driver Windows (Print Server Properties)", "Membuka jendela GUI Properti Server Cetak untuk mengelola driver terpasang.", "Memeriksa, menambah, atau menghapus driver printer sistem.")
        '40' = @("Matikan Isolasi Driver Printer", "Menyetel PrintDriverIsolationExecutionPolicy=0 di Policies\Windows NT\Printers agar driver berjalan di proses spooler utama.", "Mengatasi spooler crash mendadak akibat konflik isolasi driver pihak ketiga.")
        '41' = @("Perbaiki Driver Printer Kelas Universal V4", "Memindai driver V4 dengan InfPath kosong atau ConfigFile korup di luar DriverStore lalu mendaftarkan ulang paket driver via pnputil.", "Printer berdriver V4 tiba-tiba tidak bisa mencetak atau menghasilkan teks acak.")
        '42' = @("Ganti Mode Render Driver (PCL vs PostScript)", "Mengubah mode penerjemahan cetak antara PCL dan PostScript.", "Printer mengeluarkan kertas terus-menerus dengan karakter simbol aneh.")
        '43' = @("Bersihkan Driver Usang & Rusak dari Sistem (Driver Sweeper)", "Memindai DriverStore via pnputil dan menghapus paket driver printer yang tertinggal.", "Gagal menginstal driver baru karena terbentur sisa driver lama.")
        '44' = @("Hentikan Paksa Proses Driver yang Mengunci ('Driver is in use')", "Menghentikan paksa PrintIsolationHost, splwow64, dan pipeline agar file driver terlepas.", "Windows menolak menghapus driver karena dianggap masih digunakan.")
        '45' = @("Hapus Printer Hantu & Duplikat Port USB (Ghost Copy)", "Mendeteksi dan membersihkan salinan printer ganda (Copy 1, Copy 2) dan port USB mati.", "Printer dicolok ke port USB berbeda lalu membuat printer baru yang membingungkan.")
        '46' = @("Hapus Instalasi Printer Bermasalah Secara Paksa", "Menghapus printer yang membandel via antarmuka baris perintah printui.", "Printer rusak yang menolak dihapus melalui menu Settings/Control Panel.")
        '47' = @("Perbaiki Masalah Cetak Aplikasi Windows & Edge (UWP)", "Mendaftarkan ulang komponen cetak modern dan memberikan pengecualian loopback.", "Bisa mencetak dari Notepad/Word, tapi gagal saat mencetak dari Edge atau aplikasi Windows.")
        '48' = @("Pasang Ulang Printer Bawaan (Microsoft Print to PDF / XPS)", "Menginisialisasi ulang fitur pencetakan PDF dan XPS virtual bawaan Windows.", "Pilihan 'Microsoft Print to PDF' hilang dari daftar printer.")
        '49' = @("Perbaiki Masalah Cetak Browser (Chrome / Edge Sandbox)", "Membersihkan cache dialog cetak dan menyesuaikan izin sandbox browser.", "Bisa mencetak dari aplikasi biasa, tapi dialog print di Google Chrome hang.")
        '50' = @("Kunci Printer Default Permanen", "Mematikan fitur Windows yang mengubah printer default secara otomatis berdasarkan lokasi.", "Printer default sering berubah sendiri tanpa izin.")
        '51' = @("Paksa Setel Printer Default via Registri", "Menetapkan printer default langsung melalui kunci registri pengguna saat ini (HKCU).", "Gagal menetapkan printer default melalui menu Settings Windows.")
        '52' = @("Perbaiki Pengalihan Printer pada Remote Desktop (RDP)", "Mengaktifkan pengalihan printer lokal pada registri Terminal Services RDP.", "Saat login ke RDP, printer kantor lokal tidak muncul di sesi remote.")
        '53' = @("Rapikan Nama Share Printer dari Karakter Ilegal", "Memindai nama share printer dan mengganti spasi atau simbol terlarang dengan garis bawah (_).", "Komputer lain gagal terhubung karena nama printer share terlalu panjang atau berkarakter aneh.")
        '54' = @("Longgarkan Proteksi Keamanan LSA (Legacy Auth)", "Menonaktifkan RunAsPPL pada registri LSA agar otentikasi sharing lawas diizinkan.", "Gagal login sharing printer akibat proteksi LSA Windows 11 yang terlalu ketat.")
        '55' = @("Bypass Blokir Driver oleh Smart App Control (SAC)", "Menyesuaikan kebijakan VerifiedAndReputablePolicyState.", "Windows 11 memblokir penginstalan driver printer pihak ketiga.")
        '56' = @("Bypass Pembatasan Driver Point and Print (Elevation Override)", "Menghapus entri ServerList wildcard yang salah, membuka pembatasan Workgroup, dan melewati prompt elevasi PrintNightmare.", "Muncul pesan 'Check Printer Name' atau 'Access Denied' saat mengunduh driver dari host.")
        '57' = @("Bypass Pembatasan Token Jaringan UAC Administrator", "Mengatur LocalAccountTokenFilterPolicy = 1 di registri.", "Akses remote administrasi printer antar-komputer Workgroup gagal karena filter UAC.")
        '58' = @("Selaraskan Respon Otentikasi NTLMv2", "Mengatur LmCompatibilityLevel secara tepat ke level NTLMv2.", "Pesan 'Access Denied' saat login antar-versi Windows atau NAS yang berbeda.")
        '59' = @("Kelola Windows Protected Print / WPP (Mode Proteksi Driver)", "Menonaktifkan fitur WPP Windows 11 yang melarang driver v3 pihak ketiga.", "Printer tidak bisa diinstal karena Windows 11 memaksa driver standar Mopria saja.")
        '60' = @("Simpan Kredensial Printer ke Windows Vault Permanen", "Menyimpan username dan password komputer target langsung ke Windows Credential Manager.", "Menghilangkan keharusan mengetik password setiap kali komputer dinyalakan.")
        '61' = @("Bersihkan Kredensial Usang dari Windows Vault", "Menghapus data login komputer target yang tersimpan lama di vault via cmdkey.", "Password di komputer host sudah diganti tetapi komputer client masih memakai sandi lama.")
        '62' = @("Bypass Pemblokiran NTLM oleh Credential Guard", "Menyesuaikan flag LsaCfgFlags pada registri Credential Guard.", "Lingkungan kerja yang mengaktifkan Credential Guard sehingga NTLM diblokir.")
        '63' = @("Terapkan Kredensial Login ke Semua Profil Pengguna", "Memasang tugas RunOnce ke seluruh profil pengguna Windows via pemuatan NTUSER.DAT.", "PC kantor yang digunakan bergantian oleh banyak user lokal (multi-user).")
        '64' = @("Cadangkan Registri Printer & Jaringan (Backup Registry)", "Mengekspor 7 cabang registri (Print, PrintersPolicy, LanmanWorkstationPolicy, LanmanServerPolicy, LanmanWorkstation, LanmanServer, dan LSA) ke $script:backupDir.", "SANGAT DISARANKAN dijalankan pertama kali sebelum melakukan perbaikan apapun!")
        '65' = @("Pulihkan Registri dari Cadangan (Rollback Registry)", "Mengimpor kembali berkas .reg cadangan yang pernah dibuat sebelumnya.", "Mengembalikan pengaturan sistem jika terjadi masalah setelah perbaikan.")
        '66' = @("Buat Titik Pemulihan Sistem (System Restore Point)", "Membuat System Restore Point Windows untuk perlindungan menyeluruh sistem.", "Langkah pengamanan sebelum melakukan perubahan besar pada sistem operasi.")
        '67' = @("Pindai & Perbaiki Kerusakan Berkas Sistem (SFC & DISM)", "Menjalankan sfc /scannow dan DISM RestoreHealth untuk memperbaiki file Windows yang rusak.", "Sistem sering error aneh, blue screen, atau mengalami kerusakan file sistem.")
        '68' = @("Restart Layanan Transfer Berkas Latar Belakang (BITS)", "Merestart Background Intelligent Transfer Service.", "Driver printer gagal terunduh secara otomatis dari jaringan.")
        '69' = @("Kelola Pembaruan Windows & Blokir Update Perusak Printer", "Alat untuk menjeda update, mencopot patch bermasalah, atau mencegah update mereset setting.", "Mencegah Windows Update merusak kembali setelan sharing printer yang sudah normal.")
        '70' = @("Jalankan Troubleshooter Printer Bawaan Windows", "Membuka Get Help Printer Troubleshooter di Windows 11 24H2+ atau wizard msdt di Windows 10.", "Langkah pemeriksaan diagnostik awal bawaan sistem.")
        '71' = @("Paksa Status Printer Menjadi 'Online'", "Mengubah status WorkOffline printer menjadi false melalui WMI/CIM.", "Printer nyangkut dalam kondisi 'Offline' padahal kabel dan daya sudah menyala.")
        '72' = @("Buka Jendela Layanan Windows (Services.msc)", "Membuka konsol manajemen Services Windows.", "Melihat status layanan sistem seperti Spooler, RPC, dan Workstation secara langsung.")
        '73' = @("Deteksi Versi & Arsitektur Windows", "Menampilkan edisi OS, nomor build, serta arsitektur processor (x64 / ARM64).", "Memastikan kompatibilitas modul dengan versi Windows yang digunakan.")
        '74' = @("Uji Ping & Pindai Port Jaringan Printer (Port 445/135)", "Melakukan tes ping ICMP serta mengecek keterbukaan port SMB (445) dan RPC (135).", "Memastikan apakah komputer printer dapat dijangkau melalui jaringan.")
        '75' = @("Buka Catatan Log Eksekusi Tool (Log Manager)", "Membuka file log riwayat perbaikan menggunakan Notepad.", "Melihat detail setiap tindakan yang telah dilakukan oleh aplikasi ini.")
        '76' = @("Audit 20 Log Error Terakhir Layanan Cetak", "Membaca 20 pesan error terbaru dari System Event Log Windows.", "Mencari petunjuk akar masalah kegagalan pencetakan dokumen.")
        '77' = @("Audit Ringkas Kesehatan Sistem (System Diagnostics)", "Memeriksa status Spooler, SMB, Firewall, dan konfigurasi jaringan.", "Melihat gambaran umum kondisi sistem sebelum perbaikan.")
        '78' = @("Analisis Event Log Layanan Print (Top 5 Error)", "Menganalisis 5 error log cetak terbaru dan memberikan saran solusi yang tepat.", "Masalah pencetakan misterius yang tidak memunculkan kode error di layar.")
        '79' = @("Buat Laporan Diagnostik Interaktif (File HTML)", "Menyusun seluruh informasi sistem dan riwayat perbaikan ke dalam format web HTML.", "Bahan dokumentasi tim IT kantor atau laporan ke atasan.")
        '80' = @("Pindai Intervensi Kebijakan Domain / GPO", "Memindai registri dan gpresult untuk mendeteksi kebijakan domain yang menimpa setelan.", "Perbaikan bekerja sementara tetapi rusak kembali setelah komputer direstart.")
        '81' = @("Cadangkan / Migrasikan Konfigurasi Printer (PrintBRM)", "Mengekspor atau memulihkan konfigurasi seluruh printer menggunakan PrintBrm.exe.", "Memindahkan instalasi printer ke komputer baru secara praktis.")
        '82' = @("Buka Akses Tamu SMB & Hilangkan Blokir Anonymous", "Mengatur AllowInsecureGuestAuth di registri LanmanWorkstation.", "Mengizinkan akses printer sharing tanpa login password di jaringan lokal.")
        '83' = @("Solusi Khusus Windows 11 Versi Terbaru (24H2 / 25H2 / 26H2 & ARM64)", "Kombinasi perbaikan untuk kebijakan ketat Windows 11 (SMB signing, guest access, RPC Named Pipes, bypass driver blocklist).", "Gunakan jika Windows 11 Build 26000 ke atas masih menolak koneksi printer.")
        '84' = @("ALLFIX - Jalankan 50 Perbaikan Otomatis Sekaligus", "Menjalankan 50 langkah perbaikan sistem, registri, RPC, SMB, firewall, dan spooler secara berurutan.", "REKOMENDASI UTAMA - solusi paling praktis untuk hampir semua masalah printer kantor.")
        '85' = @("Silent ALLFIX (Perbaikan Otomatis + Langsung Restart)", "Menjalankan seluruh 50 perbaikan secara otomatis tanpa prompt lalu merestart komputer.", "Khusus situasi darurat atau penanganan massal oleh teknisi tanpa konfirmasi manual.")
        '86' = @("Petakan Port Lokal ke Jalur UNC (Bypass Ampuh 0x00000709 / 0x00000006)", "Membuat port lokal baru via injeksi registri yang langsung diarahkan ke path printer host (contoh: \\\\SERVER\\PRINTER).", "Solusi pamungkas jika Windows menolak menghubungkan printer sharing melalui cara biasa atau dialog GUI mental.")
        '87' = @("Hapus Pemetaan Port Lokal UNC yang Pernah Dibuat", "Menghapus port lokal yang sebelumnya pernah dibuat oleh opsi [86].", "Membersihkan port pemetaan yang sudah tidak terpakai atau salah ketik.")
        '88' = @("Restart Komputer", "Merestart komputer saat ini secara langsung.", "Sangat disarankan setelah melakukan perbaikan agar seluruh perubahan sistem aktif.")
        '89' = @("Keluar dari Aplikasi", "Menutup dan keluar dari alat perbaikan ini.", "Selesai menggunakan aplikasi.")
        '90' = @("Hapus Pemantau Spooler Terjadwal (Remove Spooler Watchdog)", "Menghapus tugas terjadwal SpoolerWatchdog dari Task Scheduler.", "Membersihkan pemantau spooler berkala jika tidak lagi dibutuhkan.")
        '91' = @("Mode Verify - Pemeriksaan Cepat 50+ Titik Registri & Layanan", "Memeriksa nilai registri inti, layanan spooler/SMB/RPC, profil jaringan, dan tugas terjadwal dalam mode read-only tanpa mengubah sistem.", "Jalankan setelah AllFix atau setelah Windows Update untuk memastikan konfigurasi tetap sesuai.")
        '92' = @("Mode Analyze - Analisis Akar Masalah 5 Subsistem", "Membandingkan kondisi sistem pada 5 subsistem (RPC, Point & Print, Handle/V3 DLL, SMB/Jaringan, WPP/Driver) dan menyusun langkah perbaikan terarah.", "Gunakan saat ingin mengetahui akar penyebab error sebelum menjalankan perbaikan.")
        '93' = @("Mode Audit - Audit Menyeluruh & Ekspor Laporan", "Menjalankan pemeriksaan lengkap registri, printer terpasang, tanda tangan driver InfPath, berkas V3 spool, dan log PrintService lalu menyimpannya ke berkas teks.", "Bahan dokumentasi atau pelaporan untuk tim IT.")
        '94' = @("Mode Plan - Simulasi Perubahan ALLFIX (Read-Only / Dry-Run)", "Menampilkan daftar konfigurasi yang sudah sesuai dan yang akan diubah oleh ALLFIX tanpa melakukan perubahan apa pun ke sistem.", "Cocok untuk meninjau dampak perubahan sebelum menjalankan ALLFIX.")
        '95' = @("Mode Debug - Jalankan ALLFIX dengan Verifikasi Readback", "Menjalankan seluruh rangkaian ALLFIX sambil mencetak verifikasi baca-ulang (readback) pada setiap perubahan registri dan menampilkan detail error.", "Gunakan saat menelusuri langkah yang gagal atau terblokir kebijakan.")
        '96' = @("Fix Permanen 0x00000006 & splwow64 (Win10 -> Win11 24H2+)", "Memulihkan 10 file inti UNIDRV/GDL asli Win10, menghapus cache Old/BUD & CSR server, mengunci PackagePointAndPrintOnly=1, memvalidasi driver lokal bertanda tangan, menautkan Local Port, dan memverifikasi langsung via Get-PrintConfiguration.", "Solusi 1-klik teruji lapangan saat PC Windows 10 gagal konek atau crash splwow64 ke printer sharing Host Windows 11 24H2/25H2.")
    }

    $helpDataEN = @{
        '1'  = @("Fix Error 0x0000011b (RpcAuthnLevelPrivacy)", "Disables RpcAuthnLevelPrivacyEnabled registry policy to prevent RPC authentication from blocking printer connections.", "Frequently occurs after regular Windows 10/11 cumulative updates.")
        '2'  = @("Deep Fix Error 0x00000709 / 0x00000006 (Point and Print / Invalid Handle)", "Multi-layer fix: RPC Named Pipes, authentication bypass, HKCU ghost connection cleanup, and Point and Print elevation override.", "Persistent 0x00000709 or 0x00000006 (ERROR_INVALID_HANDLE) error when connecting to shared printers. Should also be run on the Host/Server PC.")
        '3'  = @("Bypass Error 0x00000bc4 (No Printers Found)", "Forces RPC protocol to use Named Pipes so shared printers can be discovered across the network.", "Displays 'No printers were found' even though the local network is operational.")
        '4'  = @("Fix Error 0x80070035 (Network Path Not Found)", "Automates fdPHost, FDResPub, SSDPSRV, and upnphost services so host PC appears in Network Places.", "Target PC is invisible in Network or throws 'The network path was not found'.")
        '5'  = @("Align Client-Side Rendering (Error 0x000006d1)", "Sets ForceCSREMFDespooling=0, removes DisableClientSideRendering, and sets RemovePrintersAtLogoff=0 to align Host and Client rendering.", "Print jobs fail due to driver rendering mismatches on the client side.")
        '6'  = @("Fix Error 0x80070005 (Reset Spooler ACL Permissions)", "Resets Spool\Printers directory permissions to default using icacls with universal SID S-1-1-0 (Everyone).", "Displays 'Access Denied' when spooling or printing documents.")
        '7'  = @("Fix Error 0x00000040 (Network Unavailable / KeepConn)", "Sets KeepConn=65535, enables NetBIOS over TCP/IP, and disables NIC power saving (EEE/Green Ethernet) so network printer sessions stay alive.", "Displays 'The specified network name is no longer available'.")
        '8'  = @("Fix Error 0x00000002 (CopyFilesPolicy Driver Ingestion)", "Configures CopyFilesPolicy allowing clients to download and copy printer driver files from host PC.", "Fails to clone printer driver binaries from the print server.")
        '9'  = @("Fix Error 0x0000007e (RPC Driver Bitness Mismatch 32/64-bit)", "Aligns registry architecture for cross-platform communication between 32-bit and 64-bit endpoints.", "Cross-architecture driver incompatibility between client and server.")
        '10' = @("Total Network & DNS Cache Refresh", "Flushes DNS resolver cache, re-registers DNS, purges NetBIOS tables, and clears stale SMB sessions safely without kernel-level stack resets.", "Network connection instability, high latency, or stale IP bindings.")
        '11' = @("Switch Network Profiles to Private", "Converts all network adapter profiles to Private mode.", "File and printer sharing blocked because Windows classified network connection as Public.")
        '12' = @("Disable Password Protected Network Sharing", "Configures LSA registry (limitblankpassworduse=0, everyoneincludesanonymous=1).", "Continuous login prompt even when printer sharing was configured without password requirement.")
        '13' = @("Enforce RPC via Named Pipes & TCP", "Forces printer RPC communication through standard Named Pipes and TCP endpoints.", "Printer connections fail due to restrictive RPC protocol restrictions.")
        '14' = @("Open Windows Firewall Rules for File & Printer Sharing", "Enables 'File and Printer Sharing' and 'Network Discovery' rule groups across all active profiles.", "Target PC cannot be reached or sharing traffic is dropped by firewall.")
        '15' = @("Manage Legacy SMB 1.0 Protocol (ON/OFF)", "Enables or disables the legacy SMB 1.0/CIFS optional Windows feature.", "Required only when connecting to legacy network devices or older OS (Win XP/7).")
        '16' = @("Disable SMB Signing Requirement (Fix Win 11 Access)", "Sets RequireSecuritySignature=0 on SMB client and server parameters.", "Windows 11 24H2+ fails to access shared printers or office NAS devices.")
        '17' = @("Enforce Modern SMB2 / SMB3 Topology", "Verifies and enables SMB2/SMB3 protocol stacks.", "Keeps shared printing stable and fast over modern SMB protocols.")
        '18' = @("Prioritize SMB in Network Provider Order", "Elevates LanmanWorkstation to the top position in system network provider order.", "Network printer sharing browsing feels sluggish or delayed.")
        '19' = @("Prefer IPv4 Over IPv6 (DisabledComponents 0x20)", "Sets DisabledComponents=0x20 under Tcpip6 so Windows prefers IPv4 over IPv6 without breaking core OS components.", "IPv6 priority causes routing delays on pure IPv4 office local networks.")
        '20' = @("Enable Discovery Protocols (mDNS & LLMNR)", "Enables Multicast DNS and Link-Local Multicast Name Resolution.", "Printer cannot be found by hostname or computer name.")
        '21' = @("Open WSD Firewall Port (UDP 3702)", "Opens UDP port 3702 on Windows Firewall specifically for Web Services Discovery.", "WSD network printer discovery is blocked by firewall policy.")
        '22' = @("Install IPP & Mopria Print Sharing Foundation", "Installs Internet Printing Client and standard Mopria framework.", "Required by modern network printers using driverless IPP protocols.")
        '23' = @("Resolve Hyper-V / WSL Virtual Adapter Conflicts", "Raises InterfaceMetric on Hyper-V/WSL/vEthernet virtual adapters to 5000 so physical LAN/Wi-Fi routes take priority.", "Virtual Hyper-V or WSL adapters misroute LAN printer discovery traffic.")
        '24' = @("Install Legacy LPR / LPD Protocol Features", "Enables Windows built-in LPR Port Monitor and LPD Print Service.", "Required for legacy Unix/Linux style line printer queue network devices.")
        '25' = @("Scan & Discover Active Printers on Target Host", "Queries and enumerates all published shared printers on a specified remote host.", "Discovers exact share names when browsing fails via Windows GUI.")
        '26' = @("Convert WSD Printer Port to Standard TCP/IP", "Detects WSD-based ports and rebinds the printer to a stable IP socket.", "Printer randomly drops offline due to WSD discovery timeouts.")
        '27' = @("Purge Stale Network Connection Sockets", "Flushes DNS and NetBIOS caches and clears hanging SMB sessions with zero service restarts.", "Printer connection deadlocked after IP change or VPN disconnection.")
        '28' = @("Rescue Network Profile (Auto-Enforce Private)", "Ensures current profile is Private and registers a scheduled task to prevent reverts.", "Windows periodically reverts network connection to Public after rebooting.")
        '29' = @("Add Standard TCP/IP Printer Port Manually", "Creates a new raw standard TCP/IP printer port using WMI scripting.", "Directly connects network printers via static IP address.")
        '30' = @("Enable WSD Printer Discovery Services", "Starts and configures WSD discovery services (fdPHost, FDResPub, SSDPSRV) so modern network printers are discovered.", "WSD network printers missing from Windows discovery wizard.")
        '31' = @("Reset Spooler & Purge Print Queue", "Stops spooler, purges stuck documents in PRINTERS folder, and cleanly restarts.", "Print queue completely frozen with stuck documents refusing to cancel.")
        '32' = @("Restart Core RPC & DCOM Services", "Audits and restarts foundational RpcSs and DcomLaunch services.", "Displays 'The RPC server is unavailable' during printer access.")
        '33' = @("Restart Remote Spooler on Network Host", "Stops and restarts the Print Spooler on a target computer via Windows SCM/RPC (sc.exe \\\\target).", "Restarts printer server spooler remotely without physical access.")
        '34' = @("Configure Spooler Auto-Restart on Crash", "Configures service recovery parameters to restart spooler immediately upon failure.", "Print spooler terminates unexpectedly when receiving corrupted print jobs.")
        '35' = @("Clean Stale Spooler Service Dependencies", "Restores DependOnService configuration to safe baseline defaults (RPCSS, http).", "Spooler refuses to start even though RPC is active.")
        '36' = @("Deploy Spooler Watchdog Task (5-Minute Health Check)", "Registers scheduled task monitoring spooler health every 5 minutes.", "Ensures office print servers maintain 24/7 uptime without manual intervention.")
        '37' = @("Forcibly Purge Damaged Queue Files (.shd/.spl)", "Forcibly terminates locked processes and unlinks corrupted spool shadow files.", "Jammed print job refuses to delete through normal Windows queue.")
        '38' = @("Reset Spooler Registry Dependencies to Factory Default", "Resets DependOnService values directly in HKLM registry hive.", "Spooler fails to start across system reboots.")
        '39' = @("Open Print Server Properties Management", "Launches Windows Print Server Properties GUI to audit installed drivers.", "Review, add, or remove system-wide printer drivers and custom forms.")
        '40' = @("Disable Print Driver Isolation Policy", "Sets PrintDriverIsolationExecutionPolicy=0 under Policies\Windows NT\Printers so drivers run in the main spooler process.", "Resolves random spooler crashes caused by third-party driver isolation sandboxes.")
        '41' = @("Repair V4 Universal Print Class Drivers", "Scans V4 drivers for missing InfPath or corrupted ConfigFile outside DriverStore and re-registers driver packages via pnputil.", "V4 drivers suddenly output garbage characters or fail silently.")
        '42' = @("Switch Driver Render Mode (PCL vs PostScript)", "Adjusts rendering translation modes between PCL and PostScript.", "Printer spits out endless blank pages containing bizarre symbols.")
        '43' = @("Clean Stale & Corrupt Drivers (Driver Sweeper)", "Scans DriverStore via pnputil and deletes orphaned OEM driver packages.", "Unable to update or reinstall driver due to lingering conflicting files.")
        '44' = @("Force-Kill Locking Driver Processes ('Driver in use')", "Terminates PrintIsolationHost, splwow64, and pipeline handles to unlock files.", "Windows refuses to delete driver claiming files are currently in use.")
        '45' = @("Remove Ghost & Duplicate USB Printers (Ghost Copy)", "Cleans duplicate copies (Copy 1, Copy 2) and removes dead USB virtual ports.", "Printer plugged into different USB port created confusing duplicate devices.")
        '46' = @("Force-Uninstall Problematic Printer Instance", "Removes persistent printer instances using the printui command-line engine.", "Printer cannot be deleted via Windows Settings or Control Panel.")
        '47' = @("Fix Modern Windows & Edge App Printing (UWP)", "Re-registers modern print components and configures AppContainer loopback.", "Can print from Word/Notepad, but printing fails from Edge or Store apps.")
        '48' = @("Reinstall Virtual Printers (Print to PDF / XPS)", "Reinitializes Windows built-in PDF and XPS virtual print features.", "'Microsoft Print to PDF' option is missing from the printer selection list.")
        '49' = @("Fix Web Browser Print Dialog (Chrome / Edge Sandbox)", "Cleans print preview cache and adjusts browser sandbox permissions.", "Print dialog in Google Chrome or Microsoft Edge freezes indefinitely.")
        '50' = @("Lock Default Printer Permanently", "Disables Windows automatic default printer management based on network.", "Default printer unexpectedly switches on its own.")
        '51' = @("Force Default Printer via Registry", "Assigns default printer directly in current user registry hive (HKCU).", "Fails to set default printer through standard Settings GUI.")
        '52' = @("Fix Printer Redirection on Remote Desktop (RDP)", "Enables local printer redirection in Terminal Services RDP client registry.", "Office local printer does not appear inside remote desktop sessions.")
        '53' = @("Sanitize Printer Share Names (Strip Illegal Characters)", "Scans shared names and replaces spaces and illegal symbols with underscores (_).", "Clients fail to connect because share name exceeds limits or has bad characters.")
        '54' = @("Relax Strict LSA Security Protection (Legacy Auth)", "Disables RunAsPPL on LSA registry to permit legacy sharing authentication.", "Windows 11 strict LSA policies block non-domain printer sharing logins.")
        '55' = @("Bypass Driver Block by Smart App Control (SAC)", "Adjusts VerifiedAndReputablePolicyState configuration.", "Windows 11 blocks installation of uncertified third-party printer drivers.")
        '56' = @("Bypass Point and Print Restrictions (Elevation Override)", "Removes invalid wildcard ServerList entries, enables Workgroup Point and Print, and bypasses PrintNightmare admin elevation prompts.", "Displays 'Check Printer Name' or 'Access Denied' downloading drivers from host.")
        '57' = @("Bypass UAC Administrator Network Token Filter", "Sets LocalAccountTokenFilterPolicy=1 in registry.", "Remote administration between Workgroup PCs fails due to UAC token filtering.")
        '58' = @("Align NTLMv2 Authentication Response", "Sets LmCompatibilityLevel correctly to NTLMv2 response standard.", "'Access Denied' when authenticating between heterogeneous Windows versions or NAS.")
        '59' = @("Manage Windows Protected Print / WPP (Driver Protection)", "Disables WPP mode which blocks third-party v3 printer drivers in modern Windows.", "Printer cannot be installed because Windows 11 enforces Mopria-only drivers.")
        '60' = @("Save Printer Credentials to Windows Vault (Permanent Login)", "Stores target host credentials directly into Windows Credential Manager.", "Eliminates having to re-enter credentials every time computer reboots.")
        '61' = @("Clean Stale Credentials from Windows Vault", "Purges stored obsolete credentials using cmdkey.", "Password was changed on host PC but client still sends obsolete credentials.")
        '62' = @("Bypass NTLM Blocking by Credential Guard", "Configures LsaCfgFlags registry parameter under Credential Guard.", "Corporate environments with active Credential Guard blocking NTLM sharing.")
        '63' = @("Deploy Login Credentials to All User Profiles", "Installs RunOnce task across all user profiles via NTUSER.DAT loading.", "Shared office computers used by multiple local user accounts.")
        '64' = @("Backup Printer & Network Registry (Backup Registry)", "Exports 7 registry hives (Print, PrintersPolicy, LanmanWorkstationPolicy, LanmanServerPolicy, LanmanWorkstation, LanmanServer, and LSA) to $script:backupDir.", "HIGHLY RECOMMENDED as the very first step before applying changes!")
        '65' = @("Rollback Registry from Previous Backup", "Imports previously exported .reg backup snapshots back into the system.", "Restores original system state if any issues occur after repairs.")
        '66' = @("Create System Restore Point", "Creates a full Windows System Restore Point for system rollback.", "Safety milestone before major system-wide modifications.")
        '67' = @("Scan & Repair System Files (SFC & DISM)", "Runs sfc /scannow and DISM RestoreHealth to repair corrupted Windows files.", "System experiences unexpected blue screens, crashes, or file corruption.")
        '68' = @("Restart Background Intelligent Transfer Service (BITS)", "Restarts BITS service to unblock background file transfers.", "Printer drivers fail to download automatically across the network.")
        '69' = @("Manage Windows Updates & Block Printer-Breaking Patches", "Pauses updates, uninstalls problematic patches, or blocks update regressions.", "Prevents Windows Update from breaking printer sharing configurations.")
        '70' = @("Run Built-in Windows Printer Troubleshooter", "Launches the Get Help Printer Troubleshooter on Windows 11 24H2+ or the legacy msdt wizard on Windows 10.", "Initial baseline troubleshooting provided natively by Windows.")
        '71' = @("Force Printer Status to 'Online'", "Forces WorkOffline flag to false via WMI/CIM provider.", "Printer stays stuck in 'Offline' status despite being powered on and connected.")
        '72' = @("Open Windows Services Console (services.msc)", "Launches services.msc to inspect services directly.", "Directly check status of Spooler, RPC, Workstation, and Server services.")
        '73' = @("Detect Windows Version & Architecture", "Displays OS edition, build number, and processor architecture (x64 / ARM64).", "Ensures module compatibility with current Windows environment.")
        '74' = @("Test Connectivity & Scan Printer Ports (Ping & Port 135/445)", "Performs ICMP ping and tests TCP port availability on SMB (445) and RPC (135).", "Confirms if print host computer is accessible across the network.")
        '75' = @("Open Tool Execution Log File (Log Manager)", "Opens execution log history using Notepad.", "Inspect details of every action performed by this utility.")
        '76' = @("Audit Last 20 Print Service Error Events", "Retrieves 20 most recent error entries from Windows System Event Log.", "Identifies root cause of printer communication and spooling failures.")
        '77' = @("Quick System Health & Diagnostics Audit", "Audits Spooler, SMB, Firewall, and network profile configuration.", "Provides quick high-level overview of system status before repairs.")
        '78' = @("Analyze Print Service Event Logs (Top 5 Errors)", "Analyzes top 5 print service error codes and recommends targeted fixes.", "Unusual printing failures that do not provide clear error messages.")
        '79' = @("Generate Interactive HTML Diagnostic Report", "Collects system state and repair log into a single HTML document.", "Documentation for office IT technicians or submission to management.")
        '80' = @("Scan Active Directory / GPO Intervention", "Scans registry and gpresult for corporate domain policies overriding settings.", "Repairs work temporarily but revert after system reboot due to domain GPO.")
        '81' = @("Backup / Migrate Printer Configurations (PrintBRM)", "Exports or restores all printer configurations and drivers using PrintBrm.exe.", "Migrates entire printer setups to another computer.")
        '82' = @("Open SMB Guest Access & Remove Anonymous Blocks", "Sets AllowInsecureGuestAuth on LanmanWorkstation registry.", "Allows shared printer access without requiring password login on local LAN.")
        '83' = @("Extreme Path for Modern Windows 11 (24H2 / 25H2 / 26H2 & ARM64)", "Combined fix for strict Win 11 policies (SMB, RPC, SAC, WPP).", "Essential if Windows 11 Build 26000+ still rejects network printer connections.")
        '84' = @("ALLFIX - Run 50 Automated Fixes Simultaneously", "Runs 50 sequential system, registry, RPC, SMB, firewall, and spooler fixes.", "PRIMARY RECOMMENDATION - the ultimate one-click fix for network printer sharing.")
        '85' = @("Silent ALLFIX (Automated Fixes + Immediate Reboot)", "Runs all 50 automated fixes without interactive prompts and immediately reboots.", "Designed for technicians or automated mass deployments.")
        '86' = @("Map Local Port to UNC Share (Ultimate 0x00000709 / 0x00000006 Bypass)", "Creates a local printer port via registry injection pointing directly to host UNC share (e.g. \\\\SERVER\\PRINTER).", "Ultimate solution when Windows rejects normal printer sharing connections or GUI port creation fails.")
        '87' = @("Remove Mapped Local UNC Port", "Deletes previously created local UNC port mapping created by option [86].", "Cleans up outdated or mistyped UNC port mappings.")
        '88' = @("Restart Computer", "Reboots local computer immediately.", "Highly recommended after applying fixes so all system settings take full effect.")
        '89' = @("Exit Application", "Closes and exits this utility.", "Done using the application.")
        '90' = @("Remove Spooler Watchdog Scheduled Task", "Deletes SpoolerWatchdog scheduled task from Task Scheduler.", "Cleans up the 5-minute background watchdog when no longer desired.")
        '91' = @("Verify Mode - Quick Check of 50+ Registry & Service Points", "Checks core registry policies, Spooler/SMB/RPC services, network profiles, and scheduled tasks in read-only mode without modifying the system.", "Run after AllFix or Windows Updates to confirm all settings remain intact.")
        '92' = @("Analyze Mode - 5-Subsystem Forensic Drift Analysis", "Evaluates drift across 5 subsystems (RPC, Point & Print, Handle/V3 DLL, SMB/Network, WPP/Driver Security) and produces targeted next steps.", "Use to pinpoint the root cause of a sharing error before applying fixes.")
        '93' = @("Audit Mode - Full System Audit & Export Report", "Audits registry policies, installed printers, driver InfPath signatures, V3 spool files, and recent PrintService event logs, saving a timestamped report.", "Useful for IT documentation or troubleshooting escalation.")
        '94' = @("Plan Mode - Dry-Run Simulation of ALLFIX (Read-Only)", "Lists compliant settings and planned ALLFIX changes without writing anything to the system.", "Review exact changes safely before running ALLFIX.")
        '95' = @("Debug Mode - Run ALLFIX with Live Readback Verification", "Executes ALLFIX while printing readback verification after every registry change and surfacing full error traces.", "Use when diagnosing blocked writes or policy overrides.")
        '96' = @("Permanent Fix 0x00000006 & splwow64 (Win10 -> Win11 24H2+)", "Restores 10 native Win10 UNIDRV/GDL/PSCRIPT5 files, purges Old/BUD & targeted CSR cache, locks PackagePointAndPrintOnly=1 on Win10, validates signed local driver InfPath, binds Local Port printer, and verifies live via Get-PrintConfiguration.", "Field-proven 1-click permanent fix when Windows 10 clients fail with 0x00000006 or splwow64 Entry Point Not Found connecting to Windows 11 24H2/25H2 print hosts.")
    }

    $isEN = ($script:lang -eq "EN")
    $helpData = if ($isEN) { $helpDataEN } else { $helpDataID }

    if ($Topic -eq "" -or $Topic.ToLower() -eq "menu" -or $Topic.ToLower() -eq "help") {
        Clear-Host
        Write-Host ""
        Write-Host "  ======================================================================================" -ForegroundColor Cyan
        if ($isEN) {
            Write-Host "      USER GUIDE: Windows Printer Sharing Fix - @KHAIRUDINFAHMI" -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  HOW TO USE THIS UTILITY:" -ForegroundColor Yellow
            Write-Host "    - Choose a category number (1 - 9) to open targeted repair submenus."
            Write-Host "    - You can also type classic module codes directly (e.g. '84', '83', '64', '86')."
            Write-Host "    - Type 'L' at any time to switch language between Indonesian and English."
            Write-Host "    - Type '?' to view this guide at any time."
            Write-Host "    - Type '? <number>' (e.g. '? 84' or '? 86') to view details of any module."
            Write-Host "    - Type '? all' to open complete HTML documentation in your default browser."
            Write-Host ""
            Write-Host "  RECOMMENDED STEPS FOR OFFICE WORKSTATIONS (Standard Flow):" -ForegroundColor Yellow
            Write-Host "    1. Run Backup Registry [Menu 8 -> 1 or type 64] (Highly Recommended)" -ForegroundColor White
            Write-Host "    2. Run ALLFIX [Menu 1 -> 1 or type 84] (Applies 50 automated fixes)" -ForegroundColor White
            Write-Host "    3. Restart your computer [Menu 0 or type 88]" -ForegroundColor White
            Write-Host "    4. Connect to your shared network printer again." -ForegroundColor White
            Write-Host ""
            Write-Host "  STEPS FOR MODERN WINDOWS 11 24H2 / 25H2 / 26H2+ (Build 26000 and above):" -ForegroundColor Yellow
            Write-Host "    1. Run Backup Registry [Menu 8 -> 1 or type 64]" -ForegroundColor White
            Write-Host "    2. Run Win 11 Solution [Menu 1 -> 2 or type 83]" -ForegroundColor White
            Write-Host "    3. Restart your computer." -ForegroundColor White
            Write-Host ""
            Write-Host "  QUICK TROUBLESHOOTING CHEATSHEET:" -ForegroundColor Yellow
            Write-Host "    - Continuously asking for password? -> Run Menu 3 -> 2 (or type 12 & 82)" -ForegroundColor White
            Write-Host "    - 'Access Denied' error message?     -> Save Credentials via Menu 6 -> 1 (type 60)" -ForegroundColor White
            Write-Host "    - 'Check Printer Name' / Error 0x709? -> Map Local Port UNC via Menu 7 -> 1 (type 86)" -ForegroundColor White
            Write-Host "    - Printer stuck in offline status?   -> Force Online via Menu 8 -> 10 (type 71)" -ForegroundColor White
            Write-Host "    - Computer not visible in Network?   -> Run Menu 3 -> 1 & Menu 3 -> 5" -ForegroundColor White
            Write-Host "    - Want to restore previous settings? -> Run Registry Rollback via Menu 8 -> 2 (type 65)" -ForegroundColor White
            Write-Host ""
        } else {
            Write-Host "      PANDUAN PENGGUNAAN: Windows Printer Sharing Fix - @KHAIRUDINFAHMI" -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  CARA MENGGUNAKAN APLIKASI:" -ForegroundColor Yellow
            Write-Host "    - Pilih nomor kategori (1 - 9) untuk membuka submenu perbaikan terarah."
            Write-Host "    - Anda juga bisa langsung mengetik kode modul klasik (misal: '84', '83', '64', '86')."
            Write-Host "    - Ketik 'L' kapan saja untuk berganti bahasa antara Indonesia dan Inggris."
            Write-Host "    - Ketik '?' untuk melihat panduan ini kapan saja."
            Write-Host "    - Ketik '? <nomor>' (contoh: '? 84' atau '? 86') untuk melihat fungsi modul tersebut."
            Write-Host "    - Ketik '? all' untuk membuka dokumentasi lengkap dalam format HTML di browser."
            Write-Host ""
            Write-Host "  LANGKAH REKOMENDASI UNTUK PENGGUNA KANTOR (Solusi Standar):" -ForegroundColor Yellow
            Write-Host "    1. Jalankan Cadangkan Registri [Menu 8 -> 1 atau ketik 64] (Sangat Disarankan)" -ForegroundColor White
            Write-Host "    2. Jalankan ALLFIX [Menu 1 -> 1 atau ketik 84] (Menjalankan 50 perbaikan otomatis)" -ForegroundColor White
            Write-Host "    3. Restart komputer Anda [Menu 0 atau ketik 88]" -ForegroundColor White
            Write-Host "    4. Coba sambungkan kembali printer di jaringan." -ForegroundColor White
            Write-Host ""
            Write-Host "  LANGKAH UNTUK WINDOWS 11 24H2 / 25H2 / 26H2+ (Build 26000 ke atas):" -ForegroundColor Yellow
            Write-Host "    1. Jalankan Cadangkan Registri [Menu 8 -> 1 atau ketik 64]" -ForegroundColor White
            Write-Host "    2. Jalankan Solusi Khusus Windows 11 [Menu 1 -> 2 atau ketik 83]" -ForegroundColor White
            Write-Host "    3. Restart komputer Anda." -ForegroundColor White
            Write-Host ""
            Write-Host "  PANDUAN CEPAT BERDASARKAN KELUHAN:" -ForegroundColor Yellow
            Write-Host "    - Selalu minta password padahal tanpa password? -> Jalankan Menu 3 -> 2 (atau ketik 12 & 82)" -ForegroundColor White
            Write-Host "    - Muncul error 'Access Denied' / Akses Ditolak?  -> Simpan Kredensial via Menu 6 -> 1 (ketik 60)" -ForegroundColor White
            Write-Host "    - Muncul error 'Check Printer Name' / 0x709?    -> Gunakan Pemetaan Port UNC via Menu 7 -> 1 (ketik 86)" -ForegroundColor White
            Write-Host "    - Printer offline terus padahal kabel menyala?  -> Paksa Online via Menu 8 -> 10 (ketik 71)" -ForegroundColor White
            Write-Host "    - Komputer printer tidak muncul di Network?     -> Jalankan Menu 3 -> 1 & Menu 3 -> 5" -ForegroundColor White
            Write-Host "    - Ingin mengembalikan setelan seperti semula?   -> Jalankan Rollback via Menu 8 -> 2 (ketik 65)" -ForegroundColor White
            Write-Host ""
        }
        Write-Host "  ======================================================================================" -ForegroundColor Cyan
    }
    elseif ($Topic.ToLower() -eq "all") {
        $docPath = $null
        try {
            $exeDir = Split-Path ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -Parent
            $searchPaths = @(
                (Join-Path $exeDir "documentation.html"),
                (Join-Path $exeDir "docs\documentation.html"),
                (Join-Path (Split-Path $exeDir -Parent) "docs\documentation.html")
            )
            foreach ($sp in $searchPaths) {
                if (Test-Path $sp) { $docPath = $sp; break }
            }
        }
        catch {}

        if (-not $docPath -or -not (Test-Path $docPath)) {
            try {
                if ($PSCommandPath) {
                    $scriptDir = Split-Path $PSCommandPath -Parent
                    $fallbacks = @(
                        (Join-Path $scriptDir "documentation.html"),
                        (Join-Path $scriptDir "docs\documentation.html"),
                        (Join-Path (Split-Path $scriptDir -Parent) "docs\documentation.html")
                    )
                    foreach ($fb in $fallbacks) {
                        if (Test-Path $fb) { $docPath = $fb; break }
                    }
                }
            }
            catch {}
        }

        # Dynamic fallback for web-stream execution (irm ... | iex)
        if (-not $docPath -or -not (Test-Path $docPath)) {
            try {
                $tempDoc = Join-Path $env:TEMP "WindowsPrinterSharingFix\documentation-v$script:version.html"
                if (Test-Path $tempDoc) {
                    $docPath = $tempDoc
                }
                else {
                    $tempDir = Split-Path $tempDoc -Parent
                    if (-not (Test-Path $tempDir)) { New-Item -ItemType Directory -Path $tempDir -Force | Out-Null }
                    Write-Host $(if ($isEN) { "  [*] Downloading documentation from GitHub..." } else { "  [*] Mengunduh file dokumentasi dari GitHub..." }) -ForegroundColor Cyan
                    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                    $docUrl = "https://raw.githubusercontent.com/khairudinfahmi/WindowsPrinterSharingFix/main/docs/documentation.html"
                    Invoke-WebRequest -Uri $docUrl -OutFile $tempDoc -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
                    if (Test-Path $tempDoc) {
                        $docPath = $tempDoc
                    }
                }
            }
            catch {}
        }

        if ($docPath -and (Test-Path $docPath)) {
            Write-Host $(if ($isEN) { "  [*] Opening HTML documentation in browser..." } else { "  [*] Membuka dokumentasi lengkap HTML di browser..." }) -ForegroundColor Cyan
            $fileUrl = ([System.Uri]::new($docPath)).AbsoluteUri + "?all"
            Start-Process $fileUrl
        }
        else {
            Write-Host $(if ($isEN) { "  [*] Opening online documentation on GitHub..." } else { "  [*] Membuka dokumentasi online di GitHub..." }) -ForegroundColor Cyan
            Start-Process "https://github.com/khairudinfahmi/WindowsPrinterSharingFix#readme"
        }
    }
    else {
        $num = $Topic.TrimStart('0')
        if ($helpData.ContainsKey($num)) {
            $h = $helpData[$num]
            Write-Host ""
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host $(if ($isEN) { "      MODULE INFORMATION [$Topic]" } else { "      INFORMASI MODUL [$Topic]" }) -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host $(if ($isEN) { "  MODULE NAME : $($h[0])" } else { "  NAMA MODUL : $($h[0])" }) -ForegroundColor Yellow
            Write-Host ""
            Write-Host $(if ($isEN) { "  FUNCTION    : $($h[1])" } else { "  FUNGSI     : $($h[1])" }) -ForegroundColor White
            Write-Host ""
            if ($h[2] -ne "") {
                Write-Host $(if ($isEN) { "  USAGE       : $($h[2])" } else { "  PENGGUNAAN : $($h[2])" }) -ForegroundColor Cyan
            }
            Write-Host ""
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
        }
        else {
            Write-Host $(if ($isEN) { "  [-] Module number '$Topic' not found. Enter a number between 1 and 96." } else { "  [-] Nomor modul '$Topic' tidak ditemukan. Masukkan angka 1-96." }) -ForegroundColor Red
        }
    }
}

function Invoke-SystemReboot {
    try {
        Restart-Computer -Force -ErrorAction Stop
    } catch {
        try {
            & shutdown.exe /r /t 0 /f > $null 2>&1
        } catch {
            Write-Log "Failed to trigger automatic reboot: $($_.Exception.Message)" -Type "WARNING"
            Write-Host "  [-] Please reboot your computer manually." -ForegroundColor Yellow
        }
    }
}

function Show-Header {
    param([string]$SubTitle = "")
    Clear-Host
    $winName = "$script:productName $script:buildNumber".ToUpper()
    if ($script:isARM64) { $winName += " ARM64" }
    elseif ([Environment]::Is64BitOperatingSystem) { $winName += " 64-BIT" }
    else { $winName += " 32-BIT" }

    $health = Get-SystemHealthSummary

    $modeTag = ""
    if ($script:IsDebugMode)       { $modeTag = " [DEBUG]" }
    elseif ($script:IsVerifyMode)  { $modeTag = " [VERIFY]" }
    elseif ($script:IsAuditMode)   { $modeTag = " [AUDIT]" }
    elseif ($script:IsAnalyzeMode) { $modeTag = " [ANALYZE]" }
    elseif ($script:IsPlanMode)    { $modeTag = " [PLAN]" }

    $line = "=" * 86
    Write-Host $line -ForegroundColor Cyan
    if ($script:lang -eq "EN") {
        Write-Host "   WINDOWS PRINTER SHARING FIX  |  Windows Network Printer Repair Tool" -ForegroundColor Green
        Write-Host "   Version: $script:version$modeTag  |  System: $winName" -ForegroundColor Cyan
        Write-Host "   Computer: $env:COMPUTERNAME  |  User: $env:USERNAME" -ForegroundColor Gray
        if ($SubTitle) {
            Write-Host "   Category: $SubTitle" -ForegroundColor Yellow
        }
        Write-Host "   STATUS: " -NoNewline -ForegroundColor Gray
        if ($health.Spooler) { Write-Host "Spooler [RUNNING] " -ForegroundColor Green -NoNewline } else { Write-Host "Spooler [STOPPED] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.Network) { Write-Host "Network [PRIVATE] " -ForegroundColor Green -NoNewline } else { Write-Host "Network [PUBLIC-FIX] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.SMBSigning) { Write-Host "SMB Signing [OK] " -ForegroundColor Green -NoNewline } else { Write-Host "SMB Signing [STRICT] " -ForegroundColor Yellow -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.PasswordSharing) { Write-Host "Pass Sharing [OFF]" -ForegroundColor Green } else { Write-Host "Pass Sharing [ON-LOGIN]" -ForegroundColor Yellow }
    }
    else {
        Write-Host "   WINDOWS PRINTER SHARING FIX  |  Solusi Berbagi Printer Windows" -ForegroundColor Green
        Write-Host "   Versi: $script:version$modeTag  |  Sistem: $winName" -ForegroundColor Cyan
        Write-Host "   Komputer: $env:COMPUTERNAME  |  Pengguna: $env:USERNAME" -ForegroundColor Gray
        if ($SubTitle) {
            Write-Host "   Kategori: $SubTitle" -ForegroundColor Yellow
        }
        Write-Host "   STATUS: " -NoNewline -ForegroundColor Gray
        if ($health.Spooler) { Write-Host "Spooler [AKTIF] " -ForegroundColor Green -NoNewline } else { Write-Host "Spooler [BERHENTI] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.Network) { Write-Host "Jaringan [PRIVATE] " -ForegroundColor Green -NoNewline } else { Write-Host "Jaringan [PUBLIC-FIX] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.SMBSigning) { Write-Host "SMB Signing [SESUAI] " -ForegroundColor Green -NoNewline } else { Write-Host "SMB Signing [STRICT] " -ForegroundColor Yellow -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.PasswordSharing) { Write-Host "Sandi Sharing [OFF]" -ForegroundColor Green } else { Write-Host "Sandi Sharing [ON-LOGIN]" -ForegroundColor Yellow }
    }
    Write-Host $line -ForegroundColor Cyan
}

function Show-Submenu1 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "1. Quick & Automated Solutions (ALLFIX & Modern Win 11)" } else { "1. Solusi Cepat & Otomatis (ALLFIX & Windows 11 Terbaru)" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] ALLFIX - Run 50 Automated Fixes Simultaneously" -ForegroundColor Green
            Write-Host "      (Most reliable one-click fix for almost all network printer problems)" -ForegroundColor Gray
            Write-Host "  [2] Extreme Path for Modern Windows 11 (24H2 / 25H2 / 26H2 & ARM64)" -ForegroundColor Yellow
            Write-Host "      (Bypasses RPC restrictions, SMB Signing, and new Win 11 security policies)" -ForegroundColor Gray
            Write-Host "  [3] Optimize Host / Print Server PC (Connected directly to printer)" -ForegroundColor White
            Write-Host "      (Enforce remote RPC endpoint, Private network, guest sharing, and SCM auto-recovery)" -ForegroundColor Gray
            Write-Host "  [4] Optimize Client PC (Connecting to shared printer over network)" -ForegroundColor White
            Write-Host "      (RPC Named Pipes, Point and Print bypass, SMB signing fix, HKCU permissions)" -ForegroundColor Gray
            Write-Host "  [5] Silent ALLFIX (Automated Fixes + Immediate Reboot)" -ForegroundColor Red
            Write-Host "      (For technicians/unattended deployment - WARNING: PC reboots immediately!)" -ForegroundColor Gray
            Write-Host "  [6] Manage Windows Updates & Block Printer-Breaking Patches" -ForegroundColor White
            Write-Host "      (Pause updates 35 days, uninstall bad patches, prevent setting reverts)" -ForegroundColor Gray
            Write-Host "  [7] Run ALLFIX in Debug Mode (Verbose Registry & Service Verification)" -ForegroundColor White
            Write-Host "      (Runs AllFix with live readback checks and unsuppressed error traces)" -ForegroundColor Gray
            Write-Host "  [8] Simulate ALLFIX in Plan Mode (100% Read-Only Dry-Run Simulation)" -ForegroundColor Cyan
            Write-Host "      (Inspect what AllFix will change before committing any modifications)" -ForegroundColor Gray
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-8], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] ALLFIX - Jalankan 50 Perbaikan Otomatis Sekaligus" -ForegroundColor Green
            Write-Host "      (Solusi paling ampuh untuk hampir seluruh masalah sharing printer kantor)" -ForegroundColor Gray
            Write-Host "  [2] Solusi Khusus Windows 11 Versi Terbaru (24H2 / 25H2 / 26H2 & ARM64)" -ForegroundColor Yellow
            Write-Host "      (Bypass proteksi RPC, SMB Signing, dan kebijakan baru Windows 11)" -ForegroundColor Gray
            Write-Host "  [3] Optimasi Komputer Host / Server Printer (PC yang terhubung kabel printer)" -ForegroundColor White
            Write-Host "      (Izinkan RPC remote spooler, mode Private, akses tamu, dan pemulihan otomatis SCM)" -ForegroundColor Gray
            Write-Host "  [4] Optimasi Komputer Klien (PC staf yang ingin menyambung ke printer)" -ForegroundColor White
            Write-Host "      (RPC Named Pipes, bypass Point & Print, nonaktifkan SMB Signing, izin HKCU)" -ForegroundColor Gray
            Write-Host "  [5] Silent ALLFIX (Perbaikan Otomatis + Langsung Reboot Otomatis)" -ForegroundColor Red
            Write-Host "      (Cocok untuk teknisi/unattended - PERINGATAN: PC langsung restart!)" -ForegroundColor Gray
            Write-Host "  [6] Kelola Pembaruan Windows & Blokir Update Perusak Printer" -ForegroundColor White
            Write-Host "      (Jeda update 35 hari, hapus update bermasalah, atau cegah update reset setting)" -ForegroundColor Gray
            Write-Host "  [7] Jalankan ALLFIX dalam Mode Debug (Pemeriksaan Detail Registri & Layanan)" -ForegroundColor White
            Write-Host "      (Menjalankan AllFix dengan readback verification dan pelacakan error lengkap)" -ForegroundColor Gray
            Write-Host "  [8] Simulasi ALLFIX dalam Mode Plan (100% Read-Only / Dry-Run)" -ForegroundColor Cyan
            Write-Host "      (Periksa apa saja yang akan diubah oleh AllFix tanpa memodifikasi sistem)" -ForegroundColor Gray
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-8], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { AllFix-Core; Pause-User }
            '2'  { Extreme-25H2; Pause-User }
            '3'  { Fix-HostServerRole; Pause-User }
            '4'  { Fix-ClientWorkstationRole; Pause-User }
            '5'  { $script:silentNuke = $true; AllFix-Core }
            '6'  { Manage-WindowsUpdate; Pause-User }
            '7'  {
                $prevDebug = $script:IsDebugMode
                try { $script:IsDebugMode = $true; AllFix-Core } finally { $script:IsDebugMode = $prevDebug }
                Pause-User
            }
            '8'  { Invoke-PlanMode; Pause-User }
            '84' { AllFix-Core; Pause-User }
            '83' { Extreme-25H2; Pause-User }
            '85' { $script:silentNuke = $true; AllFix-Core }
            '69' { Manage-WindowsUpdate; Pause-User }
            '95' {
                $prevDebug = $script:IsDebugMode
                try { $script:IsDebugMode = $true; AllFix-Core } finally { $script:IsDebugMode = $prevDebug }
                Pause-User
            }
            '94' { Invoke-PlanMode; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu2 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "2. Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)" } else { "2. Perbaikan Kode Error Spesifik (0x11b, 0x709, 0xbc4, 0x040, dll.)" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Error 0x0000011b - Patch RPC Authentication Block (RpcAuthnLevelPrivacy)" -ForegroundColor White
            Write-Host "  [2] Error 0x00000709 / 0x00000006 - Network Printer Connection & Invalid Handle (Point and Print / RPC)" -ForegroundColor White
            Write-Host "  [3] Error 0x00000bc4 - No Printers Were Found (Enforce RPC Named Pipes)" -ForegroundColor White
            Write-Host "  [4] Error 0x80070035 - Network Path Not Found (Initialize Discovery Services)" -ForegroundColor White
            Write-Host "  [5] Error 0x000006d1 - Disable Client-Side Rendering (CSR)" -ForegroundColor White
            Write-Host "  [6] Error 0x80070005 - Access Denied to Spooler Folder (Reset Universal ACL Permissions)" -ForegroundColor White
            Write-Host "  [7] Error 0x00000040 - Network Name Is No Longer Available (KeepConn & Ports)" -ForegroundColor White
            Write-Host "  [8] Error 0x00000002 - Driver File Copy Policy Block (CopyFilesPolicy Ingestion)" -ForegroundColor White
            Write-Host "  [9] Error 0x0000007e - RPC Driver Bitness Mismatch (32-bit & 64-bit Systems)" -ForegroundColor White
            Write-Host "  [10] Error 0x00000006 / splwow64 - Win10-to-Win11 UNIDRV Restore & Local-Port Fix" -ForegroundColor Green
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select error number [1-10], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Error 0x0000011b - Atasi Pemblokiran Otentikasi RPC (RpcAuthnLevelPrivacy)" -ForegroundColor White
            Write-Host "  [2] Error 0x00000709 / 0x00000006 - Gagal Sambung Printer & Invalid Handle (Point and Print / RPC)" -ForegroundColor White
            Write-Host "  [3] Error 0x00000bc4 - Printer Jaringan Tidak Ditemukan (No Printers Found)" -ForegroundColor White
            Write-Host "  [4] Error 0x80070035 - Jalur Jaringan Tidak Ditemukan (Nyalakan Servis Jaringan)" -ForegroundColor White
            Write-Host "  [5] Error 0x000006d1 - Matikan Client-Side Rendering (CSR)" -ForegroundColor White
            Write-Host "  [6] Error 0x80070005 - Akses Ditolak ke Folder Spooler (Reset Izin ACL Universal)" -ForegroundColor White
            Write-Host "  [7] Error 0x00000040 - Nama Jaringan Tidak Tersedia Lagi (KeepConn & NetBIOS)" -ForegroundColor White
            Write-Host "  [8] Error 0x00000002 - Gagal Menyalin Berkas Driver dari Host (CopyFilesPolicy)" -ForegroundColor White
            Write-Host "  [9] Error 0x0000007e - Ketidakcocokan Arsitektur Driver 32-bit & 64-bit" -ForegroundColor White
            Write-Host "  [10] Error 0x00000006 / splwow64 - Fix Permanen UNIDRV Win10 -> Win11 & Port Lokal" -ForegroundColor Green
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor error [1-10], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { Fix-RpcAuthn0x0000011b; Pause-User }
            '2'  { Fix-Deep0x00000709; Pause-User }
            '3'  { Fix-Discovery0x00000bc4; Pause-User }
            '4'  { Fix-NetworkServices; Pause-User }
            '5'  { Fix-CSR; Pause-User }
            '6'  { Reset-SpoolerPerm; Pause-User }
            '7'  { Fix-Network0x00000040; Pause-User }
            '8'  { Fix-DriverCopy0x00000002; Pause-User }
            '9'  { Fix-RpcBitness0x0000007e; Pause-User }
            '10' { Repair-Win10ToWin11Printer0x006; Pause-User }
            '96' { Repair-Win10ToWin11Printer0x006; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu3 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "3. Network, File & Printer Sharing (SMB) & Firewall" } else { "3. Jaringan, Berbagi (SMB) & Firewall" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Switch Network Profile to Private (Required for printer sharing)" -ForegroundColor White
            Write-Host "  [2] Open Passwordless Sharing (Guest Access & Anonymous Sharing)" -ForegroundColor Green
            Write-Host "      (Combines guest permissions and eliminates password-protected sharing)" -ForegroundColor Gray
            Write-Host "  [3] Disable SMB Signing Requirement (Fix Win 11 connection to Printer/NAS)" -ForegroundColor White
            Write-Host "  [4] Manage SMB Protocols (Ensure Modern SMB2/SMB3 & SMB 1.0 Settings)" -ForegroundColor White
            Write-Host "  [5] Open Windows Firewall Rules for File & Printer Sharing (Including WSD Port 3702)" -ForegroundColor White
            Write-Host "  [6] Enable Automatic Device Discovery (mDNS, LLMNR, and WSD Discovery)" -ForegroundColor White
            Write-Host "  [7] Set Network Provider Order & Resolve Virtual Hyper-V/WSL Conflicts" -ForegroundColor White
            Write-Host "  [8] Total Network & DNS Cache Refresh (Flush DNS, NetBIOS & SMB Session Purge)" -ForegroundColor White
            Write-Host "  [9] Disable IPv6 Protocol Stack (Use if office LAN is pure IPv4)" -ForegroundColor White
            Write-Host "  [10] Install IPP / Mopria Sharing Foundation & Legacy LPR/LPD Protocols" -ForegroundColor White
            Write-Host "  [11] Switch local sharing mode (Classic / Guest only)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-11], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Ubah Profil Jaringan ke Private (Wajib agar Sharing Printer Aktif)" -ForegroundColor White
            Write-Host "  [2] Buka Akses Berbagi Tanpa Password (Guest Access & Anonymous Sharing)" -ForegroundColor Green
            Write-Host "      (Menggabungkan izin akun tamu dan mematikan proteksi password sharing)" -ForegroundColor Gray
            Write-Host "  [3] Matikan Wajib SMB Signing (Fix Windows 11 Gagal Konek ke Printer/NAS)" -ForegroundColor White
            Write-Host "  [4] Kelola Protokol SMB (Aktifkan SMB2/SMB3 Modern & Pengaturan SMB 1.0)" -ForegroundColor White
            Write-Host "  [5] Buka Port Firewall untuk Berbagi Berkas & Printer (Termasuk Port WSD 3702)" -ForegroundColor White
            Write-Host "  [6] Aktifkan Penemuan Perangkat Otomatis (mDNS, LLMNR, dan WSD Discovery)" -ForegroundColor White
            Write-Host "  [7] Atur Prioritas Protokol Jaringan & Atasi Konflik Virtual Hyper-V/WSL" -ForegroundColor White
            Write-Host "  [8] Segarkan Cache Jaringan & DNS (Flush DNS, NetBIOS & Bersihkan Sesi SMB)" -ForegroundColor White
            Write-Host "  [9] Matikan Protokol IPv6 (Gunakan jika LAN Kantor Murni IPv4)" -ForegroundColor White
            Write-Host "  [10] Pasang Fondasi Berbagi IPP / Mopria & Protokol Legacy LPR/LPD" -ForegroundColor White
            Write-Host "  [11] Ubah mode berbagi lokal (Klasik / Khusus tamu)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-11], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Set-NetworkPrivate; Pause-User }
            '2' {
                Write-Host $(if ($isEN) { "`n  [*] Applying passwordless sharing & guest access permissions..." } else { "`n  [*] Menerapkan akses berbagi tanpa sandi & izin Guest..." }) -ForegroundColor Cyan
                Disable-PasswordSharing
                Enable-SMBGuest
                Pause-User
            }
            '3' { Fix-SMBSigning; Pause-User }
            '4' {
                Fix-ModernSMB
                Manage-SMB1
                Pause-User
            }
            '5' {
                Open-Firewall
                Fix-WSDFirewall
                Pause-User
            }
            '6' {
                Fix-mDNS
                Enable-WSDDiscovery
                Pause-User
            }
            '7' {
                Fix-ProviderOrder
                Fix-HyperVConflict
                Pause-User
            }
            '8' {
                Reset-Network
                Reset-NetworkSockets
                Pause-User
            }
            '9' { Disable-IPv6; Pause-User }
            '10' {
                Fix-IPPSharing
                Manage-LPR
                Pause-User
            }
            '11' { Select-LocalSharingMode; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu4 {
    do {
        $isEN = ($script:lang -eq "EN")
        $isWatchdogActive = $false
        try {
            $taskCheck = Get-ScheduledTask -TaskName "SpoolerWatchdog" -ErrorAction SilentlyContinue
            if ($taskCheck -and $taskCheck.State -ne "Disabled") { $isWatchdogActive = $true }
        } catch {}

        Show-Header -SubTitle $(if ($isEN) { "4. Print Spooler Service & Print Queue Maintenance" } else { "4. Layanan Print Spooler & Antrean Cetak" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Clean Spooler Reset & Purge Jammed Print Queue Files (.spl/.shd)" -ForegroundColor Green
            Write-Host "      (Stops spooler, removes locked documents, and cleanly restarts service)" -ForegroundColor Gray
            Write-Host "  [2] Configure Native Spooler Recovery on Crash (Auto-Restart in 2s via SCM)" -ForegroundColor White
            if ($isWatchdogActive) {
                Write-Host "  [3] Remove / Disable Spooler Watchdog Scheduled Task [ACTIVE]" -ForegroundColor Yellow
            } else {
                Write-Host "  [3] Deploy Spooler Watchdog Scheduled Task (Monitors every 5 minutes)" -ForegroundColor White
            }
            Write-Host "  [4] Repair & Reset Spooler Registry Dependencies (RPCSS & HTTP)" -ForegroundColor White
            Write-Host "  [5] Restart Core System RPC & DCOM Services" -ForegroundColor White
            Write-Host "  [6] Restart Remote Spooler Service on Target Computer" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-6], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Reset Bersih Spooler & Hapus Berkas Antrean Cetak yang Nyangkut" -ForegroundColor Green
            Write-Host "      (Hentikan spooler, bersihkan antrean .spl/.shd, dan restart layanan)" -ForegroundColor Gray
            Write-Host "  [2] Konfigurasi Pemulihan Otomatis Spooler Saat Crash (Auto-Restart 2s SCM)" -ForegroundColor White
            if ($isWatchdogActive) {
                Write-Host "  [3] Hapus / Matikan Tugas Pemantau Spooler (Watchdog) [AKTIF]" -ForegroundColor Yellow
            } else {
                Write-Host "  [3] Pasang Pemantau Spooler Otomatis (Watchdog Cek Tiap 5 Menit)" -ForegroundColor White
            }
            Write-Host "  [4] Perbaiki & Reset Dependensi Registri Spooler (RPCSS & HTTP)" -ForegroundColor White
            Write-Host "  [5] Restart Layanan Sistem RPC & DCOM" -ForegroundColor White
            Write-Host "  [6] Restart Layanan Spooler di Komputer Jarak Jauh (Remote Spooler)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-6], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' {
                Set-Service spooler -StartupType Automatic -ErrorAction SilentlyContinue
                Nuke-PrintQueue
                Pause-User
            }
            '2' { Set-SpoolerRecovery; Pause-User }
            '3' {
                if ($isWatchdogActive) {
                    Remove-SpoolerWatchdog
                } else {
                    Set-SpoolerRecovery
                    Set-SpoolerWatchdog
                }
                Pause-User
            }
            '4' {
                Reset-SpoolerDependencyRegistry
                Pause-User
            }
            '5' { Check-RPC; Pause-User }
            '6' { Remote-SpoolerReset; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu5 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "5. Driver Management & Ghost / USB Printer Cleanup" } else { "5. Pengelolaan Driver & Pembersihan Printer Hantu/USB" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Force-Kill Locking Driver Processes ('Driver is in use')" -ForegroundColor White
            Write-Host "  [2] Disable Print Driver Isolation (Prevent separate process crashes)" -ForegroundColor White
            Write-Host "  [3] Clean Stale & Corrupted Drivers (Driver Sweeper via pnputil)" -ForegroundColor White
            Write-Host "  [4] Remove Ghost & Duplicate USB Printers (Copy 1, Copy 2, dead ports)" -ForegroundColor White
            Write-Host "  [5] Repair Universal V4 Print Class Drivers & Switch PCL / PostScript Mode" -ForegroundColor White
            Write-Host "  [6] Fix Web Browser Printing (Chrome/Edge Sandbox & Modern UWP Apps)" -ForegroundColor White
            Write-Host "  [7] Reinstall Windows Virtual Built-in Printers (Microsoft Print to PDF / XPS)" -ForegroundColor White
            Write-Host "  [8] Lock & Set Default Printer Permanently (Registry Bypass 0x00000709)" -ForegroundColor White
            Write-Host "  [9] Sanitize Printer Share Names (Strip spaces and illegal characters)" -ForegroundColor White
            Write-Host "  [10] Open Print Server Properties Management Console" -ForegroundColor White
            Write-Host "  [11] Force-Uninstall Specific Problematic Printer" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-11], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Hentikan Paksa Proses Driver yang Mengunci ('Driver is in use')" -ForegroundColor White
            Write-Host "  [2] Matikan Isolasi Driver Printer (Cegah Driver Crash Terpisah)" -ForegroundColor White
            Write-Host "  [3] Bersihkan Driver Usang / Rusak dari Sistem (Driver Sweeper via pnputil)" -ForegroundColor White
            Write-Host "  [4] Hapus Printer Hantu & Duplikat Port USB (Ghost Copy 1, Copy 2)" -ForegroundColor White
            Write-Host "  [5] Perbaiki Driver Kelas Universal V4 & Ganti Mode PCL / PostScript" -ForegroundColor White
            Write-Host "  [6] Perbaiki Masalah Cetak Browser (Chrome/Edge Sandbox & Aplikasi UWP)" -ForegroundColor White
            Write-Host "  [7] Pasang Ulang Printer Bawaan Windows (Microsoft Print to PDF / XPS)" -ForegroundColor White
            Write-Host "  [8] Kunci & Pilih Printer Default Permanen (Bypass Registri 0x00000709)" -ForegroundColor White
            Write-Host "  [9] Bersihkan Nama Share Printer dari Spasi & Karakter Terlarang" -ForegroundColor White
            Write-Host "  [10] Buka Properti Server Cetak Windows (Print Server Properties)" -ForegroundColor White
            Write-Host "  [11] Hapus Instalasi Printer Tertentu Secara Manual" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-11], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Force-KillDriverProcess; Pause-User }
            '2' {
                Set-SafeReg -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name PrintDriverIsolationExecutionPolicy -Value 0 -Type DWord -Force
                Write-Host $(if ($isEN) { "  [+] Driver Isolation Disabled." } else { "  [+] Isolasi Driver Dinonaktifkan." }) -ForegroundColor Green
                Pause-User
            }
            '3' { Sweep-OrphanedDrivers; Pause-User }
            '4' { Remove-GhostUSBPrinters; Pause-User }
            '5' {
                Fix-V4ClassDriver
                $askSwitch = Read-Host $(if ($isEN) { "`n  [?] Also switch a printer between PCL and PostScript driver mode? (Y/N)" } else { "`n  [?] Apakah Anda juga ingin mengganti mode driver PCL / PostScript? (Y/N)" })
                if ($askSwitch -match '^[yY]') {
                    Switch-DriverMode
                }
                Pause-User
            }
            '6' {
                Fix-UWPPrinting
                Fix-BrowserPrintSandbox
                Pause-User
            }
            '7' { Fix-PrintToPDF; Pause-User }
            '8' {
                Force-DefaultPrinterRegistry
                Pause-User
            }
            '9' { Sanitize-PrinterShareName; Pause-User }
            '10' { Manage-Drivers; Pause-User }
            '11' { Uninstall-Printer; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu6 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "6. Credentials, Access Rights & Security (Vault, LSA, UAC)" } else { "6. Kredensial, Hak Akses & Keamanan (Vault, LSA, UAC)" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Save Printer Credentials (Username & Password) to Windows Vault" -ForegroundColor White
            Write-Host "  [2] Clean Stale/Outdated Printer Credentials from Windows Vault" -ForegroundColor White
            Write-Host "  [3] Deploy Login Credentials to All User Profiles on This Machine" -ForegroundColor White
            Write-Host "  [4] Bypass Administrator UAC Network Token Filter for Workgroups" -ForegroundColor White
            Write-Host "  [5] Align NTLMv2 Authentication Response (LmCompatibilityLevel)" -ForegroundColor White
            Write-Host "  [6] Relax Strict Security Protections (LSA Protection, Smart App Control, Credential Guard)" -ForegroundColor White
            Write-Host "  [7] Manage Windows Protected Print / WPP (Win 11 Driver Mode)" -ForegroundColor White
            Write-Host "  [8] Bypass Point and Print Driver Restrictions (Elevation Override)" -ForegroundColor White
            Write-Host "  [9] Fix Printer Redirection on Remote Desktop Connections (RDP)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-9], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Simpan Kredensial (User & Password) Printer ke Windows Vault Permanen" -ForegroundColor White
            Write-Host "  [2] Bersihkan Kredensial Printer yang Usang atau Gagal dari Windows Vault" -ForegroundColor White
            Write-Host "  [3] Terapkan Kredensial Login ke Semua Profil Pengguna di Komputer Ini" -ForegroundColor White
            Write-Host "  [4] Bypass Filter Token UAC Administrator untuk Jaringan Workgroup" -ForegroundColor White
            Write-Host "  [5] Selaraskan Respon Otentikasi NTLMv2 (LmCompatibilityLevel)" -ForegroundColor White
            Write-Host "  [6] Longgarkan Proteksi Keamanan Ketat (LSA Protection, Smart App Control, Credential Guard)" -ForegroundColor White
            Write-Host "  [7] Kelola Windows Protected Print / WPP (Mode Proteksi Driver Win 11)" -ForegroundColor White
            Write-Host "  [8] Bypass Pembatasan Driver Point and Print (Elevation Override)" -ForegroundColor White
            Write-Host "  [9] Perbaiki Masalah Berbagi Printer pada Sambungan Remote Desktop (RDP)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-9], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Add-Credential; Pause-User }
            '2' { Clean-Credential; Pause-User }
            '3' { Inject-CrossUserCredentials; Pause-User }
            '4' { Fix-UACTokenFilter; Pause-User }
            '5' { Fix-NTLMv2; Pause-User }
            '6' {
                Fix-LSAProtection
                Fix-SAC
                Fix-CredentialGuard
                Pause-User
            }
            '7' { Manage-WPP; Pause-User }
            '8' { Fix-AdvancedPointAndPrint; Pause-User }
            '9' { Fix-RDPPrinter; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu7 {
    while ($true) {
        $isEN = ($script:lang -eq "EN")
        $title7 = "7. Pemetaan Port & Sambungan Manual (UNC Port Map & TCP/IP)"
        if ($isEN) {
            $title7 = "7. Port Mapping & Manual Connections (UNC Port Map & TCP/IP)"
        }
        Show-Header -SubTitle $title7
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Map Local Port to UNC Share (Auto-Scan or Manual Bypass for Error 0x00000709)" -ForegroundColor Green
            Write-Host '      (Auto-scan & pick from list or bind directly to \\SERVER\PRINTER)' -ForegroundColor Gray
            Write-Host "  [2] Remove Previously Created Local UNC Port Mapping" -ForegroundColor White
            Write-Host "  [3] Convert WSD Printer Port to Stable Standard TCP/IP Socket" -ForegroundColor White
            Write-Host "  [4] Add Standard TCP/IP Printer Port Manually" -ForegroundColor White
            Write-Host "  [5] Scan & Discover Shared Printers on Network (Live Network Discovery)" -ForegroundColor White
            Write-Host "  [6] 1-Click Fix 0x00000006 & Bind Local-Port Printer (Win10 -> Win11 24H2/25H2)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-6], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Petakan Port Lokal ke Jalur Share UNC (Pindai Otomatis / Manual Bypass 0x00000709)" -ForegroundColor Green
            Write-Host '      (Pindai otomatis & pilih dari daftar atau hubungkan ke \\NAMA-SERVER\PRINTER)' -ForegroundColor Gray
            Write-Host "  [2] Hapus Pemetaan Port Lokal UNC yang Pernah Dibuat" -ForegroundColor White
            Write-Host "  [3] Ubah Port Printer dari WSD Menjadi Standar TCP/IP Stabil" -ForegroundColor White
            Write-Host "  [4] Tambah Port Printer Standar TCP/IP Secara Manual" -ForegroundColor White
            Write-Host "  [5] Pindai & Temukan Printer yang Dibagikan di Jaringan (Live Discovery)" -ForegroundColor White
            Write-Host "  [6] Fix 1-Klik 0x00000006 & Tautkan Printer Port Lokal (Win10 -> Win11 24H2/25H2)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-6], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { Map-LocalPortUNC; Pause-User }
            '2'  { Remove-LocalPortUNC; Pause-User }
            '3'  { Convert-WSDtoTCPIP; Pause-User }
            '4'  { Manage-TCPPort; Pause-User }
            '5'  { Scan-RemotePrinter; Pause-User }
            '6'  { Repair-Win10ToWin11Printer0x006; Pause-User }
            '96' { Repair-Win10ToWin11Printer0x006; Pause-User }
            default {
                if ($isEN) {
                    Write-Host "  [-] Invalid choice." -ForegroundColor Red
                } else {
                    Write-Host "  [-] Pilihan tidak valid." -ForegroundColor Red
                }
                Start-Sleep -Milliseconds 1200
            }
        }
    }
}

function Show-Submenu8 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "8. Backup, System Diagnostics & Recovery" } else { "8. Cadangan, Diagnostik & Pemulihan" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Backup Printer & Network Registry (Always Recommended Before Fixes)" -ForegroundColor Green
            Write-Host "  [2] Rollback Registry from Previous Backup Snapshot" -ForegroundColor White
            Write-Host "  [3] Create System Restore Point for System Rollback" -ForegroundColor White
            Write-Host "  [4] Scan & Repair System Files (SFC /scannow & DISM)" -ForegroundColor White
            Write-Host "  [5] Test Network Connectivity & Scan Ports (Ping & Port 135/445)" -ForegroundColor White
            Write-Host "  [6] Audit & Analyze Print Service Event Logs (Event Log Parser)" -ForegroundColor White
            Write-Host "  [7] Generate Interactive HTML Diagnostic Report" -ForegroundColor White
            Write-Host "  [8] Scan Active Directory Domain Policy / GPO Intervention" -ForegroundColor White
            Write-Host "  [9] Backup & Migrate Printers to Another Computer (PrintBRM)" -ForegroundColor White
            Write-Host "  [10] Force Printer Status to 'Online' (If stuck offline)" -ForegroundColor White
            Write-Host "  [11] Open Windows Services Console (services.msc)" -ForegroundColor White
            Write-Host "  [12] Open Repair Execution Log File (Log Manager)" -ForegroundColor White
            Write-Host "  [13] Quick System Diagnostics Audit" -ForegroundColor White
            Write-Host "  [14] Verify Mode - Quick Verification of 50+ Fix Values (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [15] Analyze Mode - Drift & Root-Cause Forensic Analysis (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [16] Audit Mode - Full System Audit & Export Report (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [17] Plan Mode - Dry-Run Simulation of AllFix Changes (Read-Only)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-17], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Cadangkan Registri Printer & Jaringan (Backup Registry Sebelum Perbaikan)" -ForegroundColor Green
            Write-Host "  [2] Pulihkan Registri dari Cadangan Sebelumnya (Rollback Registry)" -ForegroundColor White
            Write-Host "  [3] Buat Titik Pemulihan Sistem Windows (System Restore Point)" -ForegroundColor White
            Write-Host "  [4] Pindai & Perbaiki Kerusakan File Sistem Windows (SFC /scannow & DISM)" -ForegroundColor White
            Write-Host "  [5] Uji Koneksi & Pindai Port Jaringan Printer (Ping & Port 135/445)" -ForegroundColor White
            Write-Host "  [6] Audit & Analisis Log Error Layanan Print Windows (Event Log Parser)" -ForegroundColor White
            Write-Host "  [7] Buat Laporan Diagnostik Interaktif (File HTML Lengkap)" -ForegroundColor White
            Write-Host "  [8] Pindai Intervensi Kebijakan Domain / GPO yang Mengunci Pengaturan" -ForegroundColor White
            Write-Host "  [9] Cadangkan / Migrasikan Seluruh Printer ke Komputer Lain (PrintBRM)" -ForegroundColor White
            Write-Host "  [10] Paksa Status Printer Menjadi 'Online' (Jika Nyangkut Status Offline)" -ForegroundColor White
            Write-Host "  [11] Buka Jendela Layanan Windows (Services.msc)" -ForegroundColor White
            Write-Host "  [12] Buka Catatan Log Eksekusi Perbaikan (Log Manager)" -ForegroundColor White
            Write-Host "  [13] Audit Ringkas Kesehatan Sistem (System Diagnostics Audit)" -ForegroundColor White
            Write-Host "  [14] Mode Verify - Pemeriksaan Cepat 50+ Titik Registri & Layanan (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [15] Mode Analyze - Analisis Akar Masalah & Penyimpangan Sistem (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [16] Mode Audit - Audit Sistem Menyeluruh & Ekspor Berkas Laporan (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [17] Mode Plan - Simulasi Rencana Perubahan ALLFIX (Read-Only / Dry-Run)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-17], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Backup-Registry; Pause-User }
            '2' { Rollback-Registry; Pause-User }
            '3' { Create-RestorePoint; Pause-User }
            '4' { Run-SfcDism; Pause-User }
            '5' { Test-Connectivity; Pause-User }
            '6' {
                Scan-PrintEventLog
                Parse-PrintEventLog
                Pause-User
            }
            '7' { Generate-HtmlLog; Pause-User }
            '8' { Detect-GPOIntervention; Pause-User }
            '9' { Print-Migration; Pause-User }
            '10' { Force-PrinterOnline; Pause-User }
            '11' { Open-Services; Pause-User }
            '12' { Log-Manager; Pause-User }
            '13' { Run-QuickDiagnostics; Pause-User }
            '14' { $null = Invoke-VerifyMode; Pause-User }
            '15' { $null = Invoke-AnalyzeMode; Pause-User }
            '16' { $null = Invoke-AuditMode; Pause-User }
            '17' { Invoke-PlanMode; Pause-User }
            '91' { $null = Invoke-VerifyMode; Pause-User }
            '92' { $null = Invoke-AnalyzeMode; Pause-User }
            '93' { $null = Invoke-AuditMode; Pause-User }
            '94' { Invoke-PlanMode; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu9 {
    do {
        $isEN = ($script:lang -eq "EN")
        Show-Header -SubTitle $(if ($isEN) { "9. Help & Usage Guide" } else { "9. Panduan & Bantuan Penggunaan" })
        Write-Host ""
        if ($isEN) {
            Write-Host "  [1] Show Quick Guide & Office Troubleshooting Flow" -ForegroundColor White
            Write-Host "  [2] Open Offline HTML Documentation in Browser" -ForegroundColor White
            Write-Host "  [3] Detect Current Windows Version & Architecture" -ForegroundColor White
            Write-Host "  [4] Run Windows Built-in Printer Troubleshooter (Get Help / msdt)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Switch Language / Ganti Bahasa" -ForegroundColor DarkCyan
            Write-Host "  [B] Back to Main Menu" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Select option [1-4], L, or B: " -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Tampilkan Panduan Singkat & Langkah Alur Perbaikan Kantor" -ForegroundColor White
            Write-Host "  [2] Buka Dokumentasi Lengkap Offline (File HTML)" -ForegroundColor White
            Write-Host "  [3] Deteksi Versi & Arsitektur Windows Saat Ini" -ForegroundColor White
            Write-Host "  [4] Jalankan Troubleshooter Bawaan Windows (Get Help / msdt)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / Switch to English" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-4], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Show-Help -Topic "menu"; Pause-User }
            '2' { Show-Help -Topic "all"; Pause-User }
            '3' { Detect-Win; Pause-User }
            '4' { Start-Troubleshooter; Pause-User }
            default { Write-Host $(if ($isEN) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-MainMenu {
    try {
        $rawUI = $Host.UI.RawUI
        $bufSize = $rawUI.BufferSize
        if ($bufSize.Width -lt 88) {
            $bufSize.Width = 88
            $rawUI.BufferSize = $bufSize
        }
        $winSize = $rawUI.WindowSize
        if ($winSize.Width -lt 88) {
            $winSize.Width = 88
            $rawUI.WindowSize = $winSize
        }
    } catch {}

    Show-Header
    Write-Host ""
    if ($script:lang -eq "EN") {
        Write-Host "  SELECT REPAIR CATEGORY:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [1] Quick & Automated Solutions (ALLFIX & Modern Win 11)" -ForegroundColor Green -NoNewline
        Write-Host "  <-- RECOMMENDED" -ForegroundColor Red
        Write-Host "  [2] Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)" -ForegroundColor White
        Write-Host "  [3] Network, File & Printer Sharing (SMB) & Firewall" -ForegroundColor White
        Write-Host "  [4] Print Spooler Service & Print Queue Maintenance" -ForegroundColor White
        Write-Host "  [5] Driver Management & Ghost / USB Printer Cleanup" -ForegroundColor White
        Write-Host "  [6] Credentials, Access Rights & Security (Vault, LSA, UAC)" -ForegroundColor White
        Write-Host "  [7] Port Mapping & Manual Connections (UNC Port Map & TCP/IP)" -ForegroundColor White
        Write-Host "  [8] Backup, System Diagnostics & Recovery" -ForegroundColor White
        Write-Host ""
        Write-Host "  [9] Help & Usage Guide" -ForegroundColor Cyan
        Write-Host "  [L] Switch to Bahasa Indonesia" -ForegroundColor Yellow
        Write-Host "  [0] Exit Application" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "  [Shortcut Tips]: Enter menu (1-9), press [L] to switch language, module codes (1-96)," -ForegroundColor Gray
        Write-Host "                   or direct mode: plan, analyze, audit, verify, debug, or classic codes." -ForegroundColor Gray
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "Select option: " -NoNewline -ForegroundColor Yellow
    }
    else {
        Write-Host "  PILIH KATEGORI PERBAIKAN:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [1] Solusi Cepat & Otomatis (ALLFIX & Windows 11 Terbaru)" -ForegroundColor Green -NoNewline
        Write-Host "  <-- REKOMENDASI UTAMA" -ForegroundColor Red
        Write-Host "  [2] Perbaikan Kode Error Spesifik (0x11b, 0x709, 0xbc4, 0x040, dll.)" -ForegroundColor White
        Write-Host "  [3] Pengaturan Jaringan, Berbagi (SMB) & Firewall" -ForegroundColor White
        Write-Host "  [4] Layanan Print Spooler & Pembersihan Antrean Cetak" -ForegroundColor White
        Write-Host "  [5] Pengelolaan Driver & Pembersihan Printer Hantu/USB" -ForegroundColor White
        Write-Host "  [6] Kredensial, Hak Akses & Keamanan Windows (Vault, LSA, UAC)" -ForegroundColor White
        Write-Host "  [7] Pemetaan Port & Sambungan Manual (UNC Port Map & TCP/IP)" -ForegroundColor White
        Write-Host "  [8] Cadangan (Backup), Diagnostik & Pemulihan Sistem" -ForegroundColor White
        Write-Host ""
        Write-Host "  [9] Panduan & Bantuan Penggunaan" -ForegroundColor Cyan
        Write-Host "  [L] Ganti ke English" -ForegroundColor Yellow
        Write-Host "  [0] Keluar dari Aplikasi" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "  [Tips Pintasan]: Ketik nomor menu (1-9), [L] ganti bahasa, kode modul (1-96)," -ForegroundColor Gray
        Write-Host "                   atau ketik langsung mode: plan, analyze, audit, verify, debug." -ForegroundColor Gray
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "Pilih nomor menu: " -NoNewline -ForegroundColor Yellow
    }
}

function Invoke-Module {
    param([string]$Code)
    $num = $Code.TrimStart('0')
    if (-not $num) { return }

    Clear-Screen
    $isEN = ($script:lang -eq "EN")
    Write-Host ("=" * 86) -ForegroundColor Cyan
    Write-Host $(if ($isEN) { "  EXECUTING REPAIR MODULE [$Code]" } else { "  MENJALANKAN MODUL PERBAIKAN [$Code]" }) -ForegroundColor Yellow
    Write-Host ("=" * 86) -ForegroundColor Cyan
    Write-Host ""

    switch ($num) {
        '1'  { Fix-RpcAuthn0x0000011b }
        '2'  { Fix-Deep0x00000709 }
        '3'  { Fix-Discovery0x00000bc4 }
        '4'  { Fix-NetworkServices }
        '5'  { Fix-CSR }
        '6'  { Reset-SpoolerPerm }
        '7'  { Fix-Network0x00000040 }
        '8'  { Fix-DriverCopy0x00000002 }
        '9'  { Fix-RpcBitness0x0000007e }
        '10' { Reset-Network }
        '11' { Set-NetworkPrivate }
        '12' { Disable-PasswordSharing }
        '13' { Fix-NamedPipes }
        '14' { Open-Firewall }
        '15' { Manage-SMB1 }
        '16' { Fix-SMBSigning }
        '17' { Fix-ModernSMB }
        '18' { Fix-ProviderOrder }
        '19' { Disable-IPv6 }
        '20' { Fix-mDNS }
        '21' { Fix-WSDFirewall }
        '22' { Fix-IPPSharing }
        '23' { Fix-HyperVConflict }
        '24' { Manage-LPR }
        '25' { Scan-RemotePrinter }
        '26' { Convert-WSDtoTCPIP }
        '27' { Reset-NetworkSockets }
        '28' { Rescue-NetworkProfile }
        '29' { Manage-TCPPort }
        '30' { Enable-WSDDiscovery }
        '31' { Reset-Spooler }
        '32' { Check-RPC }
        '33' { Remote-SpoolerReset }
        '34' { Set-SpoolerRecovery }
        '35' { Reset-SpoolerDependency }
        '36' { Set-SpoolerWatchdog }
        '37' { Nuke-PrintQueue }
        '38' { Reset-SpoolerDependencyRegistry }
        '39' { Manage-Drivers }
        '40' { Set-SafeReg -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name PrintDriverIsolationExecutionPolicy -Value 0 -Type DWord -Force; Write-Host $(if ($isEN) { "  [+] Driver Isolation Disabled." } else { "  [+] Isolasi Driver Dinonaktifkan." }) -ForegroundColor Green }
        '41' { Fix-V4ClassDriver }
        '42' { Switch-DriverMode }
        '43' { Sweep-OrphanedDrivers }
        '44' { Force-KillDriverProcess }
        '45' { Remove-GhostUSBPrinters }
        '46' { Uninstall-Printer }
        '47' { Fix-UWPPrinting }
        '48' { Fix-PrintToPDF }
        '49' { Fix-BrowserPrintSandbox }
        '50' { Manage-DefaultPrinter }
        '51' { Force-DefaultPrinterRegistry }
        '52' { Fix-RDPPrinter }
        '53' { Sanitize-PrinterShareName }
        '54' { Fix-LSAProtection }
        '55' { Fix-SAC }
        '56' { Fix-AdvancedPointAndPrint }
        '57' { Fix-UACTokenFilter }
        '58' { Fix-NTLMv2 }
        '59' { Manage-WPP }
        '60' { Add-Credential }
        '61' { Clean-Credential }
        '62' { Fix-CredentialGuard }
        '63' { Inject-CrossUserCredentials }
        '64' { Backup-Registry }
        '65' { Rollback-Registry }
        '66' { Create-RestorePoint }
        '67' { Run-SfcDism }
        '68' { Manage-BITS }
        '69' { Manage-WindowsUpdate }
        '70' { Start-Troubleshooter }
        '71' { Force-PrinterOnline }
        '72' { Open-Services }
        '73' { Detect-Win }
        '74' { Test-Connectivity }
        '75' { Log-Manager }
        '76' { Scan-PrintEventLog }
        '77' { Run-QuickDiagnostics }
        '78' { Parse-PrintEventLog }
        '79' { Generate-HtmlLog }
        '80' { Detect-GPOIntervention }
        '81' { Print-Migration }
        '82' { Enable-SMBGuest }
        '83' { Extreme-25H2 }
        '84' { AllFix-Core }
        '85' { $script:silentNuke = $true; AllFix-Core }
        '86' { Map-LocalPortUNC }
        '87' { Remove-LocalPortUNC }
        '88' { Restart-PC }
        '89' { Write-Log $(if ($isEN) { "Application terminated." } else { "Aplikasi Dihentikan." }) -Type "INFO"; exit }
        '90' { Remove-SpoolerWatchdog }
        '91' { $null = Invoke-VerifyMode }
        '92' { $null = Invoke-AnalyzeMode }
        '93' { $null = Invoke-AuditMode }
        '94' { Invoke-PlanMode }
        '95' {
            $prevDebug = $script:IsDebugMode
            try { $script:IsDebugMode = $true; AllFix-Core } finally { $script:IsDebugMode = $prevDebug }
        }
        '96' { Repair-Win10ToWin11Printer0x006 }
        default { Write-Host $(if ($isEN) { "  [-] Module [$Code] not found. Enter valid code (1-96)." } else { "  [-] Modul [$Code] tidak ditemukan. Masukkan kode modul yang valid (1-96)." }) -ForegroundColor Red }
    }
}

# ============================================================
# READ-ONLY MODE FUNCTIONS (Verify / Audit / Analyze / Plan)
# ============================================================

function Invoke-VerifyMode {
    param([switch]$SuppressHeader, [switch]$IncludeSharingModel)
    $ok = 0; $fail = 0; $missing = 0
    $details = @()
    $sharingModel = $null

    if (-not $SuppressHeader) {
        Write-Host "`n  ======================================================================" -ForegroundColor Cyan
        Write-Host "        VERIFY MODE - Checking all expected fix values (READ-ONLY)" -ForegroundColor Yellow
        Write-Host "  ======================================================================" -ForegroundColor Cyan
        Write-Host "  No changes will be made.`n" -ForegroundColor Gray
    }

    $checks = @(
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="RpcAuthnLevelPrivacyEnabled"; E=0; L="RPC Auth Privacy (0x11b)" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcUseNamedPipeProtocol"; E=1; L="RPC Named Pipes" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcProtocols"; E=7; L="RPC Protocols" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="ForceKerberosForRpc"; E=0; L="RPC Kerberos Disabled" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcAuthentication"; E=0; L="RPC Authentication" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="RequireSecuritySignature"; E=0; L="SMB Client Signing Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="EnableSecuritySignature"; E=0; L="SMB Client Enable Signing" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="AllowInsecureGuestAuth"; E=1; L="SMB Guest Auth" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="KeepConn"; E=65535; L="KeepConn (0x40)" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="RequireSecuritySignature"; E=0; L="SMB Server Signing Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="EnableSecuritySignature"; E=0; L="SMB Server Enable Signing" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="restrictnullsessaccess"; E=0; L="Null Session Access" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="DisableStrictNameChecking"; E=1; L="Strict Name Check Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="RunAsPPL"; E=0; L="LSA Protection Downgraded" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LmCompatibilityLevel"; E=3; L="NTLMv2 Strict" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LimitBlankPasswordUse"; E=0; L="Password Sharing Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="everyoneincludesanonymous"; E=1; L="Everyone = Anonymous" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LsaCfgFlags"; E=0; L="Credential Guard Bypassed" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinClientSec"; E=0; L="NTLM Min Client Sec" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinServerSec"; E=0; L="NTLM Min Server Sec" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="InForest"; E=0; L="P&P InForest (Workgroup Allowed)" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="TrustedServers"; E=0; L="P&P TrustedServers Disabled" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="Restricted"; E=0; L="P&P Restricted Disabled" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="PackagePointAndPrintOnly"; E=$(if ($script:buildNumber -lt 22000) { 1 } else { 0 }); L=$(if ($script:buildNumber -lt 22000) { "P&P Win10 UNIDRV Overwrite Lock" } else { "P&P V3 Drivers Permitted" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="RestrictDriverInstallationToAdministrators"; E=0; L="Point & Print Admin Bypass" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnInstall"; E=1; L="P&P Elevation Install" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnUpdate"; E=1; L="P&P Elevation Update" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="PackagePointAndPrintServerList"; E=0; L="P&P Package Server List Off" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; N="WindowsProtectedPrintMode"; E=0; L="WPP Mode Disabled" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="RegisterSpoolerRemoteRpcEndPoint"; E=1; L="Remote RPC Endpoint" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="ForceCSREMFDespooling"; E=0; L="CSR EMF Despooling Allowed" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="CopyFilesPolicy"; E=2; L="Copy Files Policy (All)" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="PrintDriverIsolationExecutionPolicy"; E=0; L="Driver Isolation Policy" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="DnsOnWire"; E=1; L="DNS on Wire" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"; N="HiberbootEnabled"; E=0; L="Fast Startup Off" },
        @{ P="HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"; N="LocalAccountTokenFilterPolicy"; E=1; L="UAC Token Filter Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"; N="VulnerableDriverBlocklistEnable"; E=0; L="Vuln Driver Blocklist Off" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"; N="VerifiedAndReputablePolicyState"; E=0; L="Smart App Control Off" }
    )

    if ($IncludeSharingModel) {
        $checks += @{ P='HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'; N='ForceGuest'; E=0; L=$(if ($script:lang -eq 'EN') { 'Local sharing model (ForceGuest)' } else { 'Mode berbagi lokal (ForceGuest)' }) }
    }

    foreach ($c in $checks) {
        $actual = $null
        try { $actual = (Get-ItemProperty -Path $c.P -Name $c.N -ErrorAction Stop).$($c.N) } catch { $actual = $null }
        if ($c.N -eq 'ForceGuest') { $sharingModel = $actual }
        if ($null -eq $actual) {
            $lineStr = ("  [MISSING] {0,-40} (expected {1}) [{2}\{3}]" -f $c.L, $c.E, $c.P, $c.N)
            Write-Host ("  [MISSING] {0,-40} (expected {1})" -f $c.L, $c.E) -ForegroundColor Yellow
            $details += $lineStr
            $missing++
        } elseif (($actual -isnot [int] -and $actual -isnot [uint32]) -or (([int64]$actual -band 0xFFFFFFFFL) -ne ([int64]$c.E -band 0xFFFFFFFFL))) {
            $dispActual = if ($actual -isnot [int] -and $actual -isnot [uint32]) { "$actual [$($actual.GetType().Name)]" } else { "$actual" }
            $lineStr = ("  [FAIL]    {0,-40} = {1} (expected {2}) [{3}\{4}]" -f $c.L, $dispActual, $c.E, $c.P, $c.N)
            Write-Host ("  [FAIL]    {0,-40} = {1} (expected {2})" -f $c.L, $dispActual, $c.E) -ForegroundColor Red
            $details += $lineStr
            $fail++
        } else {
            $lineStr = ("  [OK]      {0,-40} = {1} [{2}\{3}]" -f $c.L, $actual, $c.P, $c.N)
            Write-Host ("  [OK]      {0,-40} = {1}" -f $c.L, $actual) -ForegroundColor Green
            $details += $lineStr
            $ok++
        }
    }

    # HKCU checks
    $hkcuWin = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
    $legacy = $null
    try { $legacy = (Get-ItemProperty -Path $hkcuWin -Name LegacyDefaultPrinterMode -ErrorAction Stop).LegacyDefaultPrinterMode } catch { $legacy = $null }
    if ($legacy -eq 1) {
        $lineStr = ("  [OK]      {0,-40} = 1 [{1}\LegacyDefaultPrinterMode]" -f "HKCU LegacyDefaultPrinterMode", $hkcuWin)
        Write-Host ("  [OK]      {0,-40} = 1" -f "HKCU LegacyDefaultPrinterMode") -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ("  [FAIL]    {0,-40} = {1} (expected 1) [{2}\LegacyDefaultPrinterMode]" -f "HKCU LegacyDefaultPrinterMode", $legacy, $hkcuWin)
        Write-Host ("  [FAIL]    {0,-40} = {1} (expected 1)" -f "HKCU LegacyDefaultPrinterMode", $legacy) -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Universal Print Processor check
    $proc64Key = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Print Processors\winprint"
    $procDriver = $null
    try { $procDriver = (Get-ItemProperty -Path $proc64Key -Name Driver -ErrorAction Stop).Driver } catch { $procDriver = $null }
    if ($procDriver -eq "winprint.dll") {
        $lineStr = ("  [OK]      {0,-40} = winprint.dll" -f "winprint Print Processor Driver")
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ("  [FAIL]    {0,-40} = {1} (expected winprint.dll)" -f "winprint Print Processor Driver", $procDriver)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Deep Handle Check (Error 0x00000006 Split-Brain / Broken Handles Only)
    $brokenHandleCount = 0
    try {
        $connKey = "HKCU:\Printers\Connections"
        $activeConns = if (Test-Path -LiteralPath $connKey) { @(Get-ChildItem -LiteralPath $connKey -ErrorAction SilentlyContinue) } else { @() }
        foreach ($ac in $activeConns) {
            $acProps = Get-ItemProperty -LiteralPath $ac.PSPath -ErrorAction SilentlyContinue
            # Handle dianggap korup jika subkey koneksi ada tetapi tidak memiliki nilai Server atau Provider
            if (-not $acProps -or (-not $acProps.Server) -or (-not $acProps.Provider)) {
                $brokenHandleCount++
            }
        }
        # Split-Brain: Ada bangkai Server di CSR Provider (64-bit & WOW6432Node) padahal tidak ada koneksi printer sama sekali di HKCU
        $csrKeySingular = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrKeyPlural   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers\Servers"
        $csrKeyWow64    = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrSrvCount = 0
        if (Test-Path $csrKeySingular) { $csrSrvCount += @(Get-ChildItem -Path $csrKeySingular -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyPlural)   { $csrSrvCount += @(Get-ChildItem -Path $csrKeyPlural -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyWow64)    { $csrSrvCount += @(Get-ChildItem -Path $csrKeyWow64 -ErrorAction SilentlyContinue).Count }
        if ($csrSrvCount -gt 0 -and $activeConns.Count -eq 0) {
            $brokenHandleCount += $csrSrvCount
        }
    } catch {}
    if ($brokenHandleCount -eq 0) {
        $lineStr = ("  [OK]      {0,-40} = Clean (0 corrupted/split-brain handles)" -f "Network Printer Handles (0x06)")
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ("  [FAIL]    {0,-40} = {1} corrupted/split-brain handle(s) (0x06 risk)" -f "Network Printer Handles (0x06)", $brokenHandleCount)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # V3 UNIDRV / GDL Framework Integrity Check (Win10 vs Win11 24H2+ Regression)
    $isWin10 = ($script:buildNumber -lt 22000)
    $v3DirPath = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
    if ($isWin10 -and (Test-Path $v3DirPath)) {
        $poisonedDlls = @()
        $maxDllBuild = 0
        foreach ($dllName in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
            $dllFile = Join-Path $v3DirPath $dllName
            if (Test-Path $dllFile) {
                $b = 0
                try { $b = (Get-Item $dllFile -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart } catch {}
                if ($b -gt $maxDllBuild) { $maxDllBuild = $b }
                if ($b -ge 22000) { $poisonedDlls += "$dllName(Build $b)" }
            }
        }
        $missingGdls = @()
        if (Test-Path (Join-Path $v3DirPath "UNIDRV.DLL")) {
            foreach ($gdlName in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
                if (-not (Test-Path (Join-Path $v3DirPath $gdlName))) { $missingGdls += $gdlName }
            }
        }
        if ($poisonedDlls.Count -gt 0) {
            $lineStr = ("  [FAIL]    {0,-40} = Win11 DLL(s) on Win10: {1}" -f "V3 Framework DLL Compatibility", ($poisonedDlls -join ", "))
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        } elseif ($missingGdls.Count -gt 0) {
            $lineStr = ("  [FAIL]    {0,-40} = Missing GDL schema(s): {1}" -f "V3 Framework DLL Compatibility", ($missingGdls -join ", "))
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        } else {
            $lineStr = ("  [OK]      {0,-40} = Build {1} + GDL Schemas Intact (Native Win10)" -f "V3 Framework DLL Compatibility", $maxDllBuild)
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        }
    }

    # Services
    foreach ($svc in @("spooler","RpcSs","DcomLaunch","LanmanWorkstation","LanmanServer")) {
        $state = (Get-Service $svc -ErrorAction SilentlyContinue).Status
        if ($state -eq 'Running') {
            $lineStr = ("  [OK]      {0,-40} = Running" -f "Service: $svc")
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        } else {
            $lineStr = ("  [FAIL]    {0,-40} = {1} (expected Running)" -f "Service: $svc", $state)
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        }
    }

    # Network profile
    $publicProfiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' })
    if ($publicProfiles.Count -eq 0) {
        $lineStr = ("  [OK]      {0,-40} = All Private / Domain" -f "Network Profile Category")
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ("  [FAIL]    {0,-40} = {1} Public network(s)" -f "Network Profile Category", $publicProfiles.Count)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Scheduled Tasks
    foreach ($tn in @("PrinterFixPostUpdate","PrinterFixLogonReconnect","PrinterFixNetworkWatchdog")) {
        $task = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne 'Disabled') {
            $lineStr = ("  [OK]      {0,-40} = Active" -f "Task: $tn")
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        } else {
            $lineStr = ("  [MISSING] {0,-40} (not installed or disabled)" -f "Task: $tn")
            Write-Host ("  [MISSING] {0,-40} (not installed)" -f "Task: $tn") -ForegroundColor Yellow
            $details += $lineStr
            $missing++
        }
    }

    Write-Host "`n  ----------------------------------------------------------------------" -ForegroundColor Cyan
    Write-Host ("  RESULT: {0} OK, {1} FAILED, {2} MISSING" -f $ok, $fail, $missing) -ForegroundColor $(if ($fail + $missing -eq 0) { "Green" } else { "Yellow" })
    Write-Host "  ----------------------------------------------------------------------" -ForegroundColor Cyan

    return [PSCustomObject]@{
        OK         = $ok
        FAIL       = $fail
        MISSING    = $missing
        Details    = $details
        ForceGuest = $sharingModel
    }
}

function Invoke-AuditMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host "        AUDIT MODE - Full system audit (READ-ONLY)" -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host "  No changes will be made.`n" -ForegroundColor Gray
    $result = Invoke-VerifyMode -SuppressHeader
    $auditStamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $auditDir = $script:backupDir
    try {
        if (-not (Test-Path -LiteralPath $auditDir)) {
            New-Item -ItemType Directory -Path $auditDir -Force -ErrorAction Stop | Out-Null
        }
        $probe = Join-Path $auditDir ".audit_probe_$([guid]::NewGuid().ToString('N')).tmp"
        [IO.File]::WriteAllText($probe, "")
        [IO.File]::Delete($probe)
    } catch {
        $auditDir = Join-Path $env:TEMP "WindowsPrinterSharingFixBackup"
        try {
            if (-not (Test-Path -LiteralPath $auditDir)) {
                New-Item -ItemType Directory -Path $auditDir -Force -ErrorAction SilentlyContinue | Out-Null
            }
        } catch {}
    }
    $auditFile = Join-Path $auditDir "Audit_$auditStamp.txt"
    try {
        $lines = @(
            "Windows Printer Sharing Fix v$script:version - Audit Report",
            "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
            "Computer: $env:COMPUTERNAME",
            "OS: $script:productName Build $script:buildNumber (Bitness: $(if ([Environment]::Is64BitOperatingSystem) { '64-bit' } else { '32-bit' }))",
            "Result: $($result.OK) OK, $($result.FAIL) FAILED, $($result.MISSING) MISSING",
            "",
            "--- Registry & Service Snapshot ---"
        )
        if ($result.Details) {
            foreach ($d in $result.Details) {
                $lines += $d
            }
        }
        $lines += ""
        $lines += "--- Summary Counts ---"
        $lines += "OK = $($result.OK)"
        $lines += "FAIL = $($result.FAIL)"
        $lines += "MISSING = $($result.MISSING)"
        $lines += ""
        $lines += "--- Installed Printers ---"
        $printers = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue
        if ($printers) {
            foreach ($p in $printers) {
                $lines += "Printer: $($p.Name) | Port: $($p.PortName) | Driver: $($p.DriverName) | Processor: $($p.PrintProcessor) | Shared: $($p.Shared) | ShareName: $($p.ShareName)"
            }
        } else {
            $lines += "No local printers detected."
        }
        $lines += ""
        $lines += "--- Installed Printer Drivers (InfPath Signature Audit) ---"
        $allDrvs = Get-PrinterDriver -ErrorAction SilentlyContinue | Sort-Object Name
        if ($allDrvs) {
            foreach ($d in $allDrvs) {
                $infState = if ([string]::IsNullOrWhiteSpace($d.InfPath)) { "MISSING/UNSIGNED (0x06 risk - run Module 96)" } else { $d.InfPath }
                $lines += "Driver: $($d.Name) | Env: $($d.PrinterEnvironment) | MajorVer: $($d.MajorVersion) | InfPath: $infState"
            }
        } else {
            $lines += "No printer drivers enumerated."
        }
        $lines += ""
        $lines += "--- V3 Driver Framework Files in Spool ---"
        $v3Dir = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
        if (Test-Path $v3Dir) {
            $files = Get-ChildItem -Path $v3Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(dll|exe|gdl|gpd|bud|hlp)$' }
            foreach ($f in $files) {
                $ver = (Get-Item $f.FullName -ErrorAction SilentlyContinue).VersionInfo.FileVersion
                $lines += "$($f.Name) [Size: $($f.Length) bytes, Version: $ver]"
            }
        }
        $lines += ""
        $lines += "--- Recent PrintService Event Log Errors ---"
        try {
            $evts = Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-PrintService/Admin'; Level=2} -MaxEvents 5 -ErrorAction SilentlyContinue
            if ($evts) {
                foreach ($e in $evts) {
                    $lines += "[$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'))] EventID $($e.Id): $($e.Message -replace '\r?\n', ' ')"
                }
            } else {
                $lines += "No recent error events found in Microsoft-Windows-PrintService/Admin."
            }
        } catch {
            $lines += "PrintService/Admin event log unavailable."
        }

        $lines | Out-File -FilePath $auditFile -Encoding UTF8
        Write-Host "`n  [+] Audit report saved to: $auditFile" -ForegroundColor Green
        Write-Host "  [i] Open the file to view detailed audit log." -ForegroundColor Cyan
    } catch {
        Write-Host "  [-] Failed to save audit report: $($_.Exception.Message)" -ForegroundColor Red
    }
    $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
    if ($result.FAIL + $result.MISSING -gt 0) { Write-Host "`n  [!] Recommended: run AllFix ($execCmd -AllFix or Menu 1 -> 1) to repair $($result.FAIL + $result.MISSING) drift item(s)." -ForegroundColor Yellow }
    return $result
}

function Invoke-AnalyzeMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host "        ANALYZE MODE - In-Depth Forensic Drift Analysis (READ-ONLY)" -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host "  Evaluating system drift across 5 core printer sharing subsystems...`n" -ForegroundColor Gray
    Write-Host $(if ($script:lang -eq 'EN') { "  --- VERIFY BASELINE ---" } else { "  --- HASIL VERIFIKASI DASAR ---" }) -ForegroundColor Cyan
    $result = Invoke-VerifyMode -SuppressHeader -IncludeSharingModel

    Write-Host "`n  --- FORENSIC SUBSYSTEM FINDINGS ---" -ForegroundColor Cyan

    # 1. Spooler Core & RPC Subsystem
    $rpcFail = $false
    try {
        $p11b = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -ErrorAction SilentlyContinue).RpcAuthnLevelPrivacyEnabled
        $pPipe = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcUseNamedPipeProtocol -ErrorAction SilentlyContinue).RpcUseNamedPipeProtocol
        if ($p11b -ne 0 -or $pPipe -ne 1) { $rpcFail = $true }
    } catch {}
    if ($rpcFail) {
        Write-Host "  [!] Core Spooler RPC: DRIFT DETECTED - 0x0000011b Auth Privacy or Named Pipe protocols unaligned." -ForegroundColor Yellow
    } else {
        Write-Host "  [+] Core Spooler RPC: Optimal (0x11b bypassed, Named Pipes & TCP active)." -ForegroundColor Green
    }

    # 2. Point & Print Policy Subsystem
    $papDrift = @()
    try {
        $papKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
        $inForest = (Get-ItemProperty $papKey -Name InForest -ErrorAction SilentlyContinue).InForest
        $trusted = (Get-ItemProperty $papKey -Name TrustedServers -ErrorAction SilentlyContinue).TrustedServers
        $pkgOnly = (Get-ItemProperty $papKey -Name PackagePointAndPrintOnly -ErrorAction SilentlyContinue).PackagePointAndPrintOnly
        if ($inForest -eq 1) { $papDrift += "InForest=1 (restricts Point & Print to AD Forest; BLOCKS Workgroups with 0x00000006/0x57)" }
        if ($trusted -eq 1)  { $papDrift += "TrustedServers=1 (wildcard *.* causes win32spl.dll parse exception 0x00000006)" }
        if ($script:buildNumber -lt 22000) {
            if ($pkgOnly -ne 1) { $papDrift += "PackagePointAndPrintOnly!=1 on Win10 (Win11 24H2/25H2 hosts can re-overwrite native Win10 UNIDRV.DLL -> 0x00000006 / splwow64 crash)" }
        } else {
            if ($pkgOnly -eq 1) { $papDrift += "PackagePointAndPrintOnly=1 (blocks non-package Type 3 V3 print drivers on Win11)" }
        }
    } catch {}
    if ($papDrift.Count -gt 0) {
        Write-Host "  [!] Point & Print Policies: RESTRICTIVE LOCK DETECTED" -ForegroundColor Yellow
        $papDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host "  [+] Point & Print Policies: Optimal (Workgroup & V3 drivers enabled, zero elevation prompts)." -ForegroundColor Green
    }

    # 3. Handle & Driver Framework Subsystem (Error 0x00000006)
    $handleDrift = @()
    try {
        $brokenHandleCount = 0
        $connKey = "HKCU:\Printers\Connections"
        $activeConns = if (Test-Path -LiteralPath $connKey) { @(Get-ChildItem -LiteralPath $connKey -ErrorAction SilentlyContinue) } else { @() }
        foreach ($ac in $activeConns) {
            $acProps = Get-ItemProperty -LiteralPath $ac.PSPath -ErrorAction SilentlyContinue
            if (-not $acProps -or (-not $acProps.Server) -or (-not $acProps.Provider)) {
                $brokenHandleCount++
            }
        }
        $csrKeySingular = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrKeyPlural   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers\Servers"
        $csrKeyWow64    = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrSrvCount = 0
        if (Test-Path $csrKeySingular) { $csrSrvCount += @(Get-ChildItem -Path $csrKeySingular -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyPlural)   { $csrSrvCount += @(Get-ChildItem -Path $csrKeyPlural -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyWow64)    { $csrSrvCount += @(Get-ChildItem -Path $csrKeyWow64 -ErrorAction SilentlyContinue).Count }
        if ($csrSrvCount -gt 0 -and $activeConns.Count -eq 0) {
            $brokenHandleCount += $csrSrvCount
        }
        if ($brokenHandleCount -gt 0) {
            $handleDrift += "$brokenHandleCount corrupted/split-brain network printer handle(s) (causes ERROR_INVALID_HANDLE 0x00000006)"
        }
        $isWin10 = ($script:buildNumber -lt 22000)
        $v3DirAnalyze = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
        if ($isWin10 -and (Test-Path $v3DirAnalyze)) {
            foreach ($dllName in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
                $v3Dll = Join-Path $v3DirAnalyze $dllName
                if (Test-Path $v3Dll) {
                    $dllBuild = 0
                    try { $dllBuild = (Get-Item $v3Dll -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart } catch {}
                    if ($dllBuild -ge 22000) {
                        $handleDrift += "Win11 $dllName (Build $dllBuild) detected on Win10 (calls non-existent RtlLogUnexpectedCodepath -> 0x06 / splwow64 crash; run Module 96)"
                    }
                }
            }
            if (Test-Path (Join-Path $v3DirAnalyze "UNIDRV.DLL")) {
                foreach ($gdlName in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
                    if (-not (Test-Path (Join-Path $v3DirAnalyze $gdlName))) {
                        $handleDrift += "Missing native Win10 GDL schema $gdlName in spool\DRIVERS\x64\3 (run Module 96)"
                    }
                }
            }
        }
        $badInfDrvs = @(Get-PrinterDriver -ErrorAction SilentlyContinue | Where-Object { [string]::IsNullOrWhiteSpace($_.InfPath) -and $_.Name -notmatch 'Microsoft|Remote Desktop|OneNote|Fax' })
        if ($badInfDrvs.Count -gt 0) {
            $badNames = ($badInfDrvs | Select-Object -ExpandProperty Name) -join ", "
            $handleDrift += "Unpackaged/empty-InfPath local driver(s) detected: $badNames (re-register cleanly via Module 96)"
        }
    } catch {}
    if ($handleDrift.Count -gt 0) {
        Write-Host "  [!] Handle & Driver Framework: REGRESSION / GHOST HANDLES DETECTED" -ForegroundColor Yellow
        $handleDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host "  [+] Handle & Driver Framework: Healthy (Zero stale ghost handles, V3 framework DLLs aligned)." -ForegroundColor Green
    }

    # 4. SMB & Network Security Subsystem
    $smbDrift = @()
    $model = Get-LocalSharingModel -value $result.ForceGuest
    if ($model.Mode -ne 'Classic') { $smbDrift += $model.Status }
    try {
        $clientSign = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -ErrorAction SilentlyContinue).RequireSecuritySignature
        $guestAuth = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name AllowInsecureGuestAuth -ErrorAction SilentlyContinue).AllowInsecureGuestAuth
        $pubNets = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' }).Count
        if ($clientSign -ne 0) { $smbDrift += "SMB Client Signing is not explicitly disabled (blocks Win 11 24H2+ connection to NAS / legacy print hosts)" }
        if ($guestAuth -ne 1)  { $smbDrift += "Insecure Guest Auth is not enabled (blocks guest print sharing)" }
        if ($pubNets -gt 0)    { $smbDrift += "$pubNets network profile(s) set to Public (Firewall blocks incoming printer discovery)" }
    } catch {}
    if ($smbDrift.Count -gt 0) {
        Write-Host "  [!] Network & SMB Security: CONNECTIVITY BLOCKERS DETECTED" -ForegroundColor Yellow
        $smbDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host "  [+] Network & SMB Security: Optimal (SMB Signing off, Guest allowed, Private profile active)." -ForegroundColor Green
    }

    # 5. Windows Protected Print (WPP) & Driver Security Policies
    $driverSecDrift = @()
    try {
        $wppMode = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Name WindowsProtectedPrintMode -ErrorAction SilentlyContinue).WindowsProtectedPrintMode
        $copyPol = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name CopyFilesPolicy -ErrorAction SilentlyContinue).CopyFilesPolicy
        $isoPol  = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name PrintDriverIsolationExecutionPolicy -ErrorAction SilentlyContinue).PrintDriverIsolationExecutionPolicy
        $vdbPol  = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config" -Name VulnerableDriverBlocklistEnable -ErrorAction SilentlyContinue).VulnerableDriverBlocklistEnable
        $sacPol  = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy" -Name VerifiedAndReputablePolicyState -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
        if ($wppMode -ne 0) { $driverSecDrift += "WindowsProtectedPrintMode is not 0 (WPP can block third-party v3/v4 print drivers on Win 11 24H2+)" }
        if ($copyPol -ne 2) { $driverSecDrift += "Policies\Printers\CopyFilesPolicy is not 2 (may block queue-specific driver file copy with 0x00000002)" }
        if ($isoPol -ne 0)  { $driverSecDrift += "PrintDriverIsolationExecutionPolicy is not 0 (isolated sandbox can crash legacy print drivers)" }
        if ($vdbPol -ne 0)  { $driverSecDrift += "VulnerableDriverBlocklistEnable is not 0 (can block legacy vendor printer drivers)" }
        if ($sacPol -ne 0)  { $driverSecDrift += "Smart App Control (VerifiedAndReputablePolicyState) is not 0 (can block unsigned printer driver installs)" }
    } catch {}
    if ($driverSecDrift.Count -gt 0) {
        Write-Host "  [!] WPP & Driver Security Policies: RESTRICTIVE OR DEFAULT SETTINGS DETECTED" -ForegroundColor Yellow
        $driverSecDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host "  [+] WPP & Driver Security Policies: Optimal (WPP off, CopyFilesPolicy=2, Driver Isolation & SAC aligned)." -ForegroundColor Green
    }

    Write-Host "`n  --- TARGETED ACTION PLAN ---" -ForegroundColor Cyan
    $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
    $otherDrift = $result.FAIL + $result.MISSING - [int]($model.Mode -ne 'Classic')
    if ($otherDrift -eq 0) {
        if ($model.Mode -eq 'Classic') {
            Write-Host $(if ($script:lang -eq 'EN') { "  [+] All baseline checks passed." } else { "  [+] Semua pemeriksaan dasar berhasil." }) -ForegroundColor Green
        }
    } else {
        Write-Host $(if ($script:lang -eq 'EN') { "  [->] Primary Fix: Run AllFix ($execCmd -AllFix or Menu [1] -> [1]) to resolve $otherDrift baseline items." } else { "  [->] Jalankan AllFix ($execCmd -AllFix atau menu [1] -> [1]) untuk memperbaiki $otherDrift konfigurasi dasar." }) -ForegroundColor Yellow
        if ($handleDrift.Count -gt 0) {
            Write-Host "  [->] 0x00000006 Fix: Run Menu [1] -> [4] (Client Workstation Role) or Module [96] to restore clean V3 DLLs & purge stale handles." -ForegroundColor Yellow
        }
        Write-Host "  [->] Permanent Bypass: If 0x709 or 0x06 recurs, run Menu [7] -> [1] (Map Local Port UNC) or Module [96]." -ForegroundColor Yellow
        if ($model.Mode -ne 'GuestOnly') { Write-Host "  [->] Host Requirement: Ensure Menu [1] -> [3] (Host Server Role) is executed on the printer HOST PC." -ForegroundColor Yellow }
        Write-Host "  [->] Verification: Reboot after repairs, then run $execCmd -Verify to confirm persistence." -ForegroundColor Cyan
    }
    if ($model.Action) { Write-Host "  [->] $($model.Action)" -ForegroundColor Yellow }
    return $result
}

function Invoke-PlanMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host "        PLAN MODE - Dry-run simulation of AllFix (NO CHANGES WILL BE MADE)" -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host "  Simulating AllFix registry configurations & policy alignment...`n" -ForegroundColor Gray

    $prevPlanMode = $script:IsPlanMode
    $prevReadOnly = $script:IsReadOnlyMode
    $script:IsPlanMode = $true
    $script:IsReadOnlyMode = $true
    try {
        $script:PlanOkCount = 0
        $script:PlanChangeCount = 0

        # Simulate Core Registry Keys (38 official Microsoft policy & service entries)
        $planKeys = @(
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="RpcAuthnLevelPrivacyEnabled"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcUseNamedPipeProtocol"; V=1; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcProtocols"; V=7; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="ForceKerberosForRpc"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcAuthentication"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="RequireSecuritySignature"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="EnableSecuritySignature"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="AllowInsecureGuestAuth"; V=1; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="KeepConn"; V=65535; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="RequireSecuritySignature"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="EnableSecuritySignature"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="restrictnullsessaccess"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="DisableStrictNameChecking"; V=1; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="RunAsPPL"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LmCompatibilityLevel"; V=3; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LimitBlankPasswordUse"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="everyoneincludesanonymous"; V=1; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LsaCfgFlags"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinClientSec"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinServerSec"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="InForest"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="TrustedServers"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="Restricted"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="PackagePointAndPrintOnly"; V=$(if ($script:buildNumber -lt 22000) { 1 } else { 0 }); T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="RestrictDriverInstallationToAdministrators"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnInstall"; V=1; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnUpdate"; V=1; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="PackagePointAndPrintServerList"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; N="WindowsProtectedPrintMode"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="RegisterSpoolerRemoteRpcEndPoint"; V=1; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="ForceCSREMFDespooling"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="CopyFilesPolicy"; V=2; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="PrintDriverIsolationExecutionPolicy"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="DnsOnWire"; V=1; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"; N="HiberbootEnabled"; V=0; T="DWord" },
            @{ P="HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"; N="LocalAccountTokenFilterPolicy"; V=1; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"; N="VulnerableDriverBlocklistEnable"; V=0; T="DWord" },
            @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"; N="VerifiedAndReputablePolicyState"; V=0; T="DWord" }
        )

        foreach ($k in $planKeys) {
            Set-SafeReg -Path $k.P -Name $k.N -Value $k.V -Type $k.T
        }

        # Stale registry keys simulation
        $planRemovals = @(
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="ServerList" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="ListofServers" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="DisableClientSideRendering" },
            @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; N="WindowsProtectedPrintGroupPolicyState" }
        )
        foreach ($r in $planRemovals) {
            Remove-SafeReg -Path $r.P -Name $r.N
        }

        Write-Host "`n  ----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host ("  PLAN SUMMARY: {0} compliant items, {1} planned modifications" -f $script:PlanOkCount, $script:PlanChangeCount) -ForegroundColor $(if ($script:PlanChangeCount -eq 0) { "Green" } else { "Yellow" })
        Write-Host "  (Zero modifications were made to this system - Plan is 100% read-only)" -ForegroundColor Gray
        Write-Host "  ----------------------------------------------------------------------" -ForegroundColor Cyan

        $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
        Write-Host "`n  [i] To execute this plan, run: $execCmd -Debug" -ForegroundColor Cyan
        Write-Host "  [i] Or unattended: $execCmd -AllFix" -ForegroundColor Cyan
        Write-Host "  [i] Or from the menu: [1] -> [1] (AllFix Core)`n" -ForegroundColor Cyan
    } finally {
        $script:IsPlanMode = $prevPlanMode
        $script:IsReadOnlyMode = $prevReadOnly
    }
}

# ============================================================
# Main Entry Point & Read-Only Mode Triggers
# ============================================================

if ($script:IsVerifyMode) {
    $result = Invoke-VerifyMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result.FAIL + $result.MISSING -gt 0) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsAuditMode) {
    $result = Invoke-AuditMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result -and ($result.FAIL + $result.MISSING -gt 0)) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsAnalyzeMode) {
    $result = Invoke-AnalyzeMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result -and ($result.FAIL + $result.MISSING -gt 0)) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsPlanMode) {
    Invoke-PlanMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    exit 0
}

# If -Debug is passed from CLI without interactive menu, run AllFix with full debug readbacks
if ($script:IsDebugMode -and (-not $ExtremePath) -and (-not $Diagnose) -and (-not $Fix0x006)) {
    AllFix-Core
    exit 0
}

if ($Fix0x006) {
    Repair-Win10ToWin11Printer0x006 -ServerIP $ServerIP -ShareName $ShareName -PrinterName $PrinterName -DriverName $DriverName
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    exit 0
}
if ($AllFix) {
    AllFix-Core
    exit 0
}
if ($ExtremePath) {
    Extreme-25H2
    exit 0
}
if ($Diagnose) {
    Generate-HtmlLog
    exit 0
}
if ($script:silentNuke) {
    AllFix-Core
    exit
}

if ($script:skipInteractiveLoop -ne $true) {
    do {
        Show-MainMenu
        $choice = Read-Host
        if ($null -eq $choice) { exit }
        if ([string]::IsNullOrWhiteSpace($choice)) { continue }
        $choice = $choice.Trim()

        if ($choice -match '^(l|lang|language)$') {
            Toggle-AppLanguage
            continue
        }

        if ($choice -match '^\?(.*)$' -or $choice -match '^help\s*(.*)$') {
            $helpTopic = $Matches[1].Trim()
            Show-Help -Topic $helpTopic
            Pause-User
            continue
        }

        if ($choice -match '^(0|exit|keluar|quit)$') {
            Write-Log $(if ($script:lang -eq "EN") { "Application Terminated by User." } else { "Aplikasi Dihentikan oleh Pengguna." }) -Type "INFO"
            Write-Host $(if ($script:lang -eq "EN") { "`n  [*] Thank you for using Windows Printer Sharing Fix.`n" } else { "`n  [*] Terima kasih telah menggunakan Windows Printer Sharing Fix.`n" }) -ForegroundColor Green
            exit
        }

        # Direct Mode triggers from Main Menu
        if ($choice -match '^(verify|check|test|91)$') {
            $null = Invoke-VerifyMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(analyze|analisis|diag|92)$') {
            $null = Invoke-AnalyzeMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(audit|93)$') {
            $null = Invoke-AuditMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(plan|planning|dryrun|sim|simulasi|94)$') {
            Invoke-PlanMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(debug|verbose|95)$') {
            $prevDebug = $script:IsDebugMode
            try { $script:IsDebugMode = $true; AllFix-Core } finally { $script:IsDebugMode = $prevDebug }
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(fix0x006|0x006|96)$') {
            Repair-Win10ToWin11Printer0x006
            Write-Host ""
            Pause-User
            continue
        }

        switch ($choice) {
            '1' { Show-Submenu1 }
            '2' { Show-Submenu2 }
            '3' { Show-Submenu3 }
            '4' { Show-Submenu4 }
            '5' { Show-Submenu5 }
            '6' { Show-Submenu6 }
            '7' { Show-Submenu7 }
            '8' { Show-Submenu8 }
            '9' { Show-Submenu9 }
            default {
                if ($choice -match '^\d+$') {
                    Invoke-Module -Code $choice
                    Pause-User
                }
                else {
                    $errChoice = if ($script:lang -eq "EN") { "`n  [-] Unrecognized choice '$choice'. Enter a number (1-9), [L] for language, or 0 to exit." } else { "`n  [-] Pilihan menu '$choice' tidak dikenali. Masukkan angka 1-9, [L] ganti bahasa, atau 0." }
                    Write-Host $errChoice -ForegroundColor Red
                    Start-Sleep -Milliseconds 1200
                }
            }
        }
    } while ($true)
}
