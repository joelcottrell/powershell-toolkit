# DesktopPolicy-Guard

DesktopPolicy-Guard checks Windows desktop settings from a WinSW service. Select `PhysicalWorkstation` for the RDP client or `CloudPC` for the Windows 365 session host. A separate optional task runs WinGet in the installing administrator's interactive session.

| Check | PhysicalWorkstation | CloudPC |
| --- | --- | --- |
| Edge Sync policy | Machine and loaded-user `SyncDisabled` every five minutes | Same |
| Clipboard history and cloud clipboard | Windows policy, PolicyManager state and loaded-user preferences | Same |
| RDP clipboard | Client `DisableClipboardRedirection` indicators | Host `fDisableClip`, client-to-server `CSClipLevel`, server-to-client `SCClipLevel`, and listener state |

The Edge check reports whether policy permits sync. Check `edge://policy` for effective policy and `edge://settings/profiles/sync` for the signed-in profile's sync state. Policy registry checks cannot verify sign-in, account entitlement, service health, or actual synchronization. Edge policy changes belong in the authoritative management channel. [Microsoft Edge policy reference](https://learn.microsoft.com/deployedge/microsoft-edge-policies/syncdisabled)

The only automatic registry repair is the loaded user's `EnableClipboardHistory` DWORD. It requires explicit configuration and stays blocked when the checked Windows policy or MDM state denies clipboard history. Setup defaults to reporting. See the [configuration reference](Docs/Reference.md) for migration and setting states.

## Install and verify

Use the [deployment instructions](Docs/Operational-Notes.md) for dry runs, a two-device pilot, acceptance checks, and rollback. The service uses 64-bit Windows PowerShell 5.1. The combined installer and optional WinGet maintenance use elevated PowerShell 7. The default root is `C:\ProgramData\DesktopPolicy-Guard`.

```powershell
.\Install-DesktopPolicyGuardService.ps1 -Profile PhysicalWorkstation -WhatIf
.\Install-DesktopPolicyGuardService.ps1 -Profile CloudPC -WhatIf
```

Select the matching command on each approved target and remove `-WhatIf` only for the approved pilot. Use the combined installer when the machine also needs app maintenance. [WinGet maintenance](Docs/AppUpdate-Maintenance.md)

`Status\status.json` is the service heartbeat. Each row includes scope, observed value and type, desired value, result and check time. `Logs\PolicyDrift.jsonl` records initial exceptions and later transitions. The Application log uses source `DesktopPolicyGuard`, event 1100. The heartbeat includes recent Group Policy and MDM event metadata captured on transitions. Logs collect setting values and policy metadata only. Clipboard contents are never read.

## Test and remove

```powershell
Invoke-Pester .\Tests\DesktopPolicy-Guard.Tests.ps1
.\Test-DesktopPolicyGuard.ps1
.\Remove-AppUpdateMaintenance.ps1 -WhatIf
.\Remove-DesktopPolicyGuardService.ps1 -WhatIf
```

After installation, the guard test writes a separate `Status\audit-status.json`. Run the maintenance uninstaller before the service uninstaller if the task was installed. Supply the original service ID, task identity and install directory if customized. The removal scripts preserve configuration and logs. The app maintenance uninstaller preserves existing WinGet pins.

## Author

Joel Cottrell. See the repository license and [changelog](CHANGELOG.md).
