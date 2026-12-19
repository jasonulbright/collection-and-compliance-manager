#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Guard test (Q-237): the title and the subtitle of the first view in MainWindow.xaml are the same text as the entry of that view
# in the view table of the start script. The start script replaces the text when it shows a view, so a difference
# means that the window shows one text before the first view change and another after it. The test parses the files and opens no window.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    [xml]$script:Xaml = Get-Content -LiteralPath (Join-Path $script:Root 'MainWindow.xaml') -Raw
    $script:Ns = New-Object System.Xml.XmlNamespaceManager($script:Xaml.NameTable)
    $script:Ns.AddNamespace('p', 'http://schemas.microsoft.com/winfx/2006/xaml/presentation')
    $script:Ns.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'start-ccm.ps1'), [ref]$null, [ref]$null)
    $assign = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:ViewMeta' }, $true)
    $script:Meta = @{}
    foreach ($pair in $assign.Right.Expression.KeyValuePairs) {
        $entry = @{}
        foreach ($inner in $pair.Item2.PipelineElements[0].Expression.KeyValuePairs) { $entry[$inner.Item1.Value] = $inner.Item2.PipelineElements[0].Expression.Value }
        $script:Meta[$pair.Item1.Value] = $entry
    }
    function Get-XamlText([string]$Name) { $script:Xaml.SelectSingleNode(('//p:TextBlock[@x:Name="{0}"]' -f $Name), $script:Ns).GetAttribute('Text') }
}

Describe 'The page title and subtitle in the window file and in the start script agree' {
    It 'finds the view table and the two text blocks' {
        $script:Meta.Count | Should -BeGreaterThan 2
        Get-XamlText 'txtModuleTitle' | Should -Not -BeNullOrEmpty
        Get-XamlText 'txtModuleSubtitle' | Should -Not -BeNullOrEmpty
    }

    It 'has a view table entry for the first view that the window shows' {
        $script:Meta.ContainsKey((Get-XamlText 'txtModuleTitle')) | Should -BeTrue
    }

    It 'shows the same title in the window file and in the view table' {
        $title = Get-XamlText 'txtModuleTitle'
        $script:Meta[$title].Title | Should -BeExactly $title
    }

    It 'shows the same subtitle in the window file and in the view table' {
        $script:Meta[(Get-XamlText 'txtModuleTitle')].Subtitle | Should -BeExactly (Get-XamlText 'txtModuleSubtitle')
    }
}
