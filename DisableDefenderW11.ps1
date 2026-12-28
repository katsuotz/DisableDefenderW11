#Requires -Version 5.1
<#
.SYNOPSIS
    DisableDefenderW11 - Interactive CLI tool to disable/restore Windows Defender.
.DESCRIPTION
    Checkbox-driven TUI built on Spectre.Console. Select what to disable,
    press Enter, done. Includes Safe Mode flow for service Start values
    (the only method that works on 24H2/26H2 while Defender is running).

    USAGE:
      .\DisableDefenderW11.ps1                  Interactive checkbox UI
      .\DisableDefenderW11.ps1 status           Show current Defender state
      .\DisableDefenderW11.ps1 disable          Force-disable (no UI)
      .\DisableDefenderW11.ps1 restore          Force-restore (no UI)
      .\DisableDefenderW11.ps1 safe-mode        Arm safe boot + instructions
      .\DisableDefenderW11.ps1 uninstall-safe   Clear safe boot flag

    REQUIRES: PowerShell 5.1 (Windows PowerShell) or 7.2+, Windows 10/11, admin elevation.
    DEPENDENCY: Spectre.Console 0.57.2 + Spectre.Console.Ansi (auto-downloaded from NuGet).
                On Windows PowerShell 5.1 the netstandard2.0 builds are used, which also
                pulls a small dependency closure (System.Memory & friends).
.NOTES
    Author: katsuotz
    License: MIT
#>

# ============================================================
#  MODULE IMPORT (Spectre.Console via NuGet)
# ============================================================
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Spectre.Console 0.57.x is split into two NuGet packages:
#   - Spectre.Console       (main)
#   - Spectre.Console.Ansi  (dependency - contains the rendering backend)
# Both DLLs must be present and loaded (Ansi first) for the types to resolve.
#
# Target framework:
#   PowerShell 7+ (.NET Core)        -> net8.0 assemblies
#   Windows PowerShell 5.1 (.NET FW) -> netstandard2.0 assemblies, which in
#   turn need a small dependency closure (Span<T>, TimeProvider, ...) that
#   .NET Framework does not ship in-box. The closure is listed below and
#   loaded before Spectre itself.
$script:SpectreVersion = '0.57.2'
if ($PSEdition -eq 'Core') {
    $script:SpectreTfm = 'net8.0'
    $script:SpectreDesktopDeps = @()
} else {
    $script:SpectreTfm = 'netstandard2.0'
    $script:SpectreDesktopDeps = @(
        @{ Id = 'System.Runtime.CompilerServices.Unsafe'; Version = '6.1.2' }
        @{ Id = 'System.Buffers';                        Version = '4.6.1' }
        @{ Id = 'System.Numerics.Vectors';               Version = '4.6.1' }
        @{ Id = 'System.Memory';                         Version = '4.6.3' }
        @{ Id = 'System.Threading.Tasks.Extensions';     Version = '4.6.3' }
        @{ Id = 'Microsoft.Bcl.AsyncInterfaces';         Version = '10.0.8' }
        @{ Id = 'Microsoft.Bcl.TimeProvider';            Version = '10.0.8' }
    )
}
$script:SpectreLoaded = $false

function Install-SpectrePackage {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Version
    )

    $cacheDir = Join-Path $env:USERPROFILE ".nuget\packages\$Id\$Version"
    $dll = Join-Path $cacheDir "lib\$($script:SpectreTfm)"
    if (Test-Path $dll) { return $dll }   # already cached

    Write-Host "Downloading $Id $Version ..." -ForegroundColor Yellow
    $dlDir = Join-Path $env:TEMP "spectre-install-$Id"
    New-Item -ItemType Directory -Force -Path $dlDir | Out-Null

    # NuGet.org requires TLS 1.2; Windows PowerShell 5.1 may default lower.
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    $nupkgUrl = "https://api.nuget.org/v3-flatcontainer/$($Id.ToLower())/$Version/$($Id.ToLower()).$Version.nupkg"
    $nupkgPath = Join-Path $dlDir "$Id.nupkg"
    Invoke-WebRequest -Uri $nupkgUrl -OutFile $nupkgPath -UseBasicParsing

    # Windows PowerShell 5.1's Expand-Archive only accepts .zip files -
    # stage a copy with the right extension (harmless on 7+).
    $zipPath = Join-Path $dlDir "$Id.zip"
    Copy-Item $nupkgPath $zipPath -Force

    $extractDir = Join-Path $dlDir 'extract'
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

    $found = Get-ChildItem -Path $extractDir -Recurse -Filter "$Id.dll" |
        Where-Object { $_.FullName -like "*$($script:SpectreTfm)*" } | Select-Object -First 1
    if (-not $found) {
        $found = Get-ChildItem -Path $extractDir -Recurse -Filter "$Id.dll" | Select-Object -First 1
    }
    if (-not $found) { throw "Could not find $Id.dll in the NuGet package" }

    New-Item -ItemType Directory -Force -Path $dll | Out-Null
    Copy-Item $found.FullName (Join-Path $dll "$Id.dll") -Force
    return $dll
}

function Import-SpectreConsole {
    if ($script:SpectreLoaded) { return }

    if ($PSEdition -ne 'Core') {
        # Windows PowerShell 5.1: the netstandard2.0 assemblies need the
        # .NET Framework netstandard facade (4.7.1+) plus the dependency
        # closure listed in $script:SpectreDesktopDeps (load order matters).
        $netStandard = $false
        foreach ($fw in @('Framework64', 'Framework')) {
            if (Test-Path (Join-Path $env:WINDIR "Microsoft.NET\$fw\v4.0.30319\netstandard.dll")) {
                $netStandard = $true; break
            }
        }
        if (-not $netStandard) {
            throw 'Spectre.Console needs .NET Framework 4.7.1+ (netstandard facade). Install .NET Framework 4.8 via Windows Update.'
        }
        foreach ($dep in $script:SpectreDesktopDeps) {
            $depDir = Install-SpectrePackage -Id $dep.Id -Version $dep.Version
            Add-Type -Path (Join-Path $depDir "$($dep.Id).dll")
        }
    }

    $ansiDir = Install-SpectrePackage -Id 'Spectre.Console.Ansi' -Version $script:SpectreVersion
    $mainDir = Install-SpectrePackage -Id 'Spectre.Console'      -Version $script:SpectreVersion

    # Load dependency first so the main assembly can resolve it
    Add-Type -Path (Join-Path $ansiDir 'Spectre.Console.Ansi.dll')
    Add-Type -Path (Join-Path $mainDir 'Spectre.Console.dll')

    # Verify the prompt types actually resolved
    $null = [Spectre.Console.MultiSelectionPrompt[string]]
    $script:SpectreLoaded = $true
    Write-Host 'Spectre.Console loaded.' -ForegroundColor Green
}

# ============================================================
#  CONSTANTS / CONFIG
# ============================================================
$script:DataDir    = Join-Path $env:LOCALAPPDATA 'DisableDefenderW11'
$script:LogFile    = Join-Path $script:DataDir 'manager.log'
$script:StateJson  = Join-Path $script:DataDir 'state.json'
$script:SafeReg    = Join-Path $script:DataDir 'disable-defender-safe.reg'

New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null

# Boot marker (proves the script started, even if it dies before anything else)
$bootAdmin = $false
try {
    $bootAdmin = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent().IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { $bootAdmin = $null }
Add-Content -Path $script:LogFile -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [INFO] === Script started (pid $PID, admin=$bootAdmin) ===" -ErrorAction SilentlyContinue

# ---- Policy key definitions (used by both disable and restore) ----
$script:PolicyKeys = @(
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'DisableAntiSpyware';               Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'DisableRoutinelyTakingAction';     Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'DisableLocalAdminMerge';           Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'PUAProtection';                    Val = 0 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableRealtimeMonitoring';   Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableBehaviorMonitoring';   Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableIOAVProtection';       Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableOnAccessProtection';   Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableScanOnRealtimeEnable'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableScriptScanning';       Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableAsyncScanOnOpen';      Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableRawWriteNotification'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableArchiveScanning';   Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableCatchupFullScan';    Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableCatchupQuickScan';   Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableEmailScanning';      Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableRemovableDriveScanning'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableScanningMappedNetworkDrivesForFullScan'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableScanningNetworkFiles'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableHeuristics';          Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan'; Name = 'DisableRestorePoint';        Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'DisableScanOnUpdate';               Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'DisableScheduledSignatureUpdateOnBattery'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'DisableUpdateOnStartupWithoutEngine';      Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'UpdateOnStartUp';                  Val = 0 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'SignatureDisableNotification';    Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'; Name = 'SpynetReporting';                 Val = 0 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'; Name = 'SubmitSamplesConsent';            Val = 2 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'; Name = 'LocalSettingOverrideSpynetReporting'; Val = 0 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'; Name = 'DisableBlockAtFirstSeen';         Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\MpEngine'; Name = 'DisableGradualRelease';           Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\NIS'; Name = 'DisableProtocolRecognition';      Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\NIS'; Name = 'DisableDatagramProcessing';       Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\NIS\Consumers\IPS'; Name = 'DisableSignatureRetirement'; Val = 1 }
)

# ---- Security Center silencing policies ----
$script:SCPolicyKeys = @(
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableNotifications'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableEnhancedNotifications'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Virus and threat protection'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Firewall and network protection'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\App and browser protection'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Device performance and health'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Account protection'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Device security'; Name = 'UILockdown'; Val = 1 }
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Systray'; Name = 'HideSystray'; Val = 1 }
)

# ---- Services and their original Start values ----
$script:Services = @(
    @{ Name = 'WinDefend';              OriginalStart = 2 }
    @{ Name = 'WdNisSvc';              OriginalStart = 3 }
    @{ Name = 'WdNisDrv';              OriginalStart = 3 }
    @{ Name = 'WdFilter';              OriginalStart = 0 }
    @{ Name = 'WdBoot';                OriginalStart = 0 }
    @{ Name = 'SecurityHealthService'; OriginalStart = 3 }
    @{ Name = 'wscsvc';                OriginalStart = 2 }
    @{ Name = 'MDCoreSvc';             OriginalStart = 2 }
    @{ Name = 'Sense';                 OriginalStart = 3 }
)

# ---- Scheduled tasks ----
$script:TaskPaths = @(
    '\Microsoft\Windows\Windows Defender\Windows Defender Cache Maintenance'
    '\Microsoft\Windows\Windows Defender\Windows Defender Cleanup'
    '\Microsoft\Windows\Windows Defender\Windows Defender Scheduled Scan'
    '\Microsoft\Windows\Windows Defender\Windows Defender Verification'
)

# ============================================================
#  LOGGING
# ============================================================
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] [$Level] $Message"
    Add-Content -Path $script:LogFile -Value $line -ErrorAction SilentlyContinue
}

# ============================================================
#  ELEVATION
# ============================================================
function Test-Admin {
    $p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Request-Elevation {
    param([string]$ForwardCommand = '')
    if (Test-Admin) {
        Write-Log 'Elevated OK'
        return
    }
    Write-Log 'Not elevated - relaunching as admin...'
    $cmdArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$PSCommandPath`""
    )
    if ($ForwardCommand) { $cmdArgs += $ForwardCommand }

    # Relaunch with the SAME engine running this script (pwsh or powershell.exe)
    # so the elevated child uses the same PowerShell edition - and therefore
    # the same Spectre.Console assemblies - as the parent.
    $engineExe = $null
    try { $engineExe = (Get-Process -Id $PID).Path } catch { $engineExe = $null }
    if (-not $engineExe) {
        if ($PSEdition -eq 'Core') { $engineExe = 'pwsh' } else { $engineExe = 'powershell.exe' }
    }

    Write-Log "Starting: $engineExe $($cmdArgs -join ' ')"
    $child = Start-Process $engineExe -Verb RunAs -ArgumentList $cmdArgs -Wait -PassThru
    Write-Log "Child exited with code: $($child.ExitCode)"
    exit 0
}

# ============================================================
#  STATUS / SNAPSHOT
# ============================================================
function Get-DefenderStatus {
    $result = [ordered]@{
        Timestamp         = (Get-Date).ToString('o')
        AMServiceEnabled  = $null
        RealTimeEnabled   = $null
        AntispywareEnabled= $null
        IsTamperProtected = $null
        AMRunningMode     = $null
        Processes         = @()
        Services          = @{}
        Tasks             = @{}
        PolicyCount       = 0
        SafebootArmed     = $false
    }

    try {
        $s = Get-MpComputerStatus
        $result.AMServiceEnabled  = $s.AMServiceEnabled
        $result.RealTimeEnabled   = $s.RealTimeProtectionEnabled
        $result.AntispywareEnabled= $s.AntispywareEnabled
        $result.IsTamperProtected = $s.IsTamperProtected
        $result.AMRunningMode     = $s.AMRunningMode
    } catch { }

    foreach ($p in 'MsMpEng','NisSrv','MpDefenderCoreService','SecurityHealthSvc') {
        $proc = Get-Process -Name $p -ErrorAction SilentlyContinue
        if ($proc) { $result.Processes += "$p ($($proc.Id))" }
    }

    foreach ($svc in $script:Services) {
        $s = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
        if ($s) {
            $reg = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($svc.Name)" -ErrorAction SilentlyContinue
            $result.Services[$svc.Name] = @{
                Status   = $s.Status
                StartType= $s.StartType
                RegStart = if ($reg) { $reg.Start } else { '?' }
            }
        }
    }

    foreach ($tp in $script:TaskPaths) {
        $t = Get-ScheduledTask -TaskPath $tp -ErrorAction SilentlyContinue
        if ($t) { $result.Tasks[(Split-Path $tp -Leaf)] = $t.State }
    }

    $polCount = 0
    foreach ($k in $script:PolicyKeys) {
        if (Test-Path $k.Path) {
            $item = Get-ItemProperty $k.Path -ErrorAction SilentlyContinue
            # NB: an empty registry key makes Get-ItemProperty return $null - guard it.
            if ($item -and ($item.PSObject.Properties.Name -contains $k.Name)) { $polCount++ }
        }
    }
    $result.PolicyCount = $polCount

    if (Test-Admin) {
        $bcd = & bcdedit /enum '{current}' 2>$null | Out-String
        $result.SafebootArmed = $bcd -match 'safeboot'
    } else {
        $result.SafebootArmed = $null   # bcdedit requires elevation
    }

    return $result
}

function Save-State {
    param([hashtable]$State)
    # [IO.File]::WriteAllText writes UTF-8 WITHOUT a BOM on every PowerShell
    # edition (Set-Content -Encoding UTF8 adds one on 5.1, which then trips
    # up ConvertFrom-Json on read).
    [IO.File]::WriteAllText($script:StateJson, ($State | ConvertTo-Json -Depth 5))
    Write-Log "State saved -> $($script:StateJson)"
}

function Get-State {
    if (Test-Path $script:StateJson) {
        try {
            $raw = Get-Content $script:StateJson -Raw
            if ($raw -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }   # strip stray BOM
            return $raw | ConvertFrom-Json
        } catch { return $null }
    }
    return $null
}

# ============================================================
#  CORE: APPLY POLICIES
# ============================================================
function Write-PolicyKeys {
    param([hashtable[]]$Keys, [bool]$Remove = $false)
    foreach ($k in $Keys) {
        if ($Remove) {
            if (Test-Path $k.Path) {
                $item = Get-ItemProperty $k.Path -ErrorAction SilentlyContinue
                if ($item -and ($item.PSObject.Properties.Name -contains $k.Name)) {
                    Remove-ItemProperty -Path $k.Path -Name $k.Name -Force -ErrorAction SilentlyContinue
                    Write-Log "Policy removed: $($k.Path)\$($k.Name)"
                }
            }
        } else {
            if (-not (Test-Path $k.Path)) { New-Item -Path $k.Path -Force | Out-Null }
            try {
                New-ItemProperty -Path $k.Path -Name $k.Name -PropertyType DWord -Value $k.Val -Force | Out-Null
                Write-Log "Policy: $($k.Path)\$($k.Name) = $($k.Val)"
            } catch { Write-Log "  FAILED $($k.Path)\$($k.Name): $($_.Exception.Message)" 'WARN' }
        }
    }
}

# ============================================================
#  CORE: DISABLE / RESTORE
# ============================================================
function Invoke-DisablePolicies {
    Write-Log '=== Disabling policies ==='
    Write-PolicyKeys -Keys $script:PolicyKeys
    Write-PolicyKeys -Keys $script:SCPolicyKeys
}

function Invoke-RestorePolicies {
    Write-Log '=== Restoring policies ==='
    Write-PolicyKeys -Keys $script:PolicyKeys -Remove $true
    Write-PolicyKeys -Keys $script:SCPolicyKeys -Remove $true
}

function Invoke-DisableTasks {
    Write-Log '=== Disabling scheduled tasks ==='
    foreach ($tp in $script:TaskPaths) {
        $tn = Split-Path $tp -Leaf
        try {
            Disable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null
            Write-Log "Task disabled: $tn"
        } catch {
            # Fall back to schtasks - the cmdlet can fail with
            # "The system cannot find the file specified" on Task Scheduler hiccups.
            # $tp is the full task path INCLUDING the task name.
            $out = & schtasks.exe /Change /TN $tp /DISABLE 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Log "Task disabled (schtasks): $tn"
            } else {
                Write-Log "  FAILED $tn : $($_.Exception.Message) | schtasks: $out" 'WARN'
            }
        }
    }
}

function Invoke-RestoreTasks {
    Write-Log '=== Restoring scheduled tasks ==='
    foreach ($tp in $script:TaskPaths) {
        $tn = Split-Path $tp -Leaf
        try {
            Enable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null
            Write-Log "Task enabled: $tn"
        } catch { Write-Log "  FAILED $tn : $($_.Exception.Message)" 'WARN' }
    }
}

function Invoke-DisableServices {
    Write-Log '=== Disabling services ==='
    foreach ($svc in $script:Services) {
        $name = $svc.Name
        # Try sc.exe first (SCM API)
        $out = (& sc.exe config $name start= disabled 2>&1) -join ' '
        if ($out -match 'FAILED') {
            Write-Log "  sc config ${name} denied, trying registry..." 'WARN'
            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
            if (Test-Path $regPath) {
                try {
                    Set-ItemProperty -Path $regPath -Name 'Start' -Value 4 -Type DWord -ErrorAction Stop
                    Write-Log "Service ${name}: Start -> 4 (registry)"
                } catch { Write-Log "  FAILED ${name}: $($_.Exception.Message)" 'WARN' }
            }
        } else {
            Write-Log "Service ${name}: Start -> Disabled (sc.exe)"
        }
    }
    # Stop running services
    foreach ($name in 'WinDefend','WdNisSvc','SecurityHealthService','wscsvc','MDCoreSvc') {
        & sc.exe stop $name 2>&1 | Out-Null
        Write-Log "Stop requested: $name"
    }
}

function Invoke-RestoreServices {
    Write-Log '=== Restoring services ==='
    $state = Get-State
    foreach ($svc in $script:Services) {
        $name = $svc.Name
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
        $origStart = $svc.OriginalStart
        # Try to use saved state if available
        if ($state -and $state.PSObject.Properties['ServiceStarts']) {
            $saved = $state.ServiceStarts.$name
            if ($null -ne $saved) { $origStart = $saved }
        }
        if (Test-Path $regPath) {
            try {
                Set-ItemProperty -Path $regPath -Name 'Start' -Value ([int]$origStart) -Type DWord -ErrorAction Stop
                Write-Log "Service ${name}: Start -> $origStart"
            } catch { Write-Log "  FAILED ${name} (needs Safe Mode): $($_.Exception.Message)" 'WARN' }
        }
    }
}

function Invoke-DisableEngine {
    Write-Log '=== Killing engine processes ==='
    $names = @('MsMpEng','NisSrv','MpDefenderCoreService','SecurityHealthSvc','SecurityHealthSystray')
    foreach ($n in $names) {
        $procs = @(Get-Process -Name $n -ErrorAction SilentlyContinue)
        foreach ($p in $procs) {
            if ($null -eq $p) { continue }   # StrictMode: skip null pipeline entries
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction Stop
                Write-Log "Killed $($p.ProcessName) ($($p.Id))"
            } catch {
                Write-Log "  $($p.ProcessName): $($_.Exception.Message)" 'WARN'
            }
        }
    }
}

function Invoke-DisableSetMpPreference {
    Write-Log '=== Applying Set-MpPreference ==='
    try {
        Set-MpPreference -DisableRealtimeMonitoring $true -DisableBehaviorMonitoring $true `
            -DisableIOAVProtection $true -DisableScriptScanning $true -DisableArchiveScanning $true `
            -DisableRemovableDriveScanning $true -PUAProtection 0 -SubmitSamplesConsent 2 -ErrorAction Stop
        Write-Log 'Set-MpPreference applied.'
    } catch { Write-Log "Set-MpPreference: $($_.Exception.Message)" 'WARN' }
}

function Invoke-RestoreSetMpPreference {
    Write-Log '=== Restoring Set-MpPreference ==='
    try {
        Set-MpPreference -DisableRealtimeMonitoring $false -DisableBehaviorMonitoring $false `
            -DisableIOAVProtection $false -DisableScriptScanning $false -DisableArchiveScanning $false `
            -DisableRemovableDriveScanning $false -PUAProtection 2 -SubmitSamplesConsent 1 -ErrorAction Stop
        Write-Log 'Set-MpPreference restored.'
    } catch { Write-Log "Set-MpPreference: $($_.Exception.Message)" 'WARN' }
}

# ============================================================
#  SAFE MODE HELPERS
# ============================================================
function Write-SafeReg {
    $lines = @('Windows Registry Editor Version 5.00', '')
    $lines += '; === Defender service disable payload (Start=4) ==='
    foreach ($svc in $script:Services) {
        $lines += ''
        $lines += "[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\$($svc.Name)]"
        $lines += '"Start"=dword:00000004'
    }
    $lines | Set-Content $script:SafeReg -Encoding ASCII
    Write-Log "Safe-mode .reg written -> $($script:SafeReg)"
}

function Invoke-ArmSafeMode {
    Write-Log '=== Arming safe mode ==='
    Write-SafeReg
    $out = (& bcdedit /set '{current}' safeboot minimal 2>&1) -join ' '
    Write-Log "bcdedit: $out"
    Write-Host ''
    Write-Host '  Safe Mode is now ARMED.' -ForegroundColor Yellow
    Write-Host '  1. Reboot -> boots into Safe Mode' -ForegroundColor Gray
    Write-Host "  2. Run:  $env:LOCALAPPDATA\DisableDefenderW11\DisableDefenderW11.ps1 safe-mode-apply" -ForegroundColor Gray
    Write-Host '  3. Reboots back to normal' -ForegroundColor Gray
    Write-Host ''
}

function Invoke-ClearSafeMode {
    Write-Log '=== Clearing safe boot ==='
    $out = (& bcdedit /deletevalue '{current}' safeboot 2>&1) -join ' '
    Write-Log "bcdedit: $out"
    Write-Host '  Safe boot flag cleared.' -ForegroundColor Green
}

function Invoke-SafeModeApply {
    # Called from (or during) Safe Mode: disable the Defender services, sweep
    # everything else we can apply (idempotent), clear the safeboot flag,
    # then reboot back to normal mode. No second Safe Mode cycle needed.
    #
    # Service writes go through the Service Control Manager (sc config), NOT
    # a .reg import: on recent builds WinDefend is listed in the SafeBoot
    # service set, so it (and friends) keep RUNNING inside Safe Mode and lock
    # their own registry keys - reg.exe import gets "keys are open by the
    # system" and only writes the keys of services that happened not to run.
    # The SCM holds its own handle with write access, so sc config succeeds
    # where reg import is denied. The .reg payload stays as a fallback.
    Write-Log '=== Safe Mode apply ==='

    # ---- Disable services via SCM ---------------------------------------
    Write-Host '  Disabling services via SCM (sc config)...' -ForegroundColor Yellow
    $failed = @()
    foreach ($svc in $script:Services) {
        $out = (& sc.exe config $svc.Name 'start=' 'disabled' 2>&1) -join ' '
        Write-Log "  sc config $($svc.Name): $out"
        $regItem = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($svc.Name)" -ErrorAction SilentlyContinue
        $v = if ($regItem) { $regItem.Start } else { '?' }
        $ok = $v -eq 4
        if (-not $ok) { $failed += $svc.Name }
        $color = if ($ok) { 'Green' } else { 'Red' }
        Write-Host "    $($svc.Name): Start=$v" -ForegroundColor $color
    }

    # ---- Fallback for stragglers: stop them, then import the .reg --------
    if ($failed.Count -gt 0) {
        Write-Host "  [!] SCM rejected: $($failed -join ', ') - falling back to .reg payload" -ForegroundColor Yellow
        $payload = $null
        foreach ($candidate in @($script:SafeReg, (Join-Path $PSScriptRoot 'disable-defender-safe.reg'))) {
            if (Test-Path $candidate) { $payload = $candidate; break }
        }
        if (-not $payload) { Write-SafeReg; $payload = $script:SafeReg }
        Write-Log "Fallback payload: $payload"
        foreach ($name in $failed) {
            $out = (& sc.exe stop $name 2>&1) -join ' '
            Write-Log "  sc stop ${name}: $out"
        }
        Start-Sleep -Seconds 3
        $out = & reg.exe import $payload 2>&1
        Write-Log "reg import: $($out -join ' ')"
    }

    # ---- Verify Start values -------------------------------------------
    Write-Host '  Verifying Start values...' -ForegroundColor Yellow
    $allOk = $true
    foreach ($svc in $script:Services) {
        $reg = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($svc.Name)" -ErrorAction SilentlyContinue
        $start = if ($reg) { $reg.Start } else { '?' }
        $ok = $start -eq 4
        if (-not $ok) { $allOk = $false }
        $color = if ($ok) { 'Green' } else { 'Red' }
        Write-Host "    $($svc.Name): Start=$start" -ForegroundColor $color
        Write-Log "  $($svc.Name).Start = $start"
    }

    # ---- Best-effort sweep of everything else (idempotent) -------------
    # Task Scheduler / MpPreference cmdlets may not work fully in Safe
    # Mode - failures are logged and non-fatal. Re-apply after reboot if
    # anything warns.
    try { Invoke-DisablePolicies }        catch { Write-Log "  policies sweep: $($_.Exception.Message)" 'WARN' }
    try { Invoke-DisableTasks }           catch { Write-Log "  tasks sweep: $($_.Exception.Message)" 'WARN' }
    try { Invoke-DisableEngine }          catch { Write-Log "  engine sweep: $($_.Exception.Message)" 'WARN' }
    try { Invoke-DisableSetMpPreference } catch { Write-Log "  mpref sweep: $($_.Exception.Message)" 'WARN' }

    # ---- Clear the safeboot flag (never leave it armed) -----------------
    # Routed through cmd.exe so {current} survives quoting intact.
    Write-Host '  Clearing safeboot flag...' -ForegroundColor Green
    $bc = (& cmd.exe /c 'bcdedit /deletevalue {current} safeboot' 2>&1) -join ' '
    Write-Log "bcdedit clear: $bc"

    Write-Host ''
    if ($allOk) {
        Write-Host '  ALL DONE - all Defender services disabled (Start=4).' -ForegroundColor Green
    } else {
        Write-Host '  [!] Some Start values did not apply. Check the log.' -ForegroundColor Red
    }

    # ---- Reboot back to normal (30s abort window) -----------------------
    Write-Host '  Rebooting to normal mode in 30s  (shutdown /a to abort)' -ForegroundColor Yellow
    & shutdown.exe /r /t 30
    Write-Log 'Reboot initiated.'
    return $allOk
}

# ============================================================
#  SPECTRE.CONSOLE UI
# ============================================================

# Human-friendly labels shown in the checkbox tree and confirm panel.
# Keys (rt, beh, ...) are the internal component IDs used everywhere else.
$script:ComponentLabels = [ordered]@{
    'rt'     = 'Disable real-time protection'
    'beh'    = 'Disable behavior monitoring'
    'ioav'   = 'Disable IOAV (downloads & email attachments) scanning'
    'oap'    = 'Disable on-access protection'
    'scr'    = 'Disable script scanning (PowerShell & scripts)'
    'async'  = 'Disable async scanning when files open'
    'scan'   = 'Disable all scan policies (full, quick, custom...)'
    'sig'    = 'Disable signature & security intelligence updates'
    'cloud'  = 'Disable cloud/MAPS reporting & sample submission'
    'tasks'  = 'Disable the 4 Defender scheduled tasks'
    'sc'     = 'Silence Security Center (no banners, tray hidden)'
    'mpref'  = 'Apply live Set-MpPreference toggles'
    'svcs'   = 'Disable Defender services (requires SAFE MODE)'
    'engine' = 'Kill running Defender engine processes'
}

function Show-CheckboxUI {
    <#
    .SYNOPSIS
        Shows the interactive checkbox UI for selecting what to disable.
        Returns a hashtable of selected component IDs.
    #>
    Import-SpectreConsole

    $components = $script:ComponentLabels

    # ---- Build the Spectre.Console prompt (0.57.2 flat, property-based API) ----
    # NOTE: pwsh does NOT resolve C# extension methods as instance methods, so the
    # fluent helpers (AddChoiceGroup / Select) are invoked statically via the
    # MultiSelectionPromptExtensions class. Everything else is a settable property.
    $ext     = [Spectre.Console.MultiSelectionPromptExtensions]
    $prompt  = [Spectre.Console.MultiSelectionPrompt[string]]::new()
    $prompt.Title          = '[bold]Defender Manager[/] [gray]— select components to disable[/]'
    $prompt.PageSize       = 16
    $prompt.WrapAround     = $true
    $prompt.Required       = $false
    $prompt.InstructionsText = '[gray]↑↓ navigate · Space toggle · Enter confirm · Esc cancel[/]'
    $prompt.MoreChoicesText   = '[gray](↑↓ to scroll)[/]'

    # Grouped tree: group name is a non-selectable header (Mode=Leaf), Space on a
    # group cascades to all its children; Show() returns only the selected leaves.
    $groups = @(
        @{ Name = '[gray]Protection Policies[/]'; Items = @('rt','beh','ioav','oap','scr','async','scan','sig','cloud') }
        @{ Name = '[gray]Tasks & Services[/]';    Items = @('tasks','sc','mpref','svcs','engine') }
    )

    foreach ($grp in $groups) {
        # Choices are the human-friendly LABELS (Spectre uses the choice string
        # as both display text and value); mapped back to IDs after Show().
        # AddChoiceGroup returns the prompt (fluent) - void it so it doesn't leak
        # into the function's pipeline output and corrupt the returned hashtable.
        $grpLabels = @($grp.Items | ForEach-Object { $components[$_] })
        $null = $ext::AddChoiceGroup($prompt, $grp.Name, [string[]]$grpLabels)
    }

    # Pre-select everything except services (safe mode required)
    foreach ($id in $components.Keys) {
        if ($id -ne 'svcs') { $null = $ext::Select($prompt, $components[$id]) }
    }

    $result = $prompt.Show([Spectre.Console.AnsiConsole]::Console)
    if (-not $result) { return $null }  # cancelled (Esc) or nothing selected

    # Show() returned the selected LABELS - map back to internal IDs,
    # preserving definition order
    $selected = [ordered]@{}
    foreach ($id in $components.Keys) {
        $selected[$id] = ($result -contains $components[$id])
    }
    return $selected
}

function Show-Status {
    $status = Get-DefenderStatus
    Write-Host ''
    Write-Host '  ┌─────────────────────────────────────────────┐' -ForegroundColor DarkCyan
    Write-Host '  │           DEFENDER STATUS                   │' -ForegroundColor DarkCyan
    Write-Host '  └─────────────────────────────────────────────┘' -ForegroundColor DarkCyan
    Write-Host ''
    Write-Host "  Timestamp:        $($status.Timestamp)" -ForegroundColor Gray

    # AMService
    $amColor = if ($status.AMServiceEnabled) { 'Red' } else { 'Green' }
    $amText  = if ($status.AMServiceEnabled) { 'Enabled' } else { 'Disabled' }
    Write-Host "  AM Service:       " -NoNewline; Write-Host $amText -ForegroundColor $amColor

    $rtColor = if ($status.RealTimeEnabled) { 'Red' } else { 'Green' }
    $rtText  = if ($status.RealTimeEnabled) { 'ON' } else { 'OFF' }
    Write-Host "  Real-time:        " -NoNewline; Write-Host $rtText -ForegroundColor $rtColor

    $tpColor = if ($status.IsTamperProtected) { 'Red' } else { 'Green' }
    $tpText  = if ($status.IsTamperProtected) { 'ON' } else { 'OFF' }
    Write-Host "  Tamper Protection:" -NoNewline; Write-Host " $tpText" -ForegroundColor $tpColor

    Write-Host "  Mode:             $($status.AMRunningMode)" -ForegroundColor Gray
    Write-Host "  Policy values:    $($status.PolicyCount) / $($script:PolicyKeys.Count + $script:SCPolicyKeys.Count)" -ForegroundColor Gray
    $safeText  = if ($null -eq $status.SafebootArmed) { 'unknown (bcdedit needs admin)' }
                 elseif ($status.SafebootArmed)        { 'ARMED' }
                 else                                 { 'not armed' }
    $safeColor = if ($status.SafebootArmed) { 'Yellow' } else { 'Gray' }
    Write-Host "  Safe Mode:        $safeText" -ForegroundColor $safeColor

    Write-Host ''
    Write-Host '  Processes:' -ForegroundColor DarkCyan
    if ($status.Processes.Count -eq 0) {
        Write-Host '    (none)' -ForegroundColor Green
    } else {
        foreach ($p in $status.Processes) { Write-Host "    $p" -ForegroundColor Yellow }
    }

    Write-Host ''
    Write-Host '  Services:' -ForegroundColor DarkCyan
    foreach ($svc in $script:Services) {
        $info = $status.Services[$svc.Name]
        if ($info) {
            $stColor = if ($info.RegStart -eq 4) { 'Green' } else { 'Yellow' }
            Write-Host "    $($svc.Name.PadRight(22)) $($info.Status.ToString().PadRight(10)) Start=$($info.RegStart)" -ForegroundColor $stColor
        }
    }

    Write-Host ''
    Write-Host '  Scheduled Tasks:' -ForegroundColor DarkCyan
    foreach ($kv in $status.Tasks.GetEnumerator()) {
        $tColor = if ($kv.Value -eq 'Disabled') { 'Green' } else { 'Yellow' }
        Write-Host "    $($kv.Key.PadRight(42)) $($kv.Value)" -ForegroundColor $tColor
    }
    Write-Host ''
}

function Show-ConfirmDisable {
    param($Selected)   # untyped: an [ordered] hashtable loses key order if coerced to [hashtable]
    $componentLabels = $script:ComponentLabels
    Write-Host ''
    Write-Host '  ┌─────────────────────────────────────────────┐' -ForegroundColor DarkCyan
    Write-Host '  │  SELECTED COMPONENTS:                       │' -ForegroundColor DarkCyan
    Write-Host '  └─────────────────────────────────────────────┘' -ForegroundColor DarkCyan
    foreach ($id in $Selected.Keys) {
        $label = $componentLabels[$id]
        if ($Selected[$id]) {
            Write-Host "    [X] $label" -ForegroundColor Green
        } else {
            Write-Host "    [ ] $label" -ForegroundColor DarkGray
        }
    }
    Write-Host ''
    $confirm = [Spectre.Console.ConfirmationPrompt]::new('Proceed with selected items?')
    $confirm.DefaultValue = $true
    $confirm.RequireEnter = $true
    return $confirm.Show([Spectre.Console.AnsiConsole]::Console)
}

# ============================================================
#  MAIN EXECUTION
# ============================================================
function Invoke-DisableDefenderW11 {
    param(
        [Parameter(Position = 0)]
        [string]$Command = 'interactive'
    )

    Import-SpectreConsole

    # ---- Parse command ----
    switch ($Command.ToLower()) {
        'status' {
            # Read-only command - no elevation needed (safeboot check degrades gracefully)
            if (-not (Test-Admin)) { Write-Log 'status: running without elevation (read-only)' }
            Show-Status
            return
        }
        'uitest' {
            # Preview the checkbox UI + confirmation without applying anything
            Write-Log '=== UI test (preview only) ==='
            Show-Status
            $selected = Show-CheckboxUI
            if (-not $selected) { Write-Host '  Cancelled.' -ForegroundColor Yellow; return }
            Write-Host ''
            Write-Host '  Selection map:' -ForegroundColor DarkCyan
            foreach ($id in $selected.Keys) {
                $mark = if ($selected[$id]) { '[X]' } else { '[ ]' }
                $mc   = if ($selected[$id]) { 'Green' } else { 'DarkGray' }
                Write-Host "    $mark $id - $($script:ComponentLabels[$id])" -ForegroundColor $mc
            }
            $ok = Show-ConfirmDisable -Selected $selected
            Write-Host "  Confirmed: $ok" -ForegroundColor Gray
            Write-Log "UI test done. confirmed=$ok"
            return
        }
        'disable' {
            Request-Elevation -ForwardCommand 'disable'
            Write-Log '=== FORCE DISABLE ==='
            Invoke-DisablePolicies
            Invoke-DisableTasks
            Invoke-DisableServices
            Invoke-DisableEngine
            Invoke-DisableSetMpPreference
            Save-State -State @{
                ServiceStarts = ($script:Services | ForEach-Object { $_.Name + '=' + $_.OriginalStart }) -join ';'
            }
            Write-Log '=== Force disable complete ==='
            Show-Status
            return
        }
        'restore' {
            Request-Elevation -ForwardCommand 'restore'
            Write-Log '=== FORCE RESTORE ==='
            Invoke-RestorePolicies
            Invoke-RestoreTasks
            Invoke-RestoreServices
            Invoke-RestoreSetMpPreference
            Write-Log '=== Force restore complete ==='
            Show-Status
            return
        }
        'safe-mode' {
            Request-Elevation -ForwardCommand 'safe-mode'
            Invoke-ArmSafeMode
            return
        }
        'safe-mode-apply' {
            # Called from (or during) Safe Mode. Self-elevates - the token may
            # still be filtered depending on how the script was launched.
            Request-Elevation -ForwardCommand 'safe-mode-apply'
            Invoke-SafeModeApply
            return
        }
        'uninstall-safe' {
            Request-Elevation -ForwardCommand 'uninstall-safe'
            Invoke-ClearSafeMode
            return
        }
        default {
            # Interactive mode
            Request-Elevation -ForwardCommand 'interactive'
            Write-Log '=== Interactive mode ==='

            # Show current status first
            Show-Status

            # Show the checkbox UI
            Write-Host ''
            Write-Host '  ┌─────────────────────────────────────────────┐' -ForegroundColor DarkCyan
            Write-Host '  │  DISABLE DEFENDER - SELECT COMPONENTS      │' -ForegroundColor DarkCyan
            Write-Host '  └─────────────────────────────────────────────┘' -ForegroundColor DarkCyan
            Write-Host ''

            $selected = Show-CheckboxUI
            if (-not $selected) {
                Write-Host '  Cancelled.' -ForegroundColor Yellow
                return
            }

            # Confirm
            $ok = Show-ConfirmDisable -Selected $selected
            if (-not $ok) {
                Write-Host '  Cancelled.' -ForegroundColor Yellow
                return
            }

            # Apply
            Write-Log '=== Applying selected components ==='
            $anyService = $false

            # Policies
            $policyIds = @('rt','beh','ioav','oap','scr','async','scan','sig','cloud')
            if ($policyIds | Where-Object { $selected[$_] }) {
                Write-PolicyKeys -Keys $script:PolicyKeys
            }
            if ($selected['sc']) {
                Write-PolicyKeys -Keys $script:SCPolicyKeys
            }
            if ($selected['tasks']) { Invoke-DisableTasks }
            if ($selected['mpref']) { Invoke-DisableSetMpPreference }
            if ($selected['engine']) { Invoke-DisableEngine }
            if ($selected['svcs']) {
                $anyService = $true
                Invoke-DisableServices
            }

            # Save state
            $svcStarts = ($script:Services | ForEach-Object { "$($_.Name)=$($_.OriginalStart)" }) -join ';'
            Save-State -State @{
                ServiceStarts = $svcStarts
                SelectedComponents = ($selected.Keys | Where-Object { $selected[$_] }) -join ','
            }

            Write-Log '=== Disable complete ==='

            if ($anyService) {
                Write-Host ''
                Write-Host '  ┌─────────────────────────────────────────────┐' -ForegroundColor Yellow
                Write-Host '  │  SAFE MODE REQUIRED FOR SERVICE VALUES      │' -ForegroundColor Yellow
                Write-Host '  └─────────────────────────────────────────────┘' -ForegroundColor Yellow
                Write-Host ''
                Write-Host '  Service Start values are protected by the' -ForegroundColor Gray
                Write-Host '  running Defender services. To disable them:' -ForegroundColor Gray
                Write-Host ''
                Write-Host "    1. Run:  $env:LOCALAPPDATA\DisableDefenderW11\DisableDefenderW11.ps1 safe-mode" -ForegroundColor White
                Write-Host '    2. Reboot into Safe Mode' -ForegroundColor White
                Write-Host "    3. Run:  $env:LOCALAPPDATA\DisableDefenderW11\DisableDefenderW11.ps1 safe-mode-apply" -ForegroundColor White
                Write-Host ''
                Write-Host '  Or run the .reg file manually in Safe Mode.' -ForegroundColor Gray
                Write-Host ''
            } else {
                Show-Status
            }
        }
    }
}

# ============================================================
#  ENTRY POINT
# ============================================================
$script:Command = if ($args.Count -gt 0) { $args[0] } else { 'interactive' }

try {
    Invoke-DisableDefenderW11 -Command $script:Command
} catch {
    Write-Log "FATAL: $($_.Exception.Message)`n$($_.ScriptStackTrace)" 'ERROR'
    if (-not (Test-Admin)) {
        Write-Host "`n[ERROR] $($_.Exception.Message)" -ForegroundColor Red
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    }
    exit 1
}