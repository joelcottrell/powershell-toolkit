<#
.SYNOPSIS
    Removes the Desktop Policy Guard Windows service.

.DESCRIPTION
    Stops and uninstalls the Desktop Policy Guard service. Optionally removes the
    installed configuration, logs, status data, service wrapper, and scripts.

.PARAMETER InstallDirectory
    Installed service directory.

.PARAMETER RemoveInstalledFiles
    Also removes the installation directory after uninstalling the service.

.EXAMPLE
    .\Remove-DesktopPolicyGuardService.ps1

.EXAMPLE
    .\Remove-DesktopPolicyGuardService.ps1 -RemoveInstalledFiles

.NOTES
    File Name  : Remove-DesktopPolicyGuardService.ps1
    Author     : Joel Cottrell
    Version    : 1.0.0
    Updated    : 2026-11-05
    Requires   : Windows PowerShell 5.1 or later; local administrator

    Repository : https://github.com/joelcottrell/powershell-toolkit
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter()]
    [string]$InstallDirectory = 'C:\ProgramData\DesktopPolicy-Guard',

    [Parameter()]
    [switch]$RemoveInstalledFiles,

    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$ServiceId = 'DesktopPolicyGuard'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$InstallDirectory = [IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\')
if ((Split-Path -Parent $InstallDirectory) -ine $env:ProgramData.TrimEnd('\')) {
    throw 'Use the dedicated installation directory directly under ProgramData.'
}
$directory = Get-Item -LiteralPath $InstallDirectory -Force -ErrorAction SilentlyContinue
if ($null -ne $directory -and ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'The installation directory is a reparse point.'
}
$WrapperPath = Join-Path -Path $InstallDirectory -ChildPath "$ServiceId.exe"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)

if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this uninstaller from an elevated Windows PowerShell session.'
}

$service = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
if ($null -ne $service) {
    $registered = Get-CimInstance Win32_Service -Filter "Name='$ServiceId'"
    if ($registered.PathName.Trim('"') -ine $WrapperPath) {
        throw 'The service points to a different installation directory.'
    }
    if (-not $PSCmdlet.ShouldProcess($ServiceId, 'Stop and uninstall Windows service')) { return }
    if ($service.Status -ne 'Stopped') {
        Stop-Service -Name $ServiceId -ErrorAction Stop
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    $service.Dispose()
    & "$env:SystemRoot\System32\sc.exe" delete $ServiceId | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Service deletion failed for $ServiceId." }
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        $remaining = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
        if ($null -eq $remaining) { break }
        $remaining.Dispose()
        Start-Sleep -Seconds 1
    }
    if ($null -ne $remaining) {
        throw 'The service is pending deletion. Close any open service consoles and retry.'
    }
    Write-Host "Uninstalled service: $ServiceId" -ForegroundColor Green
}

if ($RemoveInstalledFiles -and (Test-Path -LiteralPath $InstallDirectory)) {
    if ($PSCmdlet.ShouldProcess($InstallDirectory, 'Remove installed service binaries and scripts')) {
        foreach ($name in @("$ServiceId.exe", "$ServiceId.xml", 'Start-DesktopPolicyGuard.ps1', 'GuardConfiguration.ps1', 'GuardDiagnostics.ps1')) {
            $file = Join-Path $InstallDirectory $name
            if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file -Force }
        }
    }
}
