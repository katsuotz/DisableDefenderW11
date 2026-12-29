# DisableDefenderW11

**An interactive PowerShell CLI that permanently disables (and restores) Microsoft Defender on Windows 11 (and Windows 10) — including 24H2/26H2 where tamper protection and running services fight back.**

## Usage

Run from PowerShell:

```powershell
irm https://raw.githubusercontent.com/katsuotz/DisableDefenderW11/main/install.ps1 | iex
```

### Check protection status

Open PowerShell in `%LOCALAPPDATA%\DisableDefenderW11` (the instant-install folder), or in the repo folder after cloning:

```powershell
.\DisableDefenderW11.ps1 status
```

Needs no administrator rights and changes nothing. Read the labels, not the colors: the tool displays **Enabled** and **ON** in red.

### Restore

From the same folder, then approve the Windows administrator prompt:

```powershell
.\DisableDefenderW11.ps1 restore
```

Removes the tool's policies, re-enables the scheduled tasks, and restores service start values and real-time protection. Check the output for failures, then restart Windows. To confirm afterwards:

```powershell
Get-MpComputerStatus | Select-Object AMServiceEnabled, RealTimeProtectionEnabled
```

Both `True` means Defender is active again. `False` means check **Windows Security → Virus & threat protection** for which antivirus provider is active.

### Restore-Defender.ps1 (standalone)

This script does not read the main tool's `state.json`; it reads `%LOCALAPPDATA%\DefenderDisable\defender-original-state.json`. Without saved policies it removes the existing Defender policy keys, including ones this tool did not create. Prefer `.\DisableDefenderW11.ps1 restore` when the main tool is installed.

## Requirements

- Windows 10/11 (tested on 26H2, build 26300)
- PowerShell 5.1 (Windows PowerShell, in-box) **or** PowerShell 7.2+ (`pwsh`)
- Admin elevation (the script self-elevates via UAC, using whichever engine you launched it with)
- Internet on first run — `Spectre.Console 0.57.2` + `Spectre.Console.Ansi` are auto-downloaded from NuGet (no install needed). On Windows PowerShell 5.1 the netstandard2.0 builds are used, which also fetches a small dependency closure (System.Memory & friends) — same auto-download, no install.

## From a clone

```powershell
# Interactive checkbox UI (elevates itself)
pwsh -NoProfile -File .\DisableDefenderW11.ps1
powershell -NoProfile -File .\DisableDefenderW11.ps1   # works the same on Windows PowerShell 5.1

# Subcommands (identical with pwsh or powershell)
pwsh -NoProfile -File .\DisableDefenderW11.ps1 status          # current state (no elevation needed)
pwsh -NoProfile -File .\DisableDefenderW11.ps1 disable         # force-disable, no UI
pwsh -NoProfile -File .\DisableDefenderW11.ps1 restore         # force-restore, no UI
pwsh -NoProfile -File .\DisableDefenderW11.ps1 safe-mode       # arm safe boot + instructions
pwsh -NoProfile -File .\DisableDefenderW11.ps1 uninstall-safe  # clear the safe boot flag
pwsh -NoProfile -File .\DisableDefenderW11.ps1 uitest          # preview the UI without applying
```

### The Safe Mode flow (service Start values)

1. In the interactive UI, also check **"Disable Defender services (requires SAFE MODE)"** (or run `safe-mode`).
2. `safe-mode` stages `disable-defender-safe.reg` and arms `bcdedit /set {current} safeboot minimal`.
3. Reboot → Windows boots into Safe Mode → run `safe-mode-apply` (or `Apply-SafeModeDisable.bat`): imports the reg payload, verifies `Start=4`, clears the safeboot flag, reboots.
4. Back in normal mode, Defender services no longer start.

> If you log in with a Microsoft account + PIN and Safe Mode complains, use *Safe Mode with Command Prompt* and run `Apply-SafeModeDisable.bat`, or edit offline from WinRE.

## Interactive menu

The checkbox TUI groups settings by component:

```
Defender Manager — select components to disable
> [ ] Protection Policies
    [X] Disable real-time protection
    [X] Disable behavior monitoring
    [X] Disable IOAV (downloads & email attachments) scanning
    [X] Disable on-access protection
    [X] Disable script scanning (PowerShell & scripts)
    [X] Disable async scanning when files open
    [X] Disable all scan policies (full, quick, custom...)
    [X] Disable signature & security intelligence updates
    [X] Disable cloud/MAPS reporting & sample submission
  [ ] Tasks & Services
    [X] Disable the 4 Defender scheduled tasks
    [X] Silence Security Center (no banners, tray hidden)
    [X] Apply live Set-MpPreference toggles
    [ ] Disable Defender services (requires SAFE MODE)
    [X] Kill running Defender engine processes
```

## Why it works on modern builds

On Windows 11 24H2/26H2, Defender protects itself from the inside:

| Defense | Countermeasure used here |
|---|---|
| Defender ignores registry tweaks while running | **Group Policy keys** under `HKLM\SOFTWARE\Policies\Microsoft\Windows Defender` (and Security Center) — Defender honors these itself, verified against `WindowsDefender.admx` |
| Defender deletes the deprecated `DisableAntiSpyware` policy | Expected on recent builds — the service reaps the value itself within seconds. The disable rides on the Real-Time Protection subkeys + `Set-MpPreference` instead |
| Tamper Protection re-enables everything | Turned off first via `Set-MpPreference`, policies take over persistence |
| Scheduled tasks re-enable the engine | All 4 Defender tasks disabled |
| Service `Start` values are write-locked (even with ownership) | **Safe Mode pass** — running Defender services veto writes to their own keys; `bcdedit /set {current} safeboot minimal` + `disable-defender-safe.reg` sets `Start=4` for 9 services/drivers |
| Security Center nags + tray icon | 10 silencing policies (hide banners, hide tray, lock Security app pages) |

## What gets disabled

**Policies** (34 values, `...\Windows Defender\*`): real-time protection, behavior monitoring, IOAV, on-access, script scanning, async scan, all scan types, signature updates, cloud/MAPS + sample submission, and more.

**Security Center** (10 values): hide banners, hide tray icon, disable notifications, lock Windows Security app pages.

**Scheduled tasks** (4): `Windows Defender Scheduled Scan`, `Verification`, `Cache Maintenance`, `Cleanup`.

**Services/drivers** (`Start=4` via the Safe Mode pass — the only reliable write path on 24H2/26H2; `Sense` is not write-protected and may flip even in normal mode): `WinDefend`, `WdNisSvc`, `WdNisDrv`, `WdFilter`, `WdBoot`, `SecurityHealthService`, `wscsvc`, `MDCoreSvc`, `Sense`.

## Files

| File | Purpose |
|---|---|
| `install.ps1` | Bootstrap for `irm ... \| iex` — downloads the files below and launches the tool |
| `DisableDefenderW11.ps1` | The main tool (TUI, disable, restore, safe mode, status) |
| `Restore-Defender.ps1` | [Standalone recovery script](#restore-defenderps1-standalone) with a separate state file |
| `Apply-SafeModeDisable.bat` | Safe Mode applier (reg import → verify → clear safeboot → reboot) |
| `disable-defender-safe.reg` | `Start=4` payload for the 9 services/drivers |
| `service-originals.json` | Service startup values used by the standalone recovery script |

## Troubleshooting

- **"An error occurred trying to start process … canceled by the user"** — you (or something) dismissed the UAC prompt. Just run it again.
- **Policy values not sticking** — check `Get-MpComputerStatus` / `Get-MpPreference`; a re-enable vector may have run. `status` shows the policy count.
- **`DisableAntiSpyware` vanishes right after `disable`** — on recent builds the Defender service deletes this deprecated policy value itself. Expected and harmless: modern Defender ignores it anyway; real-time protection is enforced by the Real-Time Protection subkeys + `Set-MpPreference`.
- **`status` shows "34 / 44" even with everything applied** — the policy counter only scans the 34 Defender policy keys, while the denominator includes the 10 Security Center keys. Both sets are applied; the counter just under-reports.
- **Services still Start=2** — the Safe Mode pass hasn't run yet; that's expected (it's the only write path on 26H2).
- **Chrome logged out after the Safe Mode reboot** — not the script (it never touches Chrome data, DPAPI, or Credential Manager). Safe Mode Minimal doesn't start the full service stack, which invalidates Chrome's App-Bound/DPAPI session tokens. Sign back in once after returning to normal mode.

## License

MIT