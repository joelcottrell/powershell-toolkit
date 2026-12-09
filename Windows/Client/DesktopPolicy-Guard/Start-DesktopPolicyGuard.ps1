<#
.SYNOPSIS
    Continuously checks configured Windows registry values and handles desktop
    shortcut cleanup as a background service workload.

.DESCRIPTION
    Runs behind a Windows service wrapper under LocalSystem. Each pass validates
    configured machine registry values, enumerates loaded user hives under
    HKEY_USERS, checks configured user registry values, removes configured
    shortcuts, writes rotating logs, and updates a JSON status heartbeat.

    -RunOnce performs a single pass and exits.
    -AuditOnly reports drift without making changes.

    This script does not install the service wrapper. Use
    Install-DesktopPolicyGuardService.ps1 for installation.

.PARAMETER ConfigPath
    Path to the JSON configuration file. Defaults to config.json beside the
    installed script.

.PARAMETER RunOnce
    Performs one enforcement pass and exits.

.PARAMETER AuditOnly
    Reports findings without modifying registry values or removing shortcuts.

.EXAMPLE
    .\Start-DesktopPolicyGuard.ps1 -RunOnce -AuditOnly

.EXAMPLE
    .\Start-DesktopPolicyGuard.ps1 -ConfigPath .\Config\config.example.json

.NOTES
    File Name  : Start-DesktopPolicyGuard.ps1
    Author     : Joel Cottrell
    Version    : 1.3.0
    Updated    : 2026-12-09
    Requires   : Windows PowerShell 5.1 or later

    Repository : https://github.com/joelcottrell/powershell-toolkit

    ==========================================================================
    REMOTE EXECUTION FROM GITHUB
    ==========================================================================

    Option 1 - Run directly without downloading:

        $u = "https://raw.githubusercontent.com/joelcottrell/powershell-toolkit/main/Windows/Client/DesktopPolicy-Guard/Start-DesktopPolicyGuard.ps1"
        Invoke-Expression (Invoke-WebRequest -Uri $u -UseBasicParsing).Content

    Option 2 - Download and run (recommended, allows review before execution):

        $u = "https://raw.githubusercontent.com/joelcottrell/powershell-toolkit/main/Windows/Client/DesktopPolicy-Guard/Start-DesktopPolicyGuard.ps1"
        $p = "C:\Scripts\Start-DesktopPolicyGuard.ps1"
        New-Item -Path (Split-Path $p) -ItemType Directory -Force | Out-Null
        Invoke-WebRequest -Uri $u -OutFile $p -UseBasicParsing
        & $p

    SECURITY: Direct remote execution does not allow code review first. Download,
    review, and pin production use to a release tag instead of main.
    ==========================================================================

#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'config.json'),

    [Parameter()]
    [switch]$RunOnce,

    [Parameter()]
    [switch]$AuditOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Script:PassCorrections = 0
$Script:PassFindings = 0
$Script:PassErrors = 0
$Script:LastSuccessfulPass = $null
$Script:Settings = @()

$InstallRoot = $PSScriptRoot
$LogDirectory = Join-Path -Path $InstallRoot -ChildPath 'Logs'
$StatusFile = Join-Path -Path $InstallRoot -ChildPath $(if ($AuditOnly) { 'Status\audit-status.json' } else { 'Status\status.json' })
$LogFile = Join-Path -Path $LogDirectory -ChildPath 'DesktopPolicyGuard.log'

. (Join-Path $PSScriptRoot 'GuardConfiguration.ps1')
. (Join-Path $PSScriptRoot 'GuardDiagnostics.ps1')
$Config = ConvertTo-GuardConfiguration (Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json)
$EdgeClock = [Diagnostics.Stopwatch]::StartNew()
$Script:EdgeResults = $null
$Script:PreviousSettings = @{}
$Script:PolicyEvents = @()
$EventSource = 'DesktopPolicyGuard'
$DriftFile = Join-Path $LogDirectory $(if ($AuditOnly) { 'AuditDrift.jsonl' } else { 'PolicyDrift.jsonl' })

function Initialize-GuardDirectories {
    foreach ($path in @(
        $LogDirectory,
        (Split-Path -Path $StatusFile -Parent)
    )) {
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -Path $path -ItemType Directory -Force | Out-Null
        }
    }
}

function Invoke-LogRotation {
    if (-not (Test-Path -LiteralPath $LogFile)) {
        return
    }

    $maximumBytes = [int]$Config.LogMaxSizeMB * 1MB
    if ($maximumBytes -le 0) {
        $maximumBytes = 5MB
    }

    $currentSize = (Get-Item -LiteralPath $LogFile).Length
    if ($currentSize -lt $maximumBytes) {
        return
    }

    $archiveDirectory = Join-Path -Path $LogDirectory -ChildPath 'Archive'
    if (-not (Test-Path -LiteralPath $archiveDirectory)) {
        New-Item -Path $archiveDirectory -ItemType Directory -Force | Out-Null
    }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $archiveFile = Join-Path -Path $archiveDirectory -ChildPath "DesktopPolicyGuard-$timestamp.log"
    Move-Item -LiteralPath $LogFile -Destination $archiveFile -Force

    $retention = [int]$Config.LogRetentionCount
    if ($retention -lt 1) {
        $retention = 10
    }

    Get-ChildItem -LiteralPath $archiveDirectory -Filter 'DesktopPolicyGuard-*.log' -File |
        Sort-Object -Property LastWriteTime -Descending |
        Select-Object -Skip $retention |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Write-GuardLog {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('INFO', 'SUCCESS', 'WARNING', 'ERROR', 'AUDIT')]
        [string]$Level,

        [Parameter(Mandatory)]
        [string]$Message
    )

    Initialize-GuardDirectories
    Invoke-LogRotation

    $entry = '{0} [{1}] [{2}] {3}' -f (
        Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    ), $env:COMPUTERNAME, $Level, $Message

    Add-Content -LiteralPath $LogFile -Value $entry -Encoding UTF8
}

function Get-RegistryValueState {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    if ($Path -match '^(?:HKLM:|Registry::HKEY_LOCAL_MACHINE)\\(.+)$') {
        $root = [Microsoft.Win32.Registry]::LocalMachine
    }
    elseif ($Path -match '^Registry::HKEY_USERS\\(.+)$') {
        $root = [Microsoft.Win32.Registry]::Users
    }
    else {
        throw "Unsupported registry path: $Path"
    }
    $key = $root.OpenSubKey($Matches[1], $false)
    $state = [ordered]@{ PathExists = $null -ne $key; ValueExists = $false; Value = $null; ValueKind = $null }
    if ($null -ne $key) {
        try {
            $state.ValueExists = $key.GetValueNames() -contains $Name
            if ($state.ValueExists) {
                $state.Value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $state.ValueKind = $key.GetValueKind($Name)
            }
        }
        finally { $key.Dispose() }
    }
    [pscustomobject]$state
}

function Get-LoadedUserProfiles {
    $profileListPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
    $results = @()

    foreach ($profileKey in Get-ChildItem -LiteralPath $profileListPath -ErrorAction SilentlyContinue) {
        $sid = $profileKey.PSChildName

        if ($sid -notmatch '^S-1-(5-21|12-1)-') {
            continue
        }

        $userHive = "Registry::HKEY_USERS\$sid"

        if (-not (Test-Path -LiteralPath $userHive)) {
            continue
        }

        $profilePath = $profileKey.GetValue('ProfileImagePath', $null)

        if ([string]::IsNullOrWhiteSpace($profilePath)) {
            continue
        }

        $profilePath = [Environment]::ExpandEnvironmentVariables($profilePath)

        $results += [pscustomobject]@{
            SID         = $sid
            ProfilePath = $profilePath
        }
    }

    return $results
}

function Get-UserEnvironmentMap {
    param(
        [Parameter(Mandatory)]
        [string]$SID,

        [Parameter(Mandatory)]
        [string]$ProfilePath
    )

    $map = @{}

    foreach ($entry in [Environment]::GetEnvironmentVariables('Machine').GetEnumerator()) {
        $map[[string]$entry.Key] = [string]$entry.Value
    }

    $map['USERPROFILE'] = $ProfilePath

    try {
        $profileRoot = [System.IO.Path]::GetPathRoot($ProfilePath)

        if (-not [string]::IsNullOrWhiteSpace($profileRoot)) {
            $map['HOMEDRIVE'] = $profileRoot.TrimEnd('\')
            $map['HOMEPATH'] = $ProfilePath.Substring($profileRoot.Length - 1)
        }
    }
    catch {
    }

    $userEnvironmentPath = "Registry::HKEY_USERS\$SID\Environment"

    if (Test-Path -LiteralPath $userEnvironmentPath) {
        $environmentKey = Get-Item -LiteralPath $userEnvironmentPath -ErrorAction SilentlyContinue

        if ($null -ne $environmentKey) {
            foreach ($name in $environmentKey.GetValueNames()) {
                $value = $environmentKey.GetValue(
                    $name,
                    $null,
                    [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
                )

                if ($null -ne $value) {
                    $map[$name] = [string]$value
                }
            }
        }
    }

    return $map
}

function Expand-UserPath {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [hashtable]$EnvironmentMap
    )

    $resolved = $Path

    for ($iteration = 0; $iteration -lt 3; $iteration++) {
        $before = $resolved

        $resolved = [regex]::Replace(
            $resolved,
            '%([^%]+)%',
            {
                param($match)

                $name = $match.Groups[1].Value

                foreach ($key in $EnvironmentMap.Keys) {
                    if ($key -ieq $name) {
                        return [string]$EnvironmentMap[$key]
                    }
                }

                return $match.Value
            }
        )

        if ($resolved -eq $before) {
            break
        }
    }

    return $resolved
}

function Get-UserDesktopPath {
    param(
        [Parameter(Mandatory)]
        [string]$SID,

        [Parameter(Mandatory)]
        [string]$ProfilePath
    )

    $fallback = Join-Path -Path $ProfilePath -ChildPath 'Desktop'
    $shellFolderPath = "Registry::HKEY_USERS\$SID\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"

    if (-not (Test-Path -LiteralPath $shellFolderPath)) {
        return $fallback
    }

    try {
        $shellFolderKey = Get-Item -LiteralPath $shellFolderPath -ErrorAction Stop

        $rawDesktop = $shellFolderKey.GetValue(
            'Desktop',
            $null,
            [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
        )

        if ([string]::IsNullOrWhiteSpace([string]$rawDesktop)) {
            return $fallback
        }

        $environmentMap = Get-UserEnvironmentMap -SID $SID -ProfilePath $ProfilePath
        $resolved = Expand-UserPath -Path ([string]$rawDesktop) -EnvironmentMap $environmentMap

        if ($resolved -match '%[^%]+%') {
            Write-GuardLog -Level 'WARNING' -Message "[$SID] Desktop path contains unresolved environment variables: $resolved. Falling back to $fallback."
            return $fallback
        }

        return $resolved
    }
    catch {
        Write-GuardLog -Level 'WARNING' -Message "[$SID] Unable to resolve Desktop path. Using $fallback. $($_.Exception.Message)"
        return $fallback
    }
}

function Remove-ConfiguredShortcut {
    param(
        [Parameter(Mandatory)]
        [string]$ShortcutPath,

        [Parameter(Mandatory)]
        [string]$Context
    )

    if (-not (Test-Path -LiteralPath $ShortcutPath -PathType Leaf)) {
        return
    }

    $Script:PassFindings++

    if ($AuditOnly) {
        Write-GuardLog -Level 'AUDIT' -Message "[$Context] Shortcut exists and would be removed: $ShortcutPath"
        return
    }

    try {
        Remove-Item -LiteralPath $ShortcutPath -Force -ErrorAction Stop
        $Script:PassCorrections++
        Write-GuardLog -Level 'SUCCESS' -Message "[$Context] Removed shortcut: $ShortcutPath"
    }
    catch {
        $Script:PassErrors++
        Write-GuardLog -Level 'ERROR' -Message "[$Context] Failed to remove shortcut '$ShortcutPath'. $($_.Exception.Message)"
    }
}

function Invoke-ShortcutCleanup {
    param([AllowEmptyCollection()][object[]]$LoadedProfiles)

    if (-not $Config.RemoveShortcuts) { return }
    $publicDesktop = Join-Path $env:PUBLIC 'Desktop'
    $names = @($Config.ShortcutNames | Where-Object { $_ -match '^[^\\/:*?"<>|]+\.lnk$' })
    $public = Get-Item -LiteralPath $publicDesktop -Force -ErrorAction SilentlyContinue
    if ($null -ne $public -and -not ($public.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        foreach ($name in $names) {
            Remove-ConfiguredShortcut -ShortcutPath (Join-Path $publicDesktop $name) -Context 'Public Desktop'
        }
    }
    if (-not $AuditOnly) { return }
    foreach ($profile in $LoadedProfiles) {
        $desktopPath = Get-UserDesktopPath -SID $profile.SID -ProfilePath $profile.ProfilePath
        foreach ($name in $names) {
            Remove-ConfiguredShortcut -ShortcutPath (Join-Path $desktopPath $name) -Context "User $($profile.SID)"
        }
    }
}

function Invoke-RegistryEnforcement {
    param([AllowEmptyCollection()][object[]]$LoadedProfiles)

    $edgeDue = $null -eq $Script:EdgeResults -or $EdgeClock.Elapsed.TotalSeconds -ge 300
    if ($edgeDue) {
        $EdgeClock.Restart()
        $Script:EdgeResults = @(Get-GuardSettings $Config $LoadedProfiles -Edge |
            ForEach-Object { Get-GuardSettingResult $_ })
    }
    $localResults = @(Get-GuardSettings $Config $LoadedProfiles |
        ForEach-Object {
            Get-GuardSettingResult $_ -Repair:($Config.RestoreLocalClipboardHistory -and -not $AuditOnly)
        })
    $Script:Settings = @($Script:EdgeResults) + @($localResults)
    $evaluated = $localResults
    if ($edgeDue) {
        $evaluated += $Script:EdgeResults
    }
    $changed = [Collections.Generic.List[object]]::new()
    foreach ($result in $evaluated) {
        switch ($result.Status) {
            'Error' { $Script:PassErrors++ }
            'Remediated' { $Script:PassCorrections++; $Script:PassFindings++ }
            { $_ -in 'Drift', 'PolicyConflict', 'PolicyRestricted' } { $Script:PassFindings++ }
        }

        $key = "$($result.Path)|$($result.Name)"
        $previous = $Script:PreviousSettings[$key]
        $signature = ConvertTo-Json -InputObject @($result.Status, $result.Type, $result.Observed, $result.Desired) -Compress
        if ($result.Status -eq 'Remediated' -or ($previous -ne $signature -and
            ($null -ne $previous -or $result.Status -in 'Drift', 'PolicyConflict', 'PolicyRestricted', 'Error'))) {
            $changed.Add($result)
        }
        $Script:PreviousSettings[$key] = $signature
    }
    if ($changed.Count -eq 0) {
        return
    }

    $Script:PolicyEvents = @(Get-GuardPolicyEvents)
    if ((Test-Path -LiteralPath $DriftFile) -and (Get-Item -LiteralPath $DriftFile).Length -ge 5MB) {
        Move-Item -LiteralPath $DriftFile -Destination "$DriftFile.previous" -Force
    }
    foreach ($result in $changed) {
        $result | ConvertTo-Json -Depth 6 -Compress | Add-Content -LiteralPath $DriftFile -Encoding UTF8
    }
    $message = ($changed | ForEach-Object { "$($_.Scope) $($_.Name) $($_.Status)" }) -join [Environment]::NewLine
    if ($AuditOnly) { return }
    try {
        Write-EventLog -LogName Application -Source $EventSource -EventId 1100 -EntryType Information -Message $message.Substring(0, [Math]::Min($message.Length, 16000))
    }
    catch {
        Write-GuardLog -Level 'WARNING' -Message "Application event could not be written: $($_.Exception.Message)"
    }
}

function Write-StatusFile {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()][object[]]$LoadedProfiles,

        [Parameter(Mandatory)]
        [datetime]$PassStarted,

        [Parameter(Mandatory)]
        [datetime]$PassCompleted
    )

    if ($Script:PassErrors -eq 0) {
        $Script:LastSuccessfulPass = $PassCompleted
    }

    $status = [ordered]@{
        ComputerName       = $env:COMPUTERNAME
        ProcessId          = $PID
        AuditOnly          = [bool]$AuditOnly
        PassStarted        = $PassStarted.ToString('o')
        PassCompleted      = $PassCompleted.ToString('o')
        LastSuccessfulPass = if ($null -ne $Script:LastSuccessfulPass) { $Script:LastSuccessfulPass.ToString('o') } else { $null }
        LoadedUserCount    = @($LoadedProfiles).Count
        LoadedUsers        = @($LoadedProfiles | ForEach-Object {
            [ordered]@{
                SID         = $_.SID
                ProfilePath = $_.ProfilePath
            }
        })
        Findings           = $Script:PassFindings
        Corrections        = $Script:PassCorrections
        Errors             = $Script:PassErrors
        CheckInterval      = [int]$Config.CheckIntervalSeconds
        Version            = '1.3.0'
        Profile            = $Config.Profile
        EdgeIntervalSeconds = 300
        Settings           = $Script:Settings
        PolicyEvents       = $Script:PolicyEvents
    }

    $statusDirectory = Split-Path -Path $StatusFile -Parent

    if (-not (Test-Path -LiteralPath $statusDirectory)) {
        New-Item -Path $statusDirectory -ItemType Directory -Force | Out-Null
    }

    Write-GuardJson -Path $StatusFile -Value $status
}

function Invoke-EnforcementPass {
    $Script:PassCorrections = 0
    $Script:PassFindings = 0
    $Script:PassErrors = 0

    $passStarted = Get-Date
    $loadedProfiles = @()

    try {
        $loadedProfiles = @(Get-LoadedUserProfiles)
        Invoke-RegistryEnforcement -LoadedProfiles $loadedProfiles
        Invoke-ShortcutCleanup -LoadedProfiles $loadedProfiles
    }
    catch {
        $Script:PassErrors++
        Write-GuardLog -Level 'ERROR' -Message "Unhandled enforcement-pass error: $($_.Exception.Message)"
    }

    $passCompleted = Get-Date

    try {
        Write-StatusFile `
            -LoadedProfiles $loadedProfiles `
            -PassStarted $passStarted `
            -PassCompleted $passCompleted
    }
    catch {
        $Script:PassErrors++
        Write-GuardLog -Level 'ERROR' -Message "Failed to update status file. $($_.Exception.Message)"
    }

    if ($Script:PassErrors -eq 0) {
        Write-GuardLog -Level 'INFO' -Message "Pass completed. LoadedUsers=$(@($loadedProfiles).Count); Findings=$Script:PassFindings; Corrections=$Script:PassCorrections; Errors=0."
    }
    else {
        Write-GuardLog -Level 'WARNING' -Message "Pass completed with errors. LoadedUsers=$(@($loadedProfiles).Count); Findings=$Script:PassFindings; Corrections=$Script:PassCorrections; Errors=$Script:PassErrors."
    }
}

Initialize-GuardDirectories

Write-GuardLog `
    -Level 'INFO' `
    -Message "Desktop Policy Guard started. Version=1.3.0; AuditOnly=$([bool]$AuditOnly); RunOnce=$([bool]$RunOnce); Interval=$($Config.CheckIntervalSeconds)s."

do {
    $passClock = [Diagnostics.Stopwatch]::StartNew()
    Invoke-EnforcementPass

    if (-not $RunOnce) {
        $remaining = [Math]::Min($Config.CheckIntervalSeconds - $passClock.Elapsed.TotalSeconds, 300 - $EdgeClock.Elapsed.TotalSeconds)
        if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($remaining * 1000)) }
    }
}
while (-not $RunOnce)

Write-GuardLog -Level 'INFO' -Message 'Desktop Policy Guard completed.'

if ($RunOnce -and $Script:PassErrors -gt 0) { exit 2 }
