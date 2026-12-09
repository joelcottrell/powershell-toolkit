<#
.NOTES
    Author     : Joel Cottrell
    Version    : 1.3.0
    Updated    : 2026-12-09
    Repository : https://github.com/joelcottrell/powershell-toolkit
#>

function ConvertTo-GuardConfiguration {
    param([Parameter(Mandatory)]$Configuration)

    $version = $Configuration.PSObject.Properties['SchemaVersion']
    if ($null -ne $version -and $version.Value -notin 1, 2) {
        throw 'Unsupported DesktopPolicy-Guard configuration schema.'
    }
    $defaults = @{
        SchemaVersion = 2
        Profile = 'PhysicalWorkstation'
        CheckIntervalSeconds = 15
        LogMaxSizeMB = 5
        LogRetentionCount = 10
        RemoveShortcuts = $false
        ShortcutNames = @()
        MachineRegistry = @()
        UserRegistry = @()
        RestoreLocalClipboardHistory = $false
        CSClipLevel = $null
        AppUpdates = [pscustomobject]@{
            Enabled = $false
            Mode = 'AllowList'
            IncludeUnknown = $false
            ExcludedPackages = @('Microsoft.PowerShell')
            Packages = @()
        }
    }
    foreach ($name in $defaults.Keys) {
        if ($null -eq $Configuration.PSObject.Properties[$name]) {
            $Configuration | Add-Member -NotePropertyName $name -NotePropertyValue $defaults[$name]
        }
    }
    if ($null -eq $Configuration.AppUpdates -or $Configuration.AppUpdates -isnot [pscustomobject]) {
        throw 'AppUpdates must be a JSON object.'
    }
    foreach ($member in $defaults.AppUpdates.PSObject.Properties) {
        if ($null -eq $Configuration.AppUpdates.PSObject.Properties[$member.Name]) {
            $Configuration.AppUpdates | Add-Member -NotePropertyName $member.Name -NotePropertyValue $member.Value
        }
    }
    if ($Configuration.Profile -notin 'PhysicalWorkstation', 'CloudPC') {
        throw 'Profile must be PhysicalWorkstation or CloudPC.'
    }
    if ($Configuration.RestoreLocalClipboardHistory -isnot [bool]) {
        throw 'RestoreLocalClipboardHistory must be a JSON boolean.'
    }
    if (($Configuration.CheckIntervalSeconds -isnot [int] -and $Configuration.CheckIntervalSeconds -isnot [long]) -or
        $Configuration.CheckIntervalSeconds -notin (5..300)) {
        throw 'CheckIntervalSeconds must be between 5 and 300.'
    }
    if ($null -ne $Configuration.CSClipLevel -and
        ($Configuration.CSClipLevel -isnot [ValueType] -or
         $Configuration.CSClipLevel -is [bool] -or $Configuration.CSClipLevel -notin (0..4))) {
        throw 'CSClipLevel must be null or an integer from 0 to 4.'
    }
    $Configuration.SchemaVersion = 2
    return $Configuration
}

function Write-GuardJson {
    param([string]$Path, $Value)

    $temporaryPath = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $Value | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $temporaryPath -Encoding UTF8
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($temporaryPath, $Path, [NullString]::Value)
        }
        else {
            [IO.File]::Move($temporaryPath, $Path)
        }
    }
    finally {
        if ([IO.File]::Exists($temporaryPath)) {
            [IO.File]::Delete($temporaryPath)
        }
    }
}
