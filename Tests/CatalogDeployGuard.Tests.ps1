#Requires -Modules Pester
# The checks before a catalog deploy (Q-274, CCM-3 and CCM-4): the member count of the target collection, the detect mode as
# the default, a second confirm for All Systems and for a large collection, and a stop when the items already exist.
# ConfigMgr cmdlets are stubs and mocks. The shell functions are cut out of start-ccm.ps1 and run with plain objects.

BeforeAll {
    . "$PSScriptRoot\TestHelpers.ps1"
    Import-AppModule
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Stubs = New-CmStub -Name Invoke-CMWmiQuery, Get-CMConfigurationItem, Get-CMBaseline
    Mock Write-Log {} -ModuleName CCMCommon

    function script:Get-ShellFunction {
        param([string]$Name)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Repo 'start-ccm.ps1'), [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
        if (-not $fn) { throw "Function $Name was not found in start-ccm.ps1." }
        $fn.Extent.Text
    }

    function script:New-Target {
        param([string]$Name = 'Pilot', [string]$Id = 'MCM00010', [int]$Count = 10, [bool]$Found = $true, [bool]$Ambiguous = $false)
        [pscustomobject]@{ Name = $Name; Found = $Found; Ambiguous = $Ambiguous; CollectionID = $Id; MemberCount = $Count; IsBuiltIn = ($Id -like 'SMS*'); IsAllSystems = ($Id -eq 'SMS00001') }
    }
}

AfterAll {
    Remove-CmStub -Name $script:Stubs
    Remove-Variable -Name Fx -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Get-CatalogDeployTargetName' {
    It 'takes the values of the parameters that name a collection' {
        $n = Get-CatalogDeployTargetName -Values @{ SiteCode = 'MCM'; CollectionName = ' Pilot '; ServerCollectionName = 'Servers'; DetectOnly = $true }
        @($n).Count | Should -Be 2
        $n | Should -Contain 'Pilot'
        $n | Should -Contain 'Servers'
    }

    It 'leaves out an empty value and a switch' {
        @(Get-CatalogDeployTargetName -Values @{ CollectionName = ''; ClientCollectionName = '  '; DetectOnly = $true; SiteCode = 'MCM' }).Count | Should -Be 0
    }

    It 'names no collection when the run skips the deploy: <Skip>' -ForEach @(@{ Skip = $true }, @{ Skip = 'True' }, @{ Skip = '1' }) {
        @(Get-CatalogDeployTargetName -Values @{ HtEnabledCollectionName = 'A'; HtDisabledCollectionName = 'B'; SkipDeploy = $Skip }).Count | Should -Be 0
    }

    It 'names the collections when the run does not skip the deploy' {
        @(Get-CatalogDeployTargetName -Values @{ HtEnabledCollectionName = 'A'; HtDisabledCollectionName = 'B'; SkipDeploy = $false }).Count | Should -Be 2
    }

    It 'lists one name once' {
        @(Get-CatalogDeployTargetName -Values @{ CollectionName = 'A'; ServerCollectionName = 'A' }).Count | Should -Be 1
    }
}

Describe 'Get-DeployCollectionInfo' {
    It 'returns the id and the member count of one collection' {
        Mock Invoke-CMWmiQuery { [pscustomobject]@{ CollectionID = 'MCM00010'; Name = 'Pilot'; MemberCount = 42 } } -ModuleName CCMCommon
        $r = Get-DeployCollectionInfo -Name 'Pilot'
        $r.Found | Should -BeTrue
        $r.CollectionID | Should -Be 'MCM00010'
        $r.MemberCount | Should -Be 42
        $r.IsBuiltIn | Should -BeFalse
        $r.IsAllSystems | Should -BeFalse
        $r.Ambiguous | Should -BeFalse
    }

    It 'recognizes All Systems and a built-in collection' -ForEach @(
        @{ Id = 'SMS00001'; All = $true; Built = $true }
        @{ Id = 'SMS00004'; All = $false; Built = $true }
    ) {
        $global:Fx = $Id
        Mock Invoke-CMWmiQuery { [pscustomobject]@{ CollectionID = $global:Fx; Name = 'X'; MemberCount = 5 } } -ModuleName CCMCommon
        $r = Get-DeployCollectionInfo -Name 'X'
        $r.IsAllSystems | Should -Be $All
        $r.IsBuiltIn | Should -Be $Built
    }

    It 'reports a missing collection' {
        Mock Invoke-CMWmiQuery { } -ModuleName CCMCommon
        $r = Get-DeployCollectionInfo -Name 'Nope'
        $r.Found | Should -BeFalse
        $r.MemberCount | Should -Be 0
    }

    It 'reports a name that two collections share' {
        Mock Invoke-CMWmiQuery { @([pscustomobject]@{ CollectionID = 'MCM00010'; MemberCount = 1 }, [pscustomobject]@{ CollectionID = 'MCM00011'; MemberCount = 2 }) } -ModuleName CCMCommon
        (Get-DeployCollectionInfo -Name 'Dup').Ambiguous | Should -BeTrue
    }

    It 'escapes a quote and a backslash in the name' {
        Mock Invoke-CMWmiQuery { } -ModuleName CCMCommon
        [void](Get-DeployCollectionInfo -Name "O'Brien\x")
        Should -Invoke Invoke-CMWmiQuery -ModuleName CCMCommon -Times 1 -Exactly -ParameterFilter { $Query -like "*Name = 'O''Brien\\x'" }
    }

    It 'throws when the query fails' {
        Mock Invoke-CMWmiQuery { throw 'provider down' } -ModuleName CCMCommon
        { Get-DeployCollectionInfo -Name 'Pilot' } | Should -Throw '*provider down*'
    }
}

Describe 'Get-CatalogDeployGuard' {
    It 'asks for no second confirm for a small collection' {
        $g = Get-CatalogDeployGuard -Target (New-Target -Count 10) -Remediate $true -LargeMemberCount 500
        $g.Refusal | Should -BeNullOrEmpty
        $g.ExtraConfirm | Should -BeFalse
    }

    It 'asks for a second confirm for All Systems when it remediates' {
        $g = Get-CatalogDeployGuard -Target (New-Target -Name 'All Systems' -Id 'SMS00001' -Count 9) -Remediate $true -LargeMemberCount 500
        $g.ExtraConfirm | Should -BeTrue
        $g.Warnings[0] | Should -BeLike "*All Systems*SMS00001*"
    }

    It 'asks for a second confirm for another built-in collection when it remediates' {
        (Get-CatalogDeployGuard -Target (New-Target -Name 'All Servers' -Id 'SMS00005' -Count 3) -Remediate $true).ExtraConfirm | Should -BeTrue
    }

    It 'asks for a second confirm above the limit and not at the limit' -ForEach @(
        @{ Count = 501; Extra = $true }, @{ Count = 500; Extra = $false }, @{ Count = 499; Extra = $false }
    ) {
        (Get-CatalogDeployGuard -Target (New-Target -Count $Count) -Remediate $true -LargeMemberCount 500).ExtraConfirm | Should -Be $Extra
    }

    It 'asks for a second confirm when the member count is not known' {
        $g = Get-CatalogDeployGuard -Target (New-Target -Name 'Mystery' -Id '?' -Count -1) -Remediate $true
        $g.ExtraConfirm | Should -BeTrue
        $g.Warnings[0] | Should -BeLike "*'Mystery'*not known*"
    }

    It 'uses the limit that it is given' {
        (Get-CatalogDeployGuard -Target (New-Target -Count 60) -Remediate $true -LargeMemberCount 50).ExtraConfirm | Should -BeTrue
    }

    It 'asks for no second confirm when the deploy only detects' {
        $g = Get-CatalogDeployGuard -Target (New-Target -Name 'All Systems' -Id 'SMS00001' -Count 99999) -Remediate $false
        $g.ExtraConfirm | Should -BeFalse
        $g.Refusal | Should -BeNullOrEmpty
    }

    It 'refuses a collection that was not found' {
        $g = Get-CatalogDeployGuard -Target (New-Target -Name 'Nope' -Found $false) -Remediate $false
        $g.Refusal | Should -BeLike "*'Nope' was not found*"
    }

    It 'refuses a name that two collections share' {
        (Get-CatalogDeployGuard -Target (New-Target -Name 'Dup' -Ambiguous $true) -Remediate $true).Refusal | Should -BeLike "*'Dup' matches more than one*"
    }

    It 'has nothing to check without a target' {
        $g = Get-CatalogDeployGuard -Remediate $true
        $g.Refusal | Should -BeNullOrEmpty
        $g.ExtraConfirm | Should -BeFalse
    }

    It 'collects one warning for each reason' {
        $g = Get-CatalogDeployGuard -Target @((New-Target -Name 'All Systems' -Id 'SMS00001' -Count 10), (New-Target -Name 'Big' -Count 900)) -Remediate $true -LargeMemberCount 500
        @($g.Warnings).Count | Should -Be 2
    }
}

Describe 'Test-CatalogProduceConflict' {
    BeforeAll { $script:Entry = [pscustomobject]@{ Produces = @{ ConfigurationItems = @('CI One', 'CI Two'); ConfigurationBaselines = @('CB One') } } }

    It 'returns nothing when no item exists' {
        Mock Get-CMConfigurationItem { } -ModuleName CCMCommon
        Mock Get-CMBaseline { } -ModuleName CCMCommon
        @(Test-CatalogProduceConflict -Entry $script:Entry).Count | Should -Be 0
    }

    It 'names each item that exists' {
        Mock Get-CMConfigurationItem { if ($Name -eq 'CI Two') { [pscustomobject]@{ LocalizedDisplayName = $Name } } } -ModuleName CCMCommon
        Mock Get-CMBaseline { [pscustomobject]@{ LocalizedDisplayName = $Name } } -ModuleName CCMCommon
        $r = @(Test-CatalogProduceConflict -Entry $script:Entry)
        $r.Count | Should -Be 2
        $r | Should -Contain "Configuration Item 'CI Two'"
        $r | Should -Contain "Configuration Baseline 'CB One'"
    }

    It 'throws when the site cannot be read, so that the deploy stops' {
        Mock Get-CMConfigurationItem { throw 'not connected' } -ModuleName CCMCommon
        { Test-CatalogProduceConflict -Entry $script:Entry } | Should -Throw '*not connected*'
    }

    It 'returns nothing for an entry with no produced items' {
        @(Test-CatalogProduceConflict -Entry ([pscustomobject]@{ Produces = $null })).Count | Should -Be 0
    }
}

Describe 'The question before a deploy' {
    BeforeAll {
        . ([scriptblock]::Create((Get-ShellFunction -Name 'Get-CatalogDeployMessage')))
        . ([scriptblock]::Create((Get-ShellFunction -Name 'Get-CreateDependencyMessage')))
        $script:Entry = [pscustomobject]@{ DisplayName = 'Sample'; Produces = @{ ConfigurationItems = @('Item'); ConfigurationBaselines = @('Baseline') } }
    }

    It 'shows the id and the member count of the target' {
        $m = Get-CatalogDeployMessage -Entry $script:Entry -Values @{ SiteCode = 'ZZQ'; SiteServer = 'cm'; CollectionName = 'Pilot'; DetectOnly = $true } -Target @(New-Target -Name 'Pilot' -Id 'MCM00010' -Count 1234)
        $m | Should -BeLike '*Target collection(s): Pilot (MCM00010, 1234 members)*'
    }

    It 'names the mode: <Name>' -ForEach @(
        @{ Name = 'detect'; Detect = $true; Text = 'Mode: Detect only (no remediation)*' }
        @{ Name = 'remediate'; Detect = $false; Text = 'Mode: Detect + Remediate (changes the settings on every member)*' }
    ) {
        (Get-CatalogDeployMessage -Entry $script:Entry -Values @{ SiteCode = 'ZZQ'; SiteServer = 'cm'; DetectOnly = $Detect }) | Should -BeLike "*$Text"
    }

    It 'names the builder script and what vouches for it' {
        $check = [pscustomobject]@{ Method = 'Pinned hash'; Detail = 'ABCDEF0123456789ABCDEF'; Path = 'C:\Tool\Catalog\x\New-X.ps1' }
        $m = Get-CatalogDeployMessage -Entry $script:Entry -Values @{ SiteCode = 'ZZQ'; SiteServer = 'cm' } -Check $check
        $m | Should -BeLike '*Builder script: C:\Tool\Catalog\x\New-X.ps1*Checked: Pinned hash ABCDEF0123456789*'
        $signed = [pscustomobject]@{ Method = 'Signature'; Detail = 'CN=Test'; Path = 'C:\x.ps1' }
        (Get-CatalogDeployMessage -Entry $script:Entry -Values @{ SiteCode = 'ZZQ'; SiteServer = 'cm' } -Check $signed) | Should -BeLike '*Checked: Signed by CN=Test'
    }

    It 'names the creator script, the check and the site' {
        $check = [pscustomobject]@{ Method = 'Pinned hash'; Detail = 'ABCDEF0123456789ABCDEF'; Path = 'C:\Tool\Collections\New-C.ps1' }
        $m = Get-CreateDependencyMessage -Dependency ([pscustomobject]@{ Name = 'Devices: HT' }) -Check $check -SiteCode 'MCM' -SMSProvider 'cm01'
        $m | Should -BeLike "Run the creator script for the dependency 'Devices: HT'?*Script: C:\Tool\Collections\New-C.ps1*Checked: Pinned hash*Site: MCM on cm01*"
    }
}

Describe 'The shell checks before a deploy' {
    BeforeAll {
        $script:Shell = Get-Content -LiteralPath (Join-Path $script:Repo 'start-ccm.ps1') -Raw
        $script:Click = $script:Shell.Substring($script:Shell.IndexOf('$btnCatDeploy.Add_Click({'))
        $script:Click = $script:Click.Substring(0, $script:Click.IndexOf("`n})"))
    }

    It 'starts the dialog with Detect checked, whatever the catalog says' {
        $script:Shell | Should -Match "(?s)CheckBox.{0,200}IsChecked = if \(\`$pname -eq 'DetectOnly'\) \{ \`$true \}"
    }

    It 'checks the builder before the dialog, the target before the question, and the question before the deploy' {
        $c = $script:Click
        $c.IndexOf('Test-CatalogScriptAllowed') | Should -BeGreaterThan 0
        $c.IndexOf('Test-CatalogScriptAllowed') | Should -BeLessThan $c.IndexOf('Show-CatalogDeployDialog')
        $c.IndexOf('Show-CatalogDeployDialog') | Should -BeLessThan $c.IndexOf('Get-CatalogDeployTarget ')
        $c.IndexOf('Get-CatalogDeployGuard') | Should -BeLessThan $c.IndexOf("'Confirm Deploy'")
        $c.IndexOf("'Confirm Deploy'") | Should -BeLessThan $c.IndexOf("'Confirm Remediation'")
        $c.IndexOf("'Confirm Remediation'") | Should -BeLessThan $c.IndexOf('Invoke-CatalogDeploy ')
    }

    It 'returns before the deploy when a check refuses' {
        $script:Click | Should -Match '(?s)if \(-not \$builderCheck\.Allowed\) \{.{0,300}?return'
        $script:Click | Should -Match '(?s)if \(\$guard\.Refusal\) \{.{0,300}?return'
    }

    It 'asks again before the creator script runs' {
        $fn = Get-ShellFunction -Name 'Invoke-CreateDependency'
        $fn.IndexOf('Get-CatalogCreatorCheck') | Should -BeLessThan $fn.IndexOf("'Confirm Create'")
        $fn.IndexOf("'Confirm Create'") | Should -BeLessThan $fn.IndexOf('Invoke-CatalogCreator')
        $fn | Should -Not -Match 'ExecutionPolicy'
    }

    It 'stops a deploy when an item of the entry already exists, before the builder runs' {
        $fn = Get-ShellFunction -Name 'Invoke-CatalogDeploy'
        $fn.IndexOf('Test-CatalogProduceConflict') | Should -BeGreaterThan 0
        $fn.IndexOf('Test-CatalogProduceConflict') | Should -BeLessThan $fn.IndexOf('Invoke-CatalogBuilder')
    }

    It 'uses the limit of the preference and falls back to 500' -ForEach @(
        @{ Pref = 250; Expected = 250 }, @{ Pref = 0; Expected = 500 }, @{ Pref = 'x'; Expected = 500 }, @{ Pref = $null; Expected = 500 }
    ) {
        . ([scriptblock]::Create((Get-ShellFunction -Name 'Get-CatalogDeployLimit')))
        $global:Prefs = @{ LargeCollectionMembers = $Pref }
        try { Get-CatalogDeployLimit | Should -Be $Expected } finally { Remove-Variable -Name Prefs -Scope Global -ErrorAction SilentlyContinue }
    }

    It 'defines the limit as a preference' {
        $script:Shell | Should -Match 'LargeCollectionMembers = 500'
    }

    It 'asks for the second confirm before remediation is enabled on live deployments' {
        $fn = Get-ShellFunction -Name 'Invoke-LiveDeploymentBulk'
        $fn | Should -Match "(?s)'EnableRemediation'.*Get-CatalogDeployGuard.*Confirm Remediation.*Invoke-LiveDeploymentAction"
        $fn | Should -BeLike '*members)*'
        $fn | Should -BeLike '*member count not known*'
    }
}
