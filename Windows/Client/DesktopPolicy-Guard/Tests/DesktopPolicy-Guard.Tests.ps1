<#
.NOTES
    Author     : Joel Cottrell
    Version    : 1.3.0
    Updated    : 2026-12-09
    Repository : https://github.com/joelcottrell/powershell-toolkit
#>

Describe 'DesktopPolicy-Guard' {
    BeforeAll {
        $script:ProjectRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $script:ProjectRoot 'GuardConfiguration.ps1')
        . (Join-Path $script:ProjectRoot 'GuardDiagnostics.ps1')

        $winget = [Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $script:ProjectRoot 'Start-AppUpdateMaintenance.ps1'), [ref]$null, [ref]$null)
        $functions = $winget.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -in 'Test-WinGetPackageRow', 'Ensure-ExcludedPackagePin', 'Invoke-WinGet'
        }, $false)
        foreach ($definition in $functions) {
            . ([scriptblock]::Create($definition.Extent.Text))
        }
        function Get-RegistryValueState {
            param($Path, $Name)
            throw 'Tests must supply a registry fixture.'
        }
    }

    It 'parses every PowerShell file and preserves ASCII author conventions' {
        $files = @(Get-ChildItem -LiteralPath $script:ProjectRoot -Filter '*.ps1' -File -Recurse)
        ($files.Count -ge 12) | Should Be $true
        foreach ($file in $files) {
            $errors = $null
            [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors)
            (@($errors | ForEach-Object { "$($file.Name):$($_.Extent.StartLineNumber) $($_.Message)" }) -join [Environment]::NewLine) | Should Be ''
            ([IO.File]::ReadAllText($file.FullName) -match '[^\x00-\x7F]') | Should Be $false
        }
    }

    It 'ships with maintenance and restoration disabled' {
        $config = Get-Content -LiteralPath (Join-Path $script:ProjectRoot 'Config\config.example.json') -Raw | ConvertFrom-Json
        $config.SchemaVersion | Should Be 2
        $config.RemoveShortcuts | Should Be $false
        $config.RestoreLocalClipboardHistory | Should Be $false
        $config.AppUpdates.Enabled | Should Be $false
        (@($config.AppUpdates.ExcludedPackages) -contains 'Microsoft.PowerShell') | Should Be $true
    }

    It 'migrates config without discarding custom properties or WinGet choices' {
        $old = '{"CheckIntervalSeconds":10,"Extra":"present","AppUpdates":{"Mode":"All","Enabled":true}}' | ConvertFrom-Json
        $new = ConvertTo-GuardConfiguration $old
        $new.SchemaVersion | Should Be 2
        $new.CheckIntervalSeconds | Should Be 10
        $new.Profile | Should Be 'PhysicalWorkstation'
        $new.Extra | Should Be 'present'
        $new.AppUpdates.Mode | Should Be 'All'
        $new.AppUpdates.Enabled | Should Be $true
    }

    It 'rejects an unsupported schema and string repair authorization' {
        foreach ($json in @('{"SchemaVersion":99}', '{"RestoreLocalClipboardHistory":"true"}')) {
            $rejected = $false
            try { ConvertTo-GuardConfiguration ($json | ConvertFrom-Json) | Out-Null }
            catch { $rejected = $true }
            $rejected | Should Be $true
        }
    }

    It 'writes initial and replacement JSON' {
        $file = Join-Path $TestDrive 'status.json'
        Write-GuardJson -Path $file -Value @{ Pass = 1 }
        Write-GuardJson -Path $file -Value @{ Pass = 2 }
        (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).Pass | Should Be 2
    }

    It 'selects profile-specific RDP settings and isolates Edge checks' {
        $physical = ConvertTo-GuardConfiguration ([pscustomobject]@{})
        $cloud = ConvertTo-GuardConfiguration ([pscustomobject]@{ Profile = 'CloudPC'; CSClipLevel = 1 })
        $physicalNames = @(Get-GuardSettings $physical @() | ForEach-Object { $_.Name })
        ($physicalNames -contains 'DisableClipboardRedirection') | Should Be $true
        ($physicalNames -contains 'CSClipLevel') | Should Be $false
        $cloudSettings = @(Get-GuardSettings $cloud @())
        ($cloudSettings | Where-Object Name -eq CSClipLevel).Desired | Should Be 1
        ($cloudSettings.Name -contains 'DisableClipboardRedirection') | Should Be $false
        $edgeSettings = @(Get-GuardSettings $cloud @([pscustomobject]@{ SID = 'S-1-5-21-1' }) -Edge)
        $edgeSettings.Count | Should Be 2
        @($edgeSettings | Where-Object Name -ne SyncDisabled).Count | Should Be 0
    }

    It 'reports Edge policy drift even when repair is requested' {
        Mock Get-RegistryValueState { [pscustomobject]@{ PathExists = $true; ValueExists = $true; ValueKind = 'DWord'; Value = 1 } }
        Mock New-ItemProperty { throw 'Policy writes are prohibited.' }
        $config = ConvertTo-GuardConfiguration ([pscustomobject]@{})
        $setting = Get-GuardSettings $config @() -Edge
        (Get-GuardSettingResult $setting -Repair).Status | Should Be 'PolicyConflict'
        Assert-MockCalled New-ItemProperty -Times 0 -Exactly -Scope It
    }

    It 'blocks preference restoration when MDM denies clipboard history' {
        Mock Get-RegistryValueState { [pscustomobject]@{ PathExists = $true; ValueExists = $true; ValueKind = 'DWord'; Value = 0 } }
        Mock New-ItemProperty { throw 'Policy-restricted writes are prohibited.' }
        $config = ConvertTo-GuardConfiguration ([pscustomobject]@{})
        $setting = Get-GuardSettings $config @([pscustomobject]@{ SID = 'S-1-5-21-1' }) | Where-Object LocalPreference
        (Get-GuardSettingResult $setting -Repair).Status | Should Be 'PolicyRestricted'
        Assert-MockCalled New-ItemProperty -Times 0 -Exactly -Scope It
    }

    It 'restores and verifies the authorized local clipboard history preference' {
        Mock Get-RegistryValueState {
            [pscustomobject]@{ PathExists = $true; ValueExists = $true; ValueKind = 'DWord'; Value = 1 }
        }
        Mock Get-RegistryValueState {
            [pscustomobject]@{ PathExists = $true; ValueExists = $true; ValueKind = 'DWord'; Value = [int]$script:PreferenceWritten }
        } -ParameterFilter { $Path -like 'Registry::*' }
        $script:PreferenceWritten = $false
        Mock New-ItemProperty { $script:PreferenceWritten = $true }
        $config = ConvertTo-GuardConfiguration ([pscustomobject]@{})
        $setting = Get-GuardSettings $config @([pscustomobject]@{ SID = 'S-1-5-21-1' }) | Where-Object LocalPreference
        (Get-GuardSettingResult $setting).Status | Should Be 'Drift'
        (Get-GuardSettingResult $setting -Repair).Status | Should Be 'Remediated'
        Assert-MockCalled New-ItemProperty -Times 1 -Exactly -Scope It -ParameterFilter { $Name -eq 'EnableClipboardHistory' }
    }

    It 'accepts blocking and ordinary pins while rejecting gating and partial IDs' {
        (Test-WinGetPackageRow @('Microsoft.PowerShell winget Blocking') 'Microsoft.PowerShell' -Pin) | Should Be $true
        (Test-WinGetPackageRow @('PowerShell Microsoft.PowerShell winget Pinning') 'Microsoft.PowerShell' -Pin) | Should Be $true
        (Test-WinGetPackageRow @('Microsoft.PowerShell winget Gating') 'Microsoft.PowerShell' -Pin) | Should Be $false
        (Test-WinGetPackageRow @('Microsoft.PowerShell.Preview winget Blocking') 'Microsoft.PowerShell' -Pin) | Should Be $false
    }

    It 'fails verification on a WinGet list error before trying to add pins' {
        Mock Invoke-WinGet { [pscustomobject]@{ ExitCode = 1; Output = @('Source unavailable') } }
        $rejected = $false
        try { Ensure-ExcludedPackagePin 'Microsoft.PowerShell' }
        catch { $rejected = $_.Exception.Message -like 'Unable to verify installation state*' }
        $rejected | Should Be $true
        Assert-MockCalled Invoke-WinGet -Times 1 -Exactly -Scope It
    }

    It 'requires a verified exclusion after WinGet adds the pin' {
        Mock Invoke-WinGet { [pscustomobject]@{ ExitCode = 0; Output = @() } }
        Mock Invoke-WinGet {
            [pscustomobject]@{ ExitCode = 0; Output = @('PowerShell Microsoft.PowerShell 7.5.0 winget') }
        } -ParameterFilter { $Arguments[0] -eq 'list' }
        $rejected = $false
        try { Ensure-ExcludedPackagePin 'Microsoft.PowerShell' }
        catch { $rejected = $_.Exception.Message -like 'Could not verify the WinGet exclusion pin*' }
        $rejected | Should Be $true
        Assert-MockCalled Invoke-WinGet -Times 1 -Exactly -Scope It -ParameterFilter {
            $Arguments[0] -eq 'pin' -and $Arguments[1] -eq 'add' -and $Arguments -contains '--blocking'
        }
    }
}
