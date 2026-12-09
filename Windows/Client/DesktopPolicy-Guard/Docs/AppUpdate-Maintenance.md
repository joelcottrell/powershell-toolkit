# App Update Maintenance

The optional task runs as the installing administrator in their interactive session. It uses PowerShell 7 and WinGet from that account, runs once per scheduled invocation and refuses overlapping scheduled instances. Verify the account can run WinGet before enabling the task. The default schedule is 03:00 local time with start-when-available behavior.

- `AllowList` upgrades only configured exact package IDs. Configured exclusions and `Microsoft.PowerShell` take precedence.
- `All` targets the WinGet community source and checks its excluded packages and pins before attempting a bulk upgrade. It adds and verifies a blocking pin when needed. A gating pin, failed command or unrecognized output can make verification fail and skip the entire bulk upgrade. Review the run report and verify pins manually if the WinGet output format or language differs.
- `IncludeUnknown` opt-in allows upgrades where WinGet cannot determine the installed version.
- `AuditOnly` lists WinGet candidates, records the native exit code and writes a report without installing updates or changing pins. The listing can include a broader set of packages than the configured update scope.

Run `Test-AppUpdateMaintenance.ps1` after the service and maintenance scripts have been installed. Check `Logs\AppUpdateMaintenance` for the timestamped log and JSON report. A nonzero exit code signals a failed audit, failed package, or skipped unsafe bulk update. Pins belong to the maintenance account and are preserved on uninstall. [WinGet pin behavior](https://learn.microsoft.com/en-us/windows/package-manager/winget/pinning)
