#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Guard (Q-143): after Cancel, only the real result says what changed. The test runs the helper and the button handlers
# of the start script with stand-ins. It opens no window and needs no site.

BeforeAll {
    $script:SoRoot = Split-Path -Parent $PSScriptRoot
    $script:SoShell = (Get-ChildItem -LiteralPath $script:SoRoot -Filter 'start-*.ps1' | Select-Object -First 1).FullName
    $script:SoAst = [System.Management.Automation.Language.Parser]::ParseFile($script:SoShell, [ref]$null, [ref]$null)

    function Get-ShellFunction {
        param([string]$Name)
        $fn = $script:SoAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
        if (-not $fn) { throw "Function $Name not found" }
        return $fn
    }
    function Get-ClickHandler {
        param($Within, [string]$Button)
        $found = @($Within.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                    $n.Member.Extent.Text -eq 'Add_Click' -and $n.Expression.Extent.Text -eq ('$' + $Button) }, $true))
        if ($found.Count -ne 1) { throw "Expected one click handler of $Button, found $($found.Count)" }
        $body = $found[0].Arguments[0].ScriptBlock.Extent.Text
        return [scriptblock]::Create($body.Substring(1, $body.Length - 2))
    }
    function Add-LogLine { param($Message) $script:SoLog.Add([string]$Message) }
    Set-Item -Path 'function:Write-Log' -Value { param($Message, $Level, [switch]$Quiet) $null = $Message, $Level, $Quiet }
    function Invoke-Refresh { $script:SoRefreshed++ }
    function Show-ConfirmDialog { param($Title, $Message, $Owner) $null = $Title, $Message, $Owner; return $true }
    function Show-ThemedMessage { param($Owner, $Title, $Message, $Buttons, $Icon) $null = $Owner, $Message, $Buttons, $Icon; $script:SoMessages.Add([string]$Title) }
}

Describe 'The shared line after a late Cancel states no change' {
    BeforeEach { $script:SoLog = New-Object System.Collections.Generic.List[string] }

    It 'says only that the call was not stopped, for the result <Result>' -ForEach @(
        @{ Result = $false }, @{ Result = @{ Ok = $false; Message = 'Rename failed.' } }, @{ Result = $null }
    ) {
        . ([scriptblock]::Create((Get-ShellFunction -Name 'Invoke-SiteAction').Extent.Text))
        function Invoke-SuiteUiWork {
            param($Owner, $Runspace, $Title, $Message, $ScriptBlock, $ArgumentList, [switch]$ReadOnly, $SiteCode, $SMSProvider)
            $null = $Owner, $Runspace, $Title, $Message, $ScriptBlock, $ArgumentList, $ReadOnly, $SiteCode, $SMSProvider
            [pscustomobject]@{ Result = $script:SoResult; Error = $null; CancelRequested = $true; Abandoned = $false; State = @{} }
        }
        $script:SoResult = $Result
        $script:SiteActionRunspace = [pscustomobject]@{ RunspaceStateInfo = [pscustomobject]@{ State = 'Opened' } }
        $global:Prefs = @{ SiteCode = 'XYZ'; SMSProvider = 'provider.example' }
        $window = $null
        [void](Invoke-SiteAction -Title 'Change' -Message 'Working...' -ScriptBlock { })
        $script:SoLog.Count | Should -Be 1
        $script:SoLog[0] | Should -Be 'Change: Cancel was selected after the call to the site started. The call was not stopped.'
    }
}

Describe 'Invoke-SiteAction keeps a cancel apart from a failure' {
    BeforeEach {
        $script:SoLog = New-Object System.Collections.Generic.List[string]
        . ([scriptblock]::Create((Get-ShellFunction -Name 'Invoke-SiteAction').Extent.Text))
        function Invoke-SuiteUiWork {
            param($Owner, $Runspace, $Title, $Message, $ScriptBlock, $ArgumentList, [switch]$ReadOnly, $SiteCode, $SMSProvider)
            $null = $Owner, $Runspace, $Title, $Message, $ScriptBlock, $ArgumentList, $ReadOnly, $SiteCode, $SMSProvider
            return $script:SoWork
        }
        $script:SiteActionRunspace = [pscustomobject]@{ RunspaceStateInfo = [pscustomobject]@{ State = 'Opened' } }
        $global:Prefs = @{ SiteCode = 'XYZ'; SMSProvider = 'provider.example' }
        $window = $null
    }

    It 'throws a cancellation, with the text, for work that was dropped before it reached the site' {
        $script:SoWork = [pscustomobject]@{ Result = $null; Error = $null; CancelRequested = $true; Abandoned = $true; NoSiteChange = $true; State = @{} }
        $thrown = $null
        try { Invoke-SiteAction -Title 'Change' -Message 'Working...' -ScriptBlock { } } catch { $thrown = $_.Exception }
        $thrown | Should -BeOfType ([System.OperationCanceledException])
        $thrown.Message | Should -Be 'Cancelled. Nothing was changed.'
        $script:SoLog.Count | Should -Be 1
    }

    It 'does not say that nothing changed for a write that was dropped after it could have reached the site' {
        $script:SoWork = [pscustomobject]@{ Result = $null; Error = $null; CancelRequested = $true; Abandoned = $true; NoSiteChange = $false; State = @{} }
        $thrown = $null
        try { Invoke-SiteAction -Title 'Change' -Message 'Working...' -ScriptBlock { } } catch { $thrown = $_.Exception }
        $thrown | Should -BeOfType ([System.OperationCanceledException])
        $thrown.Message | Should -Match 'The result is not known'
        $thrown.Message | Should -Not -Match 'Nothing was changed'
    }

    It 'throws a cancellation when Cancel stopped the call before it started' {
        $script:SoWork = [pscustomobject]@{ Result = $null; Error = $null; CancelRequested = $true; Abandoned = $false; NoSiteChange = $false; State = @{ Cancelled = $true } }
        $thrown = $null
        try { Invoke-SiteAction -Title 'Change' -Message 'Working...' -ScriptBlock { } } catch { $thrown = $_.Exception }
        $thrown | Should -BeOfType ([System.OperationCanceledException])
        $thrown.Message | Should -Be 'Cancelled before the call to the site. Nothing was changed.'
    }

    It 'throws the error of the call as a failure, not as a cancellation' {
        $script:SoWork = [pscustomobject]@{ Result = $null; Error = 'x'; CancelRequested = $false; Abandoned = $false; NoSiteChange = $false; State = @{} }
        $thrown = $null
        try { Invoke-SiteAction -Title 'Change' -Message 'Working...' -ScriptBlock { } } catch { $thrown = $_.Exception }
        $thrown | Should -Not -BeNullOrEmpty
        $thrown | Should -Not -BeOfType ([System.OperationCanceledException])
        $thrown.Message | Should -Be 'x'
        $script:SoLog.Count | Should -Be 0
    }

    It 'logs no late-cancel line for read-only work that ended after Cancel' {
        $script:SoWork = [pscustomobject]@{ Result = 'r'; Error = $null; CancelRequested = $true; Abandoned = $false; NoSiteChange = $false; State = @{} }
        Invoke-SiteAction -ReadOnly -Title 'Read' -Message 'Working...' -ScriptBlock { } | Should -Be 'r'
        $script:SoLog.Count | Should -Be 0
    }
}

Describe 'A cancelled action does not report a failure' {
    BeforeEach { $script:SoLog = New-Object System.Collections.Generic.List[string]; $script:SoRefreshed = 0 }

    It 'Remove Collection logs no failure line when the call was cancelled' {
        function Invoke-SiteAction { param($Title, $Message, $ArgumentList, $ScriptBlock) $null = $Title, $Message, $ArgumentList, $ScriptBlock; throw (New-Object System.OperationCanceledException('Cancelled. Nothing was changed.')) }
        $gridCollections = [pscustomobject]@{ SelectedItem = [pscustomobject]@{ Name = 'Pilot'; CollectionID = 'XYZ00001'; IsBuiltIn = $false } }
        $window = $null
        & (Get-ClickHandler -Within $script:SoAst -Button 'btnRemoveColl')
        $script:SoLog -join '|' | Should -Not -Match 'Remove failed'
    }

    It 'Remove Collection still logs a failure for another exception' {
        function Invoke-SiteAction { param($Title, $Message, $ArgumentList, $ScriptBlock) $null = $Title, $Message, $ArgumentList, $ScriptBlock; throw 'provider down' }
        $gridCollections = [pscustomobject]@{ SelectedItem = [pscustomobject]@{ Name = 'Pilot'; CollectionID = 'XYZ00001'; IsBuiltIn = $false } }
        $window = $null
        & (Get-ClickHandler -Within $script:SoAst -Button 'btnRemoveColl')
        $script:SoLog -join '|' | Should -Match 'Remove failed'
    }
}

Describe 'The member dialog write' {
    It 'checks the cancel flag after the connection and before the add call' {
        $text = (Get-ShellFunction -Name 'Start-DirectMemberWrite').Extent.Text
        $connect = $text.IndexOf('Connect-CMSite')
        $cancel = $text.IndexOf("`$State['Cancel']", $connect)
        $add = $text.IndexOf('Add-DirectMember')
        $connect | Should -BeGreaterThan 0
        $cancel | Should -BeGreaterThan $connect
        $add | Should -BeGreaterThan $cancel
    }

    It 'builds string sets of the completed and failed IDs once for the list of members that were not removed' {
        $text = (Get-ShellFunction -Name 'Show-EditMembershipDialog').Extent.Text
        $text | Should -Match 'HashSet\[string\]'
        $text | Should -Not -Match 'notcontains \$_ -and \$failedIds'
    }
}

Describe 'Remove Collection states the real result' {
    BeforeEach { $script:SoLog = New-Object System.Collections.Generic.List[string]; $script:SoRefreshed = 0 }

    It 'says that the collection was not deleted when the result is false' {
        function Invoke-SiteAction { param($Title, $Message, $ArgumentList, $ScriptBlock) $null = $Title, $Message, $ArgumentList, $ScriptBlock; return $script:SoResult }
        $gridCollections = [pscustomobject]@{ SelectedItem = [pscustomobject]@{ Name = 'Pilot'; CollectionID = 'XYZ00001'; IsBuiltIn = $false } }
        $window = $null
        $handler = Get-ClickHandler -Within $script:SoAst -Button 'btnRemoveColl'
        $script:SoResult = $false
        & $handler
        $script:SoLog -join '|' | Should -Be 'Collection "Pilot" (XYZ00001) was not deleted. The log file has the details.'
        $script:SoLog.Clear()
        $script:SoResult = $true
        & $handler
        $script:SoLog -join '|' | Should -Be 'Removed collection "Pilot" (XYZ00001).'
    }
}
