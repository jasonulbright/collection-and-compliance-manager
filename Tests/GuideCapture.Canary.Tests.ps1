#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# D-72: the capture keeps the names of the protected lab objects (CMCO-CANARY*) out of saved images. Nothing here reads a site.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Dir = Join-Path $script:Root 'tools\guide-capture'
}

Describe 'The canary filter of the lab copy' {
    BeforeAll {
        $app = Join-Path $TestDrive 'app'
        New-Item -ItemType Directory (Join-Path $app 'Module'), (Join-Path $TestDrive 'ConfigurationManager') -Force | Out-Null
        # A stand-in for the console module: each cmdlet returns one protected object and two others.
        $names = 'Get-CMDevice', 'Get-CMDeviceCollection', 'Get-CMCollection', 'Get-CMCollectionMember', 'Get-CMApplication', 'Get-CMConfigurationItem', 'Get-CMBaseline', 'Get-CMBaselineDeployment', 'Invoke-CMWmiQuery'
        $script:Names = $names
        $fake = $names | ForEach-Object { "function $_ { param(`$Name) [pscustomobject]@{ Name = 'CMCO-CANARY-A' }; [pscustomobject]@{ Name = 'All Servers' }; [pscustomobject]@{ LocalizedDisplayName = 'Uses CMCO-CANARY' } }" }
        Set-Content -LiteralPath (Join-Path $TestDrive 'ConfigurationManager\ConfigurationManager.psm1') -Value $fake
        Import-Module (Join-Path $TestDrive 'ConfigurationManager\ConfigurationManager.psm1') -Force
        $calls = $names | ForEach-Object { "function Read-$($_ -replace '-') { $_ -Name 'x' }" }
        Set-Content -LiteralPath (Join-Path $app 'Module\CCMCommon.psm1') -Value $calls
        & (Join-Path $script:Dir 'Add-CanaryFilter.ps1') -AppRoot $app
        Import-Module (Join-Path $app 'Module\CCMCommon.psm1') -Force
    }
    AfterAll { Remove-Module CCMCommon, ConfigurationManager -Force -ErrorAction SilentlyContinue }

    It 'drops the objects whose name starts with CMCO-CANARY from every read, and keeps the others' {
        foreach ($name in $script:Names) {
            $rows = @(& ('Read-' + ($name -replace '-')))
            $rows.Count | Should -Be 2 -Because $name
            @($rows | Where-Object { $_.Name -like 'CMCO-CANARY*' }).Count | Should -Be 0 -Because $name
        }
    }

    It 'stops when the copy of the app has no module' {
        { & (Join-Path $script:Dir 'Add-CanaryFilter.ps1') -AppRoot (Join-Path $TestDrive 'none') } | Should -Throw '*canary filter*'
    }
}

Describe 'No saved image shows a CMCO-CANARY name (D-72)' {
    It 'checks the window text before every screenshot function copies the screen' {
        $lib = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Dir 'guilib.ps1'), [ref]$null, [ref]$null)
        $shots = @($lib.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Body.Extent.Text -match 'CopyFromScreen\(' -and $n.Name -like 'Shot*' }, $true))
        $shots.Count | Should -BeGreaterThan 0
        foreach ($f in $shots) {
            $body = $f.Body.Extent.Text
            $check = $body.IndexOf('if (Test-CanaryShot ')
            $check | Should -BeGreaterThan -1 -Because $f.Name
            $check | Should -BeLessThan $body.IndexOf('CopyFromScreen(') -Because $f.Name
        }
    }

    It 'writes an ERROR line that fails the run, also when the window cannot be read' {
        $lib = Get-Content -LiteralPath (Join-Path $script:Dir 'guilib.ps1') -Raw
        $lib | Should -Match 'Log \(''ERROR: '' \+ \$Name \+ '' shows a CMCO-CANARY name'
        $lib | Should -Match 'Log \(''ERROR: '' \+ \$Name \+ '' could not be checked'
    }

    It 'filters the copy on the lab computer after the app is copied, in every run' {
        $invoke = Get-Content -LiteralPath (Join-Path $script:Dir 'Invoke-GuideCapture.ps1') -Raw
        $filter = $invoke.IndexOf("-FilePath (Join-Path `$here 'Add-CanaryFilter.ps1')")
        $filter | Should -BeGreaterThan $invoke.IndexOf('Copy-Item -LiteralPath $item.FullName')
        $filter | Should -BeLessThan $invoke.IndexOf('Register-ScheduledTask')
    }
}
