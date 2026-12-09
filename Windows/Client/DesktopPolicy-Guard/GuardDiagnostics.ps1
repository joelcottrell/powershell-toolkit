<#
.NOTES
    Author     : Joel Cottrell
    Version    : 1.3.0
    Updated    : 2026-12-09
    Repository : https://github.com/joelcottrell/powershell-toolkit
#>

function Get-GuardSettings {
    param($Configuration, [AllowEmptyCollection()][object[]]$Profiles, [switch]$Edge)

    $windowsPolicy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows'
    $mdm = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device'
    $edgePolicy = 'Software\Policies\Microsoft\Edge'
    $settings = [ordered]@{}

    function Add-Setting($path, $name, $desired, $scope = 'Machine', $local = $false) {
        $settings["$path|$name"] = [pscustomobject]@{
            Path = $path; Name = $name; Desired = $desired; Scope = $scope; LocalPreference = $local
        }
    }

    if ($Edge) {
        Add-Setting "HKLM:\$edgePolicy" SyncDisabled 0
        foreach ($profile in $Profiles) {
            Add-Setting "Registry::HKEY_USERS\$($profile.SID)\$edgePolicy" SyncDisabled 0 $profile.SID
        }
        return $settings.Values
    }

    foreach ($entry in $Configuration.MachineRegistry) {
        if ($entry.Name -ine 'SyncDisabled') {
            Add-Setting $entry.Path $entry.Name $entry.Value
        }
    }
    Add-Setting "$windowsPolicy\System" AllowClipboardHistory 1
    Add-Setting "$windowsPolicy\System" AllowCrossDeviceClipboard 1
    Add-Setting "$mdm\Experience" AllowClipboardHistory 1
    Add-Setting "$mdm\Privacy" AllowCrossDeviceClipboard 1

    $rdpHostPolicy = "$windowsPolicy NT\Terminal Services"
    if ($Configuration.Profile -eq 'CloudPC') {
        Add-Setting $rdpHostPolicy fDisableClip 0
        Add-Setting $rdpHostPolicy CSClipLevel $Configuration.CSClipLevel
        Add-Setting $rdpHostPolicy SCClipLevel $null
        Add-Setting 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' fDisableClip 0
    }
    else {
        Add-Setting 'HKLM:\SOFTWARE\Microsoft\Terminal Server Client' DisableClipboardRedirection 0
        Add-Setting $rdpHostPolicy DisableClipboardRedirection 0
    }

    foreach ($profile in $Profiles) {
        $hive = "Registry::HKEY_USERS\$($profile.SID)"
        foreach ($entry in $Configuration.UserRegistry) {
            if ($entry.Name -ine 'SyncDisabled') {
                Add-Setting "$hive\$($entry.RelativePath)" $entry.Name $entry.Value $profile.SID
            }
        }
        Add-Setting "$hive\Software\Microsoft\Clipboard" EnableClipboardHistory 1 $profile.SID $true
        Add-Setting "$hive\Software\Microsoft\Clipboard" EnableCloudClipboard 1 $profile.SID
        Add-Setting "$hive\Software\Microsoft\Clipboard" CloudClipboardAutomaticUpload $null $profile.SID
        if ($Configuration.Profile -eq 'CloudPC') {
            Add-Setting "$hive\Software\Policies\Microsoft\Windows NT\Terminal Services" CSClipLevel $Configuration.CSClipLevel $profile.SID
            Add-Setting "$hive\Software\Policies\Microsoft\Windows NT\Terminal Services" SCClipLevel $null $profile.SID
        }
        else {
            Add-Setting "$hive\Software\Microsoft\Terminal Server Client" DisableClipboardRedirection 0 $profile.SID
        }
    }
    return $settings.Values
}

function Test-ClipboardHistoryPolicyAllowsChange {
    foreach ($path in @(
        'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System',
        'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Experience'
    )) {
        $policy = Get-RegistryValueState -Path $path -Name AllowClipboardHistory
        if ($policy.ValueExists -and ($policy.ValueKind -ne 'DWord' -or $policy.Value -ne 1)) {
            return $false
        }
    }
    return $true
}

function Get-GuardSettingResult {
    param($Setting, [switch]$Repair)

    $result = [ordered]@{
        Path = $Setting.Path; Name = $Setting.Name; Scope = $Setting.Scope
        Desired = $Setting.Desired; Observed = $null; Type = $null
        Status = 'Unknown'; Detail = $null; CheckedAt = [datetime]::UtcNow.ToString('o')
    }
    try {
        $state = Get-RegistryValueState -Path $Setting.Path -Name $Setting.Name
        $result.Observed = $state.Value
        $result.Type = if ($state.ValueExists) { [string]$state.ValueKind }
        if ($Setting.LocalPreference -and -not (Test-ClipboardHistoryPolicyAllowsChange)) {
            $result.Status = 'PolicyRestricted'
        }
        elseif ($null -eq $Setting.Desired) {
            $result.Status = 'Observed'
        }
        elseif (-not $state.ValueExists -and $Setting.Path -match '\\Policies\\|\\PolicyManager\\|\\Terminal Server Client$|\\RDP-Tcp$') {
            $result.Status = 'NotConfigured'
        }
        elseif ($state.ValueKind -eq 'DWord' -and $state.Value -eq $Setting.Desired) {
            $result.Status = 'Compliant'
        }
        elseif ($Setting.LocalPreference -and $Repair -and (Test-ClipboardHistoryPolicyAllowsChange)) {
            if (-not $state.PathExists) {
                New-Item -Path $Setting.Path -Force | Out-Null
            }
            New-ItemProperty -LiteralPath $Setting.Path -Name $Setting.Name -Value $Setting.Desired -PropertyType DWord -Force | Out-Null
            $verified = Get-RegistryValueState -Path $Setting.Path -Name $Setting.Name
            if ($verified.ValueKind -ne 'DWord' -or $verified.Value -ne $Setting.Desired) {
                throw 'Post-write verification failed.'
            }
            $result.Status = 'Remediated'
            $result.Detail = "Verified DWORD $($verified.Value)"
        }
        elseif ($Setting.Path -match '\\Policies\\|\\PolicyManager\\|\\Terminal Server Client$|\\RDP-Tcp$') {
            $result.Status = 'PolicyConflict'
            $result.Detail = 'Confirm ownership and effective policy in the management console.'
        }
        else {
            $result.Status = 'Drift'
        }
    }
    catch {
        $result.Status = 'Error'
        $result.Detail = $_.Exception.Message
    }
    [pscustomobject]$result
}

function Get-GuardPolicyEvents {
    foreach ($channel in @(
        'Microsoft-Windows-GroupPolicy/Operational',
        'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'
    )) {
        try {
            $events = @(Get-WinEvent -FilterHashtable @{
                LogName = $channel
                StartTime = (Get-Date).AddMinutes(-30)
            } -MaxEvents 20 -ErrorAction Stop)
            [pscustomobject]@{
                Channel = $channel; State = 'Available'
                Events = @($events | Select-Object Id, RecordId, TimeCreated, LevelDisplayName)
            }
        }
        catch {
            $state = if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { 'NoRecentEvents' } else { 'Unavailable' }
            [pscustomobject]@{ Channel = $channel; State = $state; Events = @() }
        }
    }
}
