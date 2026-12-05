@echo off
:: ============================================================
::  Apply-SafeModeDisable.bat  -- RUN THIS IN SAFE MODE
::  1. Imports the Start=4 registry payload (unprotected in Safe Mode)
::  2. Clears the safeboot flag so the next boot is normal
::  3. Reboots
:: ============================================================
echo === Applying Defender service disable ===

reg import "%~dp0disable-defender-safe.reg"
if errorlevel 1 (
    echo [!] reg import failed. Are you sure this is Safe Mode?
    pause
    exit /b 1
)

echo.
echo --- Verifying Start values ---
for %%S in (WinDefend WdNisSvc WdNisDrv WdFilter WdBoot SecurityHealthService wscsvc MDCoreSvc) do (
    reg query "HKLM\SYSTEM\CurrentControlSet\Services\%%S" /v Start 2>nul | findstr "Start" >nul && (
        for /f "tokens=3" %%V in ('reg query "HKLM\SYSTEM\CurrentControlSet\Services\%%S" /v Start 2^>nul ^| findstr "Start"') do echo   %%S = %%V
    )
)

echo.
echo --- Clearing safeboot flag ---
bcdedit /deletevalue "{current}" safeboot

echo.
echo === Done. Rebooting in 10 seconds (Ctrl+C to cancel) ===
shutdown /r /t 10