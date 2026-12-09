# Changelog

## [1.3.0] - 2026-12-09

- Added workstation and Cloud PC profiles, five-minute Edge policy checks, per-setting status and clipboard diagnostics.
- Added drift history, Group Policy and MDM event metadata, and Windows Application events.
- Made policy settings report-only and added opt-in restoration of the local Clipboard History preference.
- Added schema migration, staged service refresh and rollback, custom service removal and fail-closed WinGet exclusion checks.
- Repaired invalid duplicated source in the service installer and maintenance runner.

All notable changes to this project are documented here.

The format is based on Keep a Changelog and this project follows Semantic Versioning.

---

## [1.2.0] - 2026-11-06

### Added

- Complete Install-DesktopPolicyGuard.ps1 entry point for deploying both the Windows service and WinGet maintenance.
- Configurable service ID and service display name for existing or customized deployments.
- Console summary for WinGet audit runs, including version, mode, update count, exclusions, log path, and report path.

### Changed

- Service installer now supports preserving an existing custom service identity.
- Pester coverage includes the complete installer.

---
## [1.1.0] - 2026-11-05

### Added

- Separate WinGet App Update Maintenance workload.
- Daily hidden scheduled-task installer for PowerShell 7.
- Upgrade-all and allow-list update modes.
- WinGet exclusion handling through package pins.
- Audit-only app update testing.
- Per-run text logging and JSON maintenance reports.
- App Update Maintenance operational documentation.

### Changed

- Extended config.example.json with an AppUpdates section.
- Microsoft.PowerShell is excluded from automated upgrades by default.
- Project documentation and Pester coverage now include application maintenance.

### Design

- Kept WinGet maintenance separate from the LocalSystem policy service because winget.exe is not supported in LocalSystem context.
- App maintenance runs as a short-lived task and exits after each maintenance pass.

---
## [1.0.0] - 2026-11-05

### Added

- Initial public release of DesktopPolicy-Guard.
- Windows service architecture using a pinned WinSW wrapper.
- Continuous machine-level registry enforcement.
- Loaded-user registry enforcement through HKEY_USERS.
- Optional Public Desktop and user Desktop shortcut cleanup.
- JSON-driven configuration with a safe tracked example.
- Audit-only and run-once validation modes.
- Rotating logs and a JSON status heartbeat.
- Installer, service engine, uninstaller, audit helper, documentation, and Pester tests.

### Security

- No organization-specific identifiers or credentials are stored in the project.
- No executable binaries are committed to the repository.
- Shortcut deletion is disabled in the tracked example configuration.
