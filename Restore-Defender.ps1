# =============================================================================
#  DisableDefenderW11.ps1 (Restore-Defender companion)
#  Reverses the disable performed by DisableDefenderW11.ps1 using the saved state JSON.
#  - Removes every policy key we created (restores prior value if it existed)
#  - Re-enables the 4 Defender scheduled tasks
#  - Restores service Start values
#  - Reboots into Defender
#  Run ELEVATED (either engine works):
#    powershell -NoProfile -ExecutionPolicy Bypass -File .\Restore-Defender.ps1
#    pwsh       -NoProfile -ExecutionPolicy Bypass -File .\Restore-Defender.ps1
# =============================================================================
$ErrorActionPreference = 'Stop'
$LogDir  = Join-Path $env:LOCALAPPDATA 'DefenderDisable'
$JsonPath= Join-Path $LogDir 'defender-original-state.json'
$LogFile = Join-Path $LogDir 'restore-log.txt'
function Log($m){ $l='[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'),$m; Write-Host $l; Add-Content $LogFile $l }

$princ=[Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if(-not $princ.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){
    Log 'Not elevated - relaunching...'
    # Relaunch with the SAME engine running this script (pwsh or powershell.exe).
    $engineExe = $null
    try { $engineExe = (Get-Process -Id $PID).Path } catch { $engineExe = $null }
    if (-not $engineExe) {
        if ($PSEdition -eq 'Core') { $engineExe = 'pwsh' } else { $engineExe = 'powershell.exe' }
    }
    $child = Start-Process $engineExe -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"") -Wait -PassThru
    exit $child.ExitCode
}
Log '=== Restoring Windows Defender ==='
if(-not (Test-Path $JsonPath)){ Log 'No state JSON found - removing policy keys only.' }
$state = if(Test-Path $JsonPath){ Get-Content $JsonPath -Raw | ConvertFrom-Json } else { $null }

# --- 1. Remove / restore policy keys ----------------------------------------
$polRoot = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'
$scRoot  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center'

if ($state -and $state.Policies) {
    foreach ($prop in $state.Policies.PSObject.Properties) {
        $full = $prop.Name                 # e.g. HKLM:\...\Defender\Real-Time Protection\DisableRealtimeMonitoring
        $old  = $prop.Value
        $idx  = $full.LastIndexOf('\')
        $key  = $full.Substring(0,$idx)
        $name = $full.Substring($idx+1)
        if (-not (Test-Path $key)) { continue }
        if ($null -eq $old) {
            Remove-ItemProperty -Path $key -Name $name -Force -ErrorAction SilentlyContinue
            Log "Removed policy: $name"
        } else {
            Set-ItemProperty -Path $key -Name $name -Value $old
            Log "Restored policy: $name = $old"
        }
    }
} else {
    # Fallback: delete the whole Defender policy tree
    foreach ($r in @($scRoot,$polRoot)) {
        if (Test-Path $r) { Remove-Item -Path $r -Recurse -Force; Log "Removed policy tree: $r" }
    }
}

# --- 2. Security Center policies (always remove) ----------------------------
if (Test-Path $scRoot) { Remove-Item -Path $scRoot -Recurse -Force -ErrorAction SilentlyContinue; Log 'Removed Security Center policy tree.' }

# --- 3. Re-enable tasks ------------------------------------------------------
$taskNames = @('Windows Defender Cache Maintenance','Windows Defender Cleanup','Windows Defender Scheduled Scan','Windows Defender Verification')
foreach ($tn in $taskNames) {
    $tp = '\Microsoft\Windows\Windows Defender\'
    try { Enable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null; Log "Task enabled: $tn" }
    catch { Log "  FAILED task $tn : $($_.Exception.Message)" }
}

# --- 4. Restore service Start values (from exact recorded originals) ---------
# Numeric Start: 0=Boot 1=System 2=Automatic 3=Manual 4=Disabled
$origFile = Join-Path $PSScriptRoot 'service-originals.json'   # shipped next to the script
$map = if (Test-Path $origFile) { Get-Content $origFile -Raw | ConvertFrom-Json }
       else { [pscustomobject]@{ WinDefend=2; WdNisSvc=3; WdNisDrv=3; WdFilter=0; WdBoot=0; SecurityHealthService=3; wscsvc=2; MDCoreSvc=2; Sense=3 } }
foreach ($prop in $map.PSObject.Properties) {
    $name = $prop.Name; $sv = [int]$prop.Value
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
    if (Test-Path $regPath) {
        # In normal mode the running Defender services may veto this write;
        # if denied, re-run this script from Safe Mode.
        try {
            Set-ItemProperty -Path $regPath -Name 'Start' -Value $sv -Type DWord -ErrorAction Stop
            Log "Service ${name} : Start=$sv"
        } catch { Log "Service ${name} : Write DENIED ($sv) - re-run from Safe Mode" }
    }
}

# --- 5. Re-enable via Set-MpPreference (best effort) -------------------------
try {
    Set-MpPreference -DisableRealtimeMonitoring $false -DisableBehaviorMonitoring $false `
        -DisableIOAVProtection $false -DisableOnAccessProtection $false -PUAProtection 2 -ErrorAction SilentlyContinue
    Log 'Set-MpPreference re-enabled.'
} catch { Log "Set-MpPreference failed (expected until reboot): $($_.Exception.Message)" }

Log '=== Restore complete. REBOOT now for full re-arm. ==='
Write-Host ''
Write-Host 'Reboot to finish. After reboot, check:' -ForegroundColor Yellow
Write-Host '  Get-MpComputerStatus | fl AMServiceEnabled,RealTimeProtectionEnabled,IsTamperProtected'