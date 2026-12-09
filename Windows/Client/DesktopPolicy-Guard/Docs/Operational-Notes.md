# Deployment and rollback

## Prepare

1. Use the reviewed feature-branch revision for both devices. Stage the project files in a directory controlled by administrators. The target must have 64-bit Windows PowerShell 5.1. If scheduling WinGet, use an elevated PowerShell 7 session under the administrator account that will run it.
2. Export the existing `config.json` and document any custom service ID, task identity, approved clipboard directions, and existing monitors. Keep one active monitor per device after pilot acceptance. Retire older monitors through their original uninstall procedure after reviewing what they own.
3. Use a dedicated directory directly under ProgramData. The installer validates existing directory ownership, write access and reparse points, then restricts the root to Administrators and LocalSystem. If a legacy location fails the checks, back up the config and use a new dedicated location or have the existing ACL reviewed.
4. Review the dry run. When supplying WinSW offline, use the official WinSW 2.12.0 x64 release and pass `-WinSWSourcePath` and an independently verified `-WinSWSha256`. The pinned online download checks the asset size and verifies its hash when you supply one. [WinSW release](https://github.com/winsw/winsw/releases/tag/v2.12.0)

## Pilot

Run in an elevated shell only after deployment approval. Select the matching profile on each device.

```powershell
# Physical workstation
.\Install-DesktopPolicyGuardService.ps1 -Profile PhysicalWorkstation -WhatIf

# Windows 365 Cloud PC
.\Install-DesktopPolicyGuardService.ps1 -Profile CloudPC -WhatIf
```

After the preview, run the matching command without `-WhatIf`. For the combined installer, use `Install-DesktopPolicyGuard.ps1` with the same profile. Add `-EnableAppUpdates` only if approved for the target. The standalone service installer can be used on systems without WinGet.

## Acceptance

- Verify the service state, profile, fresh heartbeat and absence of check errors. Existing policy differences appear in `Settings`.
- Observe two successive Edge check times about 300 seconds apart. Confirm browser policy in `edge://policy` and account sync in the Edge profile. Use the policy owner to investigate conflicts.
- With harmless text, test Win+V independently on each device. Reconnect the RDP session and test client-to-host and host-to-client separately against approved expectations. The service reads registry indicators and does not measure real clipboard transfer.
- Review `Logs\PolicyDrift.jsonl`, policy event metadata in status, and Application event 1100 if a transition occurred. GPO and MDM event IDs are correlation evidence. Use Resultant Set of Policy and the management console to confirm ownership.
- If maintenance was approved, run `Test-AppUpdateMaintenance.ps1` in the task owner's session and check its report and exit status before allowing scheduled updates.

```powershell
Get-Service DesktopPolicyGuard
Get-Content 'C:\ProgramData\DesktopPolicy-Guard\Status\status.json' -Raw | ConvertFrom-Json
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='DesktopPolicyGuard'; Id=1100} -MaxEvents 10
```

## Rollback or remove

A failed service refresh attempts to restore the previous service files and running state. If rollback itself fails, the error identifies the backup staging directory. A combined installation can leave a healthy service installed if task registration fails. Retry the task installer independently or remove both components.

Preview each removal with `-WhatIf` and use the original service ID, task identity and install directory.

```powershell
.\Remove-AppUpdateMaintenance.ps1 -RemoveInstalledScript -WhatIf
.\Remove-DesktopPolicyGuardService.ps1 -RemoveInstalledFiles -WhatIf
```

Remove the task first, then stop and remove the service. Config, local logs, status and WinGet pins are retained. To return to an earlier approved build, reinstall it with its backed-up configuration.
