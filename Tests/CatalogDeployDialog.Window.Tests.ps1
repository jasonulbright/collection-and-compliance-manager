#Requires -Modules Pester
# Window test of the deploy dialog of a catalog entry. The site code and the site server come from Options: the dialog
# shows them and does not let them change. The function is cut out of the script, and the dialog is shown, not modal.

BeforeDiscovery {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    if (-not $script:WindowGuard.Allowed -and -not $env:SUITE_WINDOW_GUARD_REPORTED) { Write-Host ('Window tests skipped: {0}.' -f $script:WindowGuard.Reason) }
}

BeforeAll {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    if (-not $script:WindowGuard.Allowed) { return }
    . "$PSScriptRoot\WindowConfig.ps1"
    $root = Split-Path -Parent $PSScriptRoot
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $script:AppConfig.Shell), [ref]$null, [ref]$null)
    $function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-CatalogDeployDialog' }, $true).Extent.Text
    $modal = 'if ([bool]$dlg.ShowDialog()) { return $global:__ccmDeployValues } else { return $null }'
    if (-not $function.Contains($modal)) { throw 'The modal call of the deploy dialog was not found.' }
    $probe = @'
$dlg.Show(); Wait-Layout $dlg
$seen = @{}
foreach ($name in $formControls.Keys) {
    $control = $formControls[$name]
    $seen[$name] = [pscustomobject]@{ ReadOnly = [bool]$control.IsReadOnly; Text = [string]$control.Text; ToolTip = [string]$control.ToolTip }
}
$dlg.Close()
return $seen
'@
    $function = $function.Replace($modal, $probe)
    $style = [string]$ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:DialogButtonStyleXaml' }, $true).Right.Expression.Value
    $script:Seen = @(Invoke-WpfSta -Arguments @{ Config = $script:AppConfig; Function = $function; Style = $style } -Script {
            $cfg = $Arguments.Config
            $window = Open-TestWindow -XamlPath (Join-Path $Root $cfg.Xaml) -Dark $true
            Initialize-ShellTheme -Window $window -Dark $true -Views $cfg.Views -OptionsButtonName $cfg.OptionsButton -LogLabelName $cfg.LogLabel -ActiveView $cfg.Views[0].Name
            $script:DialogButtonStyleXaml = $Arguments.Style
            $global:Prefs = @{ SiteCode = 'ZZQ'; SMSProvider = 'newcm.contoso.com' }
            . ([scriptblock]::Create($Arguments.Function))
            $entry = [pscustomobject]@{
                Id = 'sample'; DisplayName = 'Sample'; Subcategory = 'Hardening'; Severity = 'Warning'; EntryPath = $Root; Metadata = $null; DependsOn = @()
                Produces = @{ ConfigurationItems = @('Item'); ConfigurationBaselines = @('Baseline') }
                Builder = @{ Parameters = @(
                        @{ Name = 'SiteCode'; Type = 'String'; Required = $true; Default = $null; Description = 'Configuration Manager site code.' }
                        @{ Name = 'SiteServer'; Type = 'String'; Required = $true; Default = $null; Description = 'FQDN of the SMS Provider computer.' }
                        @{ Name = 'CollectionName'; Type = 'String'; Required = $false; Default = $null; Description = 'Collection.' }) }
            }
            Show-CatalogDeployDialog -Entry $entry
            $window.Close()
            Remove-Variable -Name Prefs -Scope Global -ErrorAction SilentlyContinue
        })[0]
}

AfterAll {
    if ($script:WindowGuard.Allowed) { Close-WpfSession }
}

Describe 'The deploy dialog of a catalog entry' -Skip:(-not $script:WindowGuard.Allowed) {
    It 'shows <Name> from Options and does not let it change' -ForEach @(
        @{ Name = 'SiteCode'; Value = 'ZZQ' }
        @{ Name = 'SiteServer'; Value = 'newcm.contoso.com' }
    ) {
        $script:Seen[$Name].Text | Should -BeExactly $Value
        $script:Seen[$Name].ReadOnly | Should -BeTrue
        $script:Seen[$Name].ToolTip | Should -BeExactly 'The value comes from Options. Change it there.'
    }

    It 'lets the other parameters change' {
        $script:Seen['CollectionName'].ReadOnly | Should -BeFalse
    }
}
