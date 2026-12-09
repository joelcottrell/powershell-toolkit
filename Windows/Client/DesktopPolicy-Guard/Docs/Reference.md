# Configuration reference

| Property | Meaning |
| --- | --- |
| `SchemaVersion` | Current schema is 2. Missing version and version 1 are migrated on service install or refresh. |
| `Profile` | `PhysicalWorkstation` or `CloudPC`. New installs default to `PhysicalWorkstation`. Pass `-Profile` to select a target explicitly. |
| `CheckIntervalSeconds` | Other checks and heartbeat, 5–300 seconds. Edge uses a separate 300-second timer and runs immediately at startup. |
| `CSClipLevel` | Expected client-to-server policy on Cloud PCs. Use `null` for observation or a value from 0 to 4 defined for the approved target. |
| `RestoreLocalClipboardHistory` | Explicitly authorizes restoring `EnableClipboardHistory` for loaded user hives when the checked policy permits it. Default `false`. |
| `MachineRegistry`, `UserRegistry` | Legacy custom DWORD watch entries are retained as observations. Values appear in local status and drift records, so use only approved registry values. |
| `RemoveShortcuts`, `ShortcutNames` | Optional cleanup of named `.lnk` files in the Public Desktop. User desktop checks are audit-only. |
| `LogMaxSizeMB`, `LogRetentionCount` | Text log rotation. The drift journal maintains a current and a previous file of approximately 5 MB each. |
| `AppUpdates` | Default is disabled with `AllowList` mode. [WinGet maintenance](AppUpdate-Maintenance.md) |

Upgrades preserve existing profile, registry entries, unknown fields and maintenance options. An explicit installer profile or maintenance mode takes precedence over that saved option. Restart the service after editing configuration. Back up the existing configuration before upgrading.

`Compliant` matches the expected DWORD. `NotConfigured` means a policy or RDP indicator is missing. `PolicyConflict` identifies a policy or RDP indicator that differs from the expected value. `PolicyRestricted` means a checked policy guards the local preference. `Observed` indicates a diagnostic without a target. `Drift`, `Remediated`, and `Error` represent an unmet expectation, a verified local write, and a failed observation or write. An error-free heartbeat means checks ran successfully and can still include policy conflicts.

`fDisableClip` is checked separately at the host policy and RDP listener. The configured `CSClipLevel` expectation is checked in machine and loaded-user policy. Session policy can depend on the OS build, the most restrictive client and host configuration, and the Windows 365 connection settings. [Microsoft clipboard redirection reference](https://learn.microsoft.com/en-us/azure/virtual-desktop/clipboard-transfer-direction-data-types)
