# =============================================================================
#  install.ps1 -- instant installer for DisableDefenderW11 (no clone, no zip)
#  From Windows PowerShell 5.1 or pwsh 7+:
#    irm https://raw.githubusercontent.com/katsuotz/DisableDefenderW11/main/install.ps1 | iex
#  Downloads the tool into %LOCALAPPDATA%\DisableDefenderW11 and launches it.
#  Re-running refreshes the files in place.
# =============================================================================
$ErrorActionPreference = 'Stop'

$Base  = 'https://raw.githubusercontent.com/katsuotz/DisableDefenderW11/main'
$Files = @('DisableDefenderW11.ps1', 'Restore-Defender.ps1', 'service-originals.json', 'Apply-SafeModeDisable.bat')
$Dir   = Join-Path $env:LOCALAPPDATA 'DisableDefenderW11'

New-Item -ItemType Directory -Force -Path $Dir | Out-Null

# raw.githubusercontent.com requires TLS 1.2; PS 5.1 may default lower.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

foreach ($f in $Files) {
    Write-Host "Downloading $f ..."
    Invoke-WebRequest -Uri "$Base/$f" -OutFile (Join-Path $Dir $f) -UseBasicParsing
}

Write-Host "Installed to $Dir" -ForegroundColor Green

# Launch the main script with the SAME engine (it self-elevates via UAC).
# Extra arguments are forwarded, e.g.: .\install.ps1 status
$main = Join-Path $Dir 'DisableDefenderW11.ps1'
& (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $main @args
exit $LASTEXITCODE