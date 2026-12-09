<#
.SYNOPSIS
    Installs Desktop Policy Guard as a Windows service using WinSW.

.DESCRIPTION
    Validates elevation and package files, stages the service engine and
    configuration under ProgramData, downloads or accepts a pinned WinSW x64
    wrapper, installs the service as LocalSystem with delayed automatic start,
    starts it, and validates the service heartbeat.

    The installer does not commit or bundle WinSW in the repository. It downloads
    the pinned release at installation time unless -WinSWSourcePath is supplied.

.PARAMETER InstallDirectory
    Service installation directory. Defaults to C:\ProgramData\DesktopPolicy-Guard.

.PARAMETER ServiceId
    Internal Windows service ID. Defaults to DesktopPolicyGuard.

.PARAMETER ServiceName
    Windows service display name. Defaults to Desktop Policy Guard.

.PARAMETER WinSWSourcePath
    Optional path to an existing WinSW-x64.exe for environments without GitHub
    download access.

.EXAMPLE
    .\Install-DesktopPolicyGuardService.ps1

.EXAMPLE
    .\Install-DesktopPolicyGuardService.ps1 -WinSWSourcePath C:\Tools\WinSW-x64.exe

.EXAMPLE
    .\Install-DesktopPolicyGuardService.ps1 -InstallDirectory C:\ProgramData\IT-Automation\DesktopPolicyGuard -ServiceId ITDesktopPolicyGuard -ServiceName 'IT Desktop Policy Guard'

.EXAMPLE
    .\Install-DesktopPolicyGuardService.ps1 -WhatIf

.NOTES
    File Name  : Install-DesktopPolicyGuardService.ps1
    Author     : Joel Cottrell
    Version    : 1.3.0
    Updated    : 2026-12-09
    Requires   : Windows PowerShell 5.1 or later; local administrator

    Repository : https://github.com/joelcottrell/powershell-toolkit

    ==========================================================================
    REMOTE EXECUTION FROM GITHUB
    ==========================================================================

    Option 1 - Run directly without downloading:

        $u = "https://raw.githubusercontent.com/joelcottrell/powershell-toolkit/main/Windows/Client/DesktopPolicy-Guard/Install-DesktopPolicyGuardService.ps1"
        Invoke-Expression (Invoke-WebRequest -Uri $u -UseBasicParsing).Content

    Option 2 - Download and run (recommended, allows review before execution):

        $u = "https://raw.githubusercontent.com/joelcottrell/powershell-toolkit/main/Windows/Client/DesktopPolicy-Guard/Install-DesktopPolicyGuardService.ps1"
        $p = "C:\Scripts\Install-DesktopPolicyGuardService.ps1"
        New-Item -Path (Split-Path $p) -ItemType Directory -Force | Out-Null
        Invoke-WebRequest -Uri $u -OutFile $p -UseBasicParsing
        & $p

    SECURITY: Direct remote execution does not allow code review first. Download,
    review, and pin production use to a release tag instead of main.
    ==========================================================================

#>


[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$InstallDirectory = 'C:\ProgramData\DesktopPolicy-Guard',
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$ServiceId = 'DesktopPolicyGuard',
    [ValidateNotNullOrEmpty()]
    [string]$ServiceName = 'Desktop Policy Guard',
    [string]$WinSWSourcePath,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')]
    [string]$WinSWSha256,
    [ValidateSet('PhysicalWorkstation', 'CloudPC')]
    [string]$Profile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GuardConfiguration.ps1')

$InstallDirectory = [IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\')
if ((Split-Path -Parent $InstallDirectory) -ine $env:ProgramData.TrimEnd('\')) {
    throw 'Use a dedicated installation directory directly under ProgramData.'
}
$wrapper = Join-Path $InstallDirectory "$ServiceId.exe"
$configPath = Join-Path $InstallDirectory 'config.json'
$statusFile = Join-Path $InstallDirectory 'Status\status.json'
if (-not $PSCmdlet.ShouldProcess($InstallDirectory, "Install or refresh Windows service $ServiceId")) {
    return
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole('Administrator')) {
    throw 'Run from an elevated PowerShell session.'
}
$existing = Get-CimInstance Win32_Service -Filter "Name='$ServiceId'"
if ($null -ne $existing -and $existing.PathName.Trim('"') -ine $wrapper) {
    throw "Service '$ServiceId' already points to another executable."
}

$admins = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
$system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
$trusted = @($admins.Value, $system.Value, $identity.User.Value)
if (Test-Path -LiteralPath $InstallDirectory) {
    $directory = Get-Item -LiteralPath $InstallDirectory -Force
    if (-not $directory.PSIsContainer -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'The installation path must be a regular directory.'
    }
    foreach ($item in (@($directory) + @(Get-ChildItem -LiteralPath $InstallDirectory -Force -Recurse))) {
        $acl = Get-Acl -LiteralPath $item.FullName
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) {
            throw "Untrusted owner or reparse point at $($item.FullName)."
        }
        $writeRights = [Security.AccessControl.FileSystemRights]'Write,ChangePermissions,TakeOwnership,Delete,DeleteSubdirectoriesAndFiles'
        foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted -and
                -not ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
                ($rule.FileSystemRights -band $writeRights)) {
                throw "Untrusted write permissions at $($item.FullName)."
            }
        }
    }
}
else {
    New-Item -Path $InstallDirectory -ItemType Directory | Out-Null
}
$secureAcl = [Security.AccessControl.DirectorySecurity]::new()
$secureAcl.SetAccessRuleProtection($true, $false)
$secureAcl.SetOwner($admins)
foreach ($principal in @($admins, $system)) {
    $secureAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $principal, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
}
Set-Acl -LiteralPath $InstallDirectory -AclObject $secureAcl

$configSource = if ([IO.File]::Exists($configPath)) { $configPath } else { Join-Path $PSScriptRoot 'Config\config.example.json' }
$config = ConvertTo-GuardConfiguration (Get-Content -LiteralPath $configSource -Raw | ConvertFrom-Json)
if ($PSBoundParameters.ContainsKey('Profile')) { $config.Profile = $Profile }
$stage = Join-Path $InstallDirectory ('.stage-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $stage -ItemType Directory | Out-Null
$wasRunning = $null -ne $existing -and $existing.State -eq 'Running'
$installAttempted = $false
$changes = [Collections.Generic.List[object]]::new()
try {
    $scripts = @('Start-DesktopPolicyGuard.ps1', 'GuardConfiguration.ps1', 'GuardDiagnostics.ps1')
    foreach ($name in $scripts) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $stage
    }
    $stagedWrapper = Join-Path $stage "$ServiceId.exe"
    if ($WinSWSourcePath) {
        if (-not $WinSWSha256) { throw 'Provide the independently verified SHA-256 for the supplied WinSW binary.' }
        Copy-Item -LiteralPath $WinSWSourcePath -Destination $stagedWrapper
    }
    else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri 'https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe' -OutFile $stagedWrapper -UseBasicParsing
    }
    if ((Get-Item -LiteralPath $stagedWrapper).Length -ne 18243033 -or
        ($WinSWSha256 -and (Get-FileHash -LiteralPath $stagedWrapper -Algorithm SHA256).Hash -ne $WinSWSha256)) {
        throw 'WinSW 2.12.0 x64 validation failed.'
    }
    $displayName = [Security.SecurityElement]::Escape($ServiceName)
    @"
<service>
  <id>$ServiceId</id>
  <name>$displayName</name>
  <description>Checks Windows desktop policy and records configuration drift.</description>
  <executable>%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe</executable>
  <arguments>-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%BASE%\Start-DesktopPolicyGuard.ps1"</arguments>
  <workingdirectory>%BASE%</workingdirectory>
  <startmode>Automatic</startmode>
  <delayedAutoStart>true</delayedAutoStart>
  <onfailure action="restart" delay="10 sec"/>
  <resetfailure>1 hour</resetfailure>
  <log mode="roll"/>
</service>
"@ | Set-Content -LiteralPath (Join-Path $stage "$ServiceId.xml") -Encoding UTF8
    Write-GuardJson -Path (Join-Path $stage 'config.json') -Value $config
    if (-not [Diagnostics.EventLog]::SourceExists('DesktopPolicyGuard')) {
        [Diagnostics.EventLog]::CreateEventSource('DesktopPolicyGuard', 'Application')
    }
    if ($null -ne $existing -and $existing.State -ne 'Stopped') {
        Stop-Service -Name $ServiceId
        (Get-Service -Name $ServiceId).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    foreach ($name in ($scripts + @("$ServiceId.exe", "$ServiceId.xml", 'config.json'))) {
        $target = Join-Path $InstallDirectory $name
        $backup = Join-Path $stage "$name.bak"
        $source = Join-Path $stage $name
        Unblock-File -LiteralPath $source
        if ([IO.File]::Exists($target)) { [IO.File]::Replace($source, $target, $backup) }
        else { [IO.File]::Move($source, $target) }
        $changes.Add([pscustomobject]@{ Target = $target; Backup = $backup })
    }
    if ($null -eq $existing) {
        $installAttempted = $true
        & $wrapper install
        if ($LASTEXITCODE -ne 0) { throw "WinSW install failed with exit code $LASTEXITCODE." }
    }
    else {
        Set-Service -Name $ServiceId -DisplayName $ServiceName
    }
    $started = [datetime]::UtcNow
    Start-Service -Name $ServiceId
    (Get-Service -Name $ServiceId).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    $heartbeat = $null
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        if ([IO.File]::Exists($statusFile)) {
            $candidate = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
            if (([datetime]$candidate.PassStarted).ToUniversalTime() -ge $started) {
                $heartbeat = $candidate
                break
            }
        }
        Start-Sleep -Seconds 1
    }
    if ($null -eq $heartbeat -or $heartbeat.Errors -ne 0 -or (Get-Service -Name $ServiceId).Status -ne 'Running') {
        throw 'The service did not produce a fresh, error-free heartbeat.'
    }
    Write-Host "Service $ServiceId is running with profile $($config.Profile)."
}
catch {
    $failure = $_
    try {
        if ($changes.Count -gt 0 -or $installAttempted) {
            $current = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
            if ($null -ne $current) {
                Stop-Service -Name $ServiceId
                $current.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
                if ($installAttempted) {
                    & $wrapper uninstall
                    if ($LASTEXITCODE -ne 0) { throw 'WinSW rollback uninstall failed.' }
                }
            }
            foreach ($change in $changes) {
                if ([IO.File]::Exists($change.Backup)) { [IO.File]::Replace($change.Backup, $change.Target, [NullString]::Value) }
                else { [IO.File]::Delete($change.Target) }
            }
            if ($null -ne $existing) { Set-Service -Name $ServiceId -DisplayName $existing.DisplayName }
        }
        if ($wasRunning) { Start-Service -Name $ServiceId }
    }
    catch {
        throw "Installation failed: $($failure.Exception.Message) Rollback failed: $($_.Exception.Message) Backups: $stage"
    }
    Get-ChildItem -LiteralPath $stage -File -Force | Remove-Item -Force
    Remove-Item -LiteralPath $stage
    throw $failure
}
Get-ChildItem -LiteralPath $stage -File -Force | Remove-Item -Force
Remove-Item -LiteralPath $stage
