<#
.SYNOPSIS
    Main window of Collection and Compliance Manager, a tool that manages Configuration Manager device collections, WQL rules and compliance baselines.

.DESCRIPTION
    Sidebar navigation across three views (Collections, WQL Editor, Templates),
    inline action bar (Refresh, filter, status filter, exports), modal dialogs
    for Options and per-collection actions, log drawer, and status bar. Status
    conveyed by a glyph at ThemeForeground (no row-color coloring). Site code
    and SMS Provider configured from the Options sidebar button.

    Requirements:
      - PowerShell 5.1
      - .NET Framework 4.7.2+
      - MahApps.Metro DLLs in .\Lib\
      - CCMCommon module under .\Module\
      - ConfigurationManager console (provides Get-CMDeviceCollection family)

.NOTES
    ScriptName : start-ccm.ps1
    Version    : 2026.12.24.0041
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification='Per feedback_ps_wpf_handler_rules.md and PS51-WPF-001..003: flat-.ps1 GetNewClosure strips $script: scope. $global: survives closure scope-strip and keeps shared mutable state reachable from closure-captured handlers.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification='WPF event handler scriptblocks bind positional sender/args ($s, $e). The sender is required to fulfill the signature even when the handler body does not read it.')]
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# =============================================================================
# Startup transcript (best-effort).
# =============================================================================
$__txDir = Join-Path $PSScriptRoot 'Logs'
try {
    if (-not (Test-Path -LiteralPath $__txDir)) { New-Item -ItemType Directory -Path $__txDir -Force | Out-Null }
    $__tx = Join-Path $__txDir ('CCM-startup-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Start-Transcript -LiteralPath $__tx -Force | Out-Null
} catch { $null = $_ }

# =============================================================================
# STA guard. WPF requires STA. PS51-WPF-009.
# =============================================================================
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $psExe = (Get-Process -Id $PID).Path
    # This guard runs before the module imports, so SuiteCommon can be missing here.
    if (-not (Get-Command -Name Get-SuiteStaRelaunchArgument -ErrorAction SilentlyContinue)) {
        Import-Module (Join-Path $PSScriptRoot 'Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking
    }
    $fwd   = Get-SuiteStaRelaunchArgument -ScriptPath $PSCommandPath -BoundParameter $PSBoundParameters -Prefix @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA')
    Start-Process -FilePath $psExe -ArgumentList $fwd | Out-Null
    try { Stop-Transcript | Out-Null } catch { $null = $_ }
    exit 0
}

# =============================================================================
# Assemblies.
# =============================================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$libDir = Join-Path $PSScriptRoot 'Lib'
if (-not (Test-Path -LiteralPath $libDir)) {
    throw "Lib/ directory not found at: $libDir. The vendored MahApps.Metro DLLs are missing."
}

Get-ChildItem -LiteralPath $libDir -File -ErrorAction SilentlyContinue |
    Unblock-File -ErrorAction SilentlyContinue

[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'Microsoft.Xaml.Behaviors.dll'))
[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'ControlzEx.dll'))
[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'MahApps.Metro.dll'))

# =============================================================================
# Module import.
# =============================================================================
$__modulePath = Join-Path $PSScriptRoot 'Module\CCMCommon.psd1'
if (-not (Test-Path -LiteralPath $__modulePath)) {
    throw "Shared module not found at: $__modulePath"
}
Import-Module -Name $__modulePath -Force -DisableNameChecking
if (-not (Get-Command Initialize-Logging -ErrorAction SilentlyContinue)) {
    throw "CCMCommon imported but Initialize-Logging is not exported."
}

# =============================================================================
# Preferences (CCM.prefs.json next to the script).
# Closure-safe via $global:.
# =============================================================================
$global:PrefsPath = Join-Path $PSScriptRoot 'CCM.prefs.json'

# The site is chosen in the suite launcher. With a site, the first start copies the old site data into
# sites\<SITE>\tools\collection-and-compliance-manager (old files stay). With no site the tool keeps its old paths.
$script:Site = Resolve-SuiteToolSite -Tool 'collection-and-compliance-manager' -ToolRoot $PSScriptRoot -LegacyPrefsPath $global:PrefsPath

function Get-CmPreferences {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Returns the full preferences hashtable by design.')]
    param()
    $site = if ($script:Site) { $script:Site } else { [pscustomobject]@{ Active = $false } }
    $settings = Read-SuiteToolPrefs -Path $global:PrefsPath -Defaults @{
        DarkMode    = $true
        SiteCode    = ''
        SMSProvider = ''
        # Seconds to wait for the collection list before the load stops with a message.
        LoadTimeoutSeconds = 180
        # Empty means the Catalog folder beside the script. No default path is stored.
        CatalogPath = ''
        # A deploy that remediates to a collection with more members than this needs a second confirm.
        LargeCollectionMembers = 500
    } -Site $site -SiteKeys @('SiteCode', 'SMSProvider')
    # A path that an older version saved as the default (the Catalog folder of the install) is stale: it counts as empty.
    $settings.CatalogPath = ConvertTo-CcmCatalogPref -Value ([string]$settings.CatalogPath) -ToolRoot $PSScriptRoot -OnRead
    return $settings
}

function Save-CmPreferences {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Writes the full preferences hashtable by design.')]
    param([Parameter(Mandatory)][hashtable]$Prefs)
    $site = if ($script:Site) { $script:Site } else { [pscustomobject]@{ Active = $false } }
    # The shipped Catalog folder is never stored: an empty value stands for it.
    $toSave = $Prefs.Clone()
    if ($toSave.ContainsKey('CatalogPath')) { $toSave['CatalogPath'] = ConvertTo-CcmCatalogPref -Value ([string]$toSave['CatalogPath']) -ToolRoot $PSScriptRoot }
    if (-not (Save-SuiteToolPrefs -Path $global:PrefsPath -Settings $toSave -Site $site -SiteKeys @('SiteCode', 'SMSProvider'))) { try { Write-Log 'The settings were not saved completely. The next save tries again.' -Level WARN -Quiet } catch { $null = $_ } }
}

# The catalog folder in use: the path of the user, else the Catalog folder beside the script.
function Get-CmCatalogRoot {
    param()
    return (Resolve-CcmCatalogPath -Pref ([string]$global:Prefs.CatalogPath) -ToolRoot $PSScriptRoot)
}

$global:Prefs = Get-CmPreferences

# The suite launcher hands its site code and provider to each tool it starts. With a site, the site decides and
# these two variables are ignored here. With no site, a value saved in this tool wins and the variable fills an empty one.
if (-not $script:Site.Active) {
    if (-not $global:Prefs.SiteCode    -and $env:SUITE_CM_SITECODE) { $global:Prefs.SiteCode    = [string]$env:SUITE_CM_SITECODE }
    if (-not $global:Prefs.SMSProvider -and $env:SUITE_CM_PROVIDER) { $global:Prefs.SMSProvider = [string]$env:SUITE_CM_PROVIDER }
}

# =============================================================================
# Tool log.
# =============================================================================
$script:ToolLogPath = Join-Path $__txDir ('CCM-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
Initialize-Logging -LogPath $script:ToolLogPath
if ($script:Site.Active) { Write-Log ('Site {0}; data in {1}' -f $script:Site.SiteFolder, $script:Site.ToolFolder) }
elseif ($script:Site.Reason) { Write-Log ('No site data folder: {0}' -f $script:Site.Reason) }

# =============================================================================
# Load XAML and resolve named elements.
# =============================================================================
$xamlPath = Join-Path $PSScriptRoot 'MainWindow.xaml'
if (-not (Test-Path -LiteralPath $xamlPath)) {
    throw "MainWindow.xaml not found at: $xamlPath"
}
[xml]$xaml = Get-Content -LiteralPath $xamlPath -Raw
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [System.Windows.Markup.XamlReader]::Load($reader)

$txtAppTitle        = $window.FindName('txtAppTitle')
$txtVersion         = $window.FindName('txtVersion')
# Installed version: the script header is the single source of truth for the
# sidebar label and the About panel.
$script:AppVersion = '0.0.0'
foreach ($headerLine in (Get-Content -LiteralPath $PSCommandPath -TotalCount 80)) {
    if ($headerLine -match '^\s*Version\s*:\s*([0-9][0-9\.]*[0-9])\s*$') { $script:AppVersion = $Matches[1]; break }
}
if ($txtVersion) { $txtVersion.Text = 'v' + $script:AppVersion }
$txtThemeLabel      = $window.FindName('txtThemeLabel')
$toggleTheme        = $window.FindName('toggleTheme')

$btnViewCollections = $window.FindName('btnViewCollections')
$btnViewWqlEditor   = $window.FindName('btnViewWqlEditor')
$btnViewTemplates   = $window.FindName('btnViewTemplates')
$btnViewCatalog     = $window.FindName('btnViewCatalog')
$btnViewLive        = $window.FindName('btnViewLive')
$btnViewEditor      = $window.FindName('btnViewEditor')
$btnViewAuditing    = $window.FindName('btnViewAuditing')
$btnOptions         = $window.FindName('btnOptions')

$txtModuleTitle    = $window.FindName('txtModuleTitle')
$txtModuleSubtitle = $window.FindName('txtModuleSubtitle')

$btnRefresh           = $window.FindName('btnRefresh')
$txtFilter            = $window.FindName('txtFilter')
$cboCollectionFilter  = $window.FindName('cboCollectionFilter')
$btnExportCsv         = $window.FindName('btnExportCsv')
$btnExportHtml        = $window.FindName('btnExportHtml')

$viewCollections = $window.FindName('viewCollections')
$viewWqlEditor   = $window.FindName('viewWqlEditor')
$viewTemplates   = $window.FindName('viewTemplates')
$viewCatalog     = $window.FindName('viewCatalog')

$gridCatalog        = $window.FindName('gridCatalog')
$txtCatDetail       = $window.FindName('txtCatDetail')
$txtCatSelected     = $window.FindName('txtCatSelected')
$btnCatDeploy       = $window.FindName('btnCatDeploy')
$cboCatSubcategory  = $window.FindName('cboCatSubcategory')
$cboCatSeverity     = $window.FindName('cboCatSeverity')
$cboCatStatus       = $window.FindName('cboCatStatus')
$cboCatOsScope      = $window.FindName('cboCatOsScope')
$txtCatCve          = $window.FindName('txtCatCve')
$txtCatTenable      = $window.FindName('txtCatTenable')
$btnCatClearFilters = $window.FindName('btnCatClearFilters')

$viewLive            = $window.FindName('viewLive')
$gridLiveCIs         = $window.FindName('gridLiveCIs')
$gridLiveCBs         = $window.FindName('gridLiveCBs')
$gridLiveDeployments = $window.FindName('gridLiveDeployments')
$txtLiveDeplHeader   = $window.FindName('txtLiveDeplHeader')
$btnLiveEnableRem    = $window.FindName('btnLiveEnableRem')
$btnLiveDisableRem   = $window.FindName('btnLiveDisableRem')
$btnLiveRedeploy     = $window.FindName('btnLiveRedeploy')
$btnLiveReassign     = $window.FindName('btnLiveReassign')
$btnLiveDelete       = $window.FindName('btnLiveDelete')

$viewEditor             = $window.FindName('viewEditor')
$cboEditorCI            = $window.FindName('cboEditorCI')
$gridEditorSettings     = $window.FindName('gridEditorSettings')
$txtEditorDetail        = $window.FindName('txtEditorDetail')
$btnEditorAddSetting    = $window.FindName('btnEditorAddSetting')
$btnEditorEditSetting   = $window.FindName('btnEditorEditSetting')
$btnEditorRemoveSetting = $window.FindName('btnEditorRemoveSetting')

$viewAuditing        = $window.FindName('viewAuditing')
$tabAudit            = $window.FindName('tabAudit')
$gridAuditDrift      = $window.FindName('gridAuditDrift')
$gridAuditCompliance = $window.FindName('gridAuditCompliance')
$btnAuditExport      = $window.FindName('btnAuditExport')

$gridCollections     = $window.FindName('gridCollections')
$tabCollDetail       = $window.FindName('tabCollDetail')
$txtCollProperties   = $window.FindName('txtCollProperties')
$gridDirectMembers   = $window.FindName('gridDirectMembers')
$gridQueryRules      = $window.FindName('gridQueryRules')
$gridIncludeRules    = $window.FindName('gridIncludeRules')
$gridExcludeRules    = $window.FindName('gridExcludeRules')

$btnNewCollection  = $window.FindName('btnNewCollection')
$btnCopyCollection = $window.FindName('btnCopyCollection')
$btnEditMembership = $window.FindName('btnEditMembership')
$btnEvaluateColl   = $window.FindName('btnEvaluateColl')
$btnRemoveColl     = $window.FindName('btnRemoveColl')

$txtWqlTreeFilter      = $window.FindName('txtWqlTreeFilter')
$treeWqlCollections    = $window.FindName('treeWqlCollections')
$txtSelectedColl       = $window.FindName('txtSelectedColl')
$lstWqlRules           = $window.FindName('lstWqlRules')
$btnAddRule        = $window.FindName('btnAddRule')
$btnUpdateRule     = $window.FindName('btnUpdateRule')
$btnRemoveRule     = $window.FindName('btnRemoveRule')
$txtRuleName       = $window.FindName('txtRuleName')
$txtWqlEditor      = $window.FindName('txtWqlEditor')
$btnValidateWql    = $window.FindName('btnValidateWql')
$btnPreviewWql     = $window.FindName('btnPreviewWql')
$txtWqlValidation  = $window.FindName('txtWqlValidation')

$tabTemplateKind             = $window.FindName('tabTemplateKind')
$gridOperationalTemplates    = $window.FindName('gridOperationalTemplates')
$gridParameterizedTemplates  = $window.FindName('gridParameterizedTemplates')
$txtTemplateDescription      = $window.FindName('txtTemplateDescription')
$txtTemplateLimiting         = $window.FindName('txtTemplateLimiting')
$txtTemplateParamsHeader     = $window.FindName('txtTemplateParamsHeader')
$itemsTemplateParams         = $window.FindName('itemsTemplateParams')
$txtTemplateExpandedQuery    = $window.FindName('txtTemplateExpandedQuery')
$btnCopyToWqlEditor          = $window.FindName('btnCopyToWqlEditor')
$btnApplyTemplate            = $window.FindName('btnApplyTemplate')

$progressOverlay  = $window.FindName('progressOverlay')
$btnCancelWork     = $window.FindName('btnCancelWork')
$btnCancelRules    = $window.FindName('btnCancelRules')
$txtProgressTitle = $window.FindName('txtProgressTitle')
$txtProgressStep  = $window.FindName('txtProgressStep')

$lblLogOutput = $window.FindName('lblLogOutput')
$txtLog       = $window.FindName('txtLog')
$txtStatus    = $window.FindName('txtStatus')

$null = $txtAppTitle, $txtVersion, $tabTemplateKind

# =============================================================================
# Log drawer + status bar helpers.
# =============================================================================
function Add-LogLine {
    param([Parameter(Mandatory)][string]$Message)
    $ts = (Get-Date).ToString('HH:mm:ss')
    $line = '{0}  {1}' -f $ts, $Message
    if ([string]::IsNullOrWhiteSpace($txtLog.Text)) {
        $txtLog.Text = $line
    } else {
        $txtLog.AppendText([Environment]::NewLine + $line)
    }
    $txtLog.ScrollToEnd()
}

function Set-StatusText {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates an in-window TextBlock only; no external state.')]
    param([Parameter(Mandatory)][string]$Text)
    $txtStatus.Text = $Text
}

function Sync-FooterSite {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates an in-window TextBlock only; no external state.')]
    param()
    try { Update-SuiteFooter -Window $window -SiteCode ([string]$global:Prefs.SiteCode) -SiteServer ([string]$global:Prefs.SMSProvider) }
    catch { Write-Log ('Footer: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'The footer failed. The log file has the details.' }
}

# =============================================================================
# Title-bar drag fallback. PS51-WPF-033. SuiteCommon owns the hook.
# =============================================================================
Install-TitleBarDragFallback -Window $window

# =============================================================================
# Theme setup and toggle. Palette, sidebar, title bar, dialogs: SuiteCommon.
# =============================================================================
[void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Dark.Steel')

$script:ViewButtons = @(
    @{ Name = 'Collections'; Button = $btnViewCollections },
    @{ Name = 'WQL Editor';  Button = $btnViewWqlEditor   },
    @{ Name = 'Templates';   Button = $btnViewTemplates   },
    @{ Name = 'Catalog';     Button = $btnViewCatalog     },
    @{ Name = 'Live CI/CB';  Button = $btnViewLive        },
    @{ Name = 'Editor';      Button = $btnViewEditor      },
    @{ Name = 'Auditing';    Button = $btnViewAuditing    }
)
$script:ActiveView = 'Collections'

Initialize-SuiteTheme -Window $window `
    -IsDarkGetter { [bool]$global:Prefs['DarkMode'] } `
    -ActiveViewGetter { $script:ActiveView } `
    -ViewButtons $script:ViewButtons `
    -OptionsButton $btnOptions `
    -LogLabel $lblLogOutput

$__startIsDark = [bool]$global:Prefs['DarkMode']
$toggleTheme.IsOn = $__startIsDark
$txtThemeLabel.Text = if ($__startIsDark) { 'Dark Theme' } else { 'Light Theme' }
Update-SidebarButtonTheme
# NOTE: ChangeTheme to a non-default theme + WindowTitleBrush mutation are
# DEFERRED to $window.Add_Loaded. Calling them at script-top breaks the
# title bar's NCHITTEST routing.

$toggleTheme.Add_Toggled({
    $isDark = [bool]$toggleTheme.IsOn
    if ($isDark) {
        [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Dark.Steel')
        $txtThemeLabel.Text = 'Dark Theme'
    } else {
        [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Light.Blue')
        $txtThemeLabel.Text = 'Light Theme'
    }
    $global:Prefs['DarkMode'] = $isDark
    Save-CmPreferences -Prefs $global:Prefs
    Update-SidebarButtonTheme
    Update-TitleBarBrushes
    Add-LogLine ('Theme: {0}' -f $(if ($isDark) { 'dark' } else { 'light' }))
})

# =============================================================================
# View switching.
# =============================================================================
$script:ViewMeta = @{
    'Collections' = @{ Title = 'Collections'; Subtitle = 'Configure Site / Provider in Options, then select Refresh.' }
    'WQL Editor'  = @{ Title = 'WQL Editor';  Subtitle = 'Edit query rules on a selected collection. Validate syntax and preview matches before committing.' }
    'Templates'   = @{ Title = 'Templates';   Subtitle = '238 ready-made operational queries plus 20 parameterized templates. Apply to a collection or copy into the WQL Editor.' }
    'Catalog'     = @{ Title = 'Catalog';     Subtitle = 'Configuration Item / Baseline catalog from a local clone. Set the Catalog Path in Options, then select Reload Catalog.' }
    'Live CI/CB'  = @{ Title = 'Live CI/CB';  Subtitle = 'Configuration items and baselines on the live site. Select a baseline to see its deployments. Select Refresh to load or reload.' }
    'Editor'      = @{ Title = 'Editor';      Subtitle = 'Edit the compliance settings of a configuration item. Refresh to load CIs, pick one, then view / remove its settings.' }
    'Auditing'    = @{ Title = 'Auditing';    Subtitle = 'Drift (deployed [ccm:] tag compared with the catalog version), compliance summary, and evaluation freshness. Refresh to load or reload; export to CSV.' }
}

function Set-ActiveView {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates in-window Visibility + header text only.')]
    param([Parameter(Mandatory)][ValidateSet('Collections','WQL Editor','Templates','Catalog','Live CI/CB','Editor','Auditing')][string]$View)

    $script:ActiveView = $View

    $viewCollections.Visibility = if ($View -eq 'Collections') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewWqlEditor.Visibility   = if ($View -eq 'WQL Editor')  { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewTemplates.Visibility   = if ($View -eq 'Templates')   { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewCatalog.Visibility     = if ($View -eq 'Catalog')     { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewLive.Visibility        = if ($View -eq 'Live CI/CB')  { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewEditor.Visibility      = if ($View -eq 'Editor')      { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $viewAuditing.Visibility    = if ($View -eq 'Auditing')    { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }

    $meta = $script:ViewMeta[$View]
    if ($meta) {
        $txtModuleTitle.Text    = $meta.Title
        $txtModuleSubtitle.Text = $meta.Subtitle
    }

    Update-SidebarButtonTheme
    Update-ActionBarVisibility
    Update-Filter
    Update-StatusBarSummary
}

$btnViewCollections.Add_Click({ Set-ActiveView -View 'Collections' })
$btnViewWqlEditor.Add_Click({   Set-ActiveView -View 'WQL Editor'   })
$btnViewTemplates.Add_Click({   Set-ActiveView -View 'Templates'    })
$btnViewCatalog.Add_Click({     Set-ActiveView -View 'Catalog'      })
$btnViewLive.Add_Click({        Set-ActiveView -View 'Live CI/CB'   })
$btnViewEditor.Add_Click({      Set-ActiveView -View 'Editor'       })
$btnViewAuditing.Add_Click({    Set-ActiveView -View 'Auditing'     })

# =============================================================================
# Crash handlers (PS51-WPF-010, PS51-WPF-011, PS51-WPF-025).
# =============================================================================
$global:__crashLog = Join-Path $__txDir ('CCM-crash-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

$global:__writeCrash = {
    param($Source, $Exception)
    try {
        $lines = @()
        $lines += ('=== ' + $Source + ' @ ' + (Get-Date -Format 'o') + ' ===')
        $lines += ('Type   : ' + $Exception.GetType().FullName)
        $lines += ('Message: ' + $Exception.Message)
        $lines += ('Stack  :')
        $lines += ([string]$Exception.StackTrace).Split([Environment]::NewLine)
        $inner = $Exception.InnerException
        $depth = 1
        while ($inner) {
            $lines += ('--- InnerException depth ' + $depth + ' ---')
            $lines += ('Type   : ' + $inner.GetType().FullName)
            $lines += ('Message: ' + $inner.Message)
            $lines += ('Stack  :')
            $lines += ([string]$inner.StackTrace).Split([Environment]::NewLine)
            $inner = $inner.InnerException
            $depth++
        }
        [System.IO.File]::AppendAllText($global:__crashLog, (($lines -join [Environment]::NewLine) + [Environment]::NewLine))
    } catch { $null = $_ }
}

$window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    & $global:__writeCrash 'DispatcherUnhandledException' $e.Exception
    $e.Handled = $false
})

[AppDomain]::CurrentDomain.Add_UnhandledException({
    param($s, $e)
    & $global:__writeCrash 'AppDomainUnhandledException' ([Exception]$e.ExceptionObject)
})

# =============================================================================
# Glyph mapping per brand: U+2713/U+2717/U+22EF/U+26A0 at ThemeForeground (no colored fills).
# =============================================================================
function Get-CollectionTypeGlyph {
    param($Collection)
    if ($Collection.IsBuiltIn) { return [char]0x22EF }   # U+22EF system-managed, read-only
    return ''
}

# =============================================================================
# State for the collections / templates / WQL editor views.
# =============================================================================
$script:Collections          = @()         # decorated for grid (with TypeGlyph)
$script:RawCollections       = @()         # raw module output
$script:CollectionRulesIndex = @{}         # CollectionID -> @{ Direct=[]; Query=[]; Include=[]; Exclude=[] }
$script:LastRefreshTime      = $null
$script:IsConnectedFromBg    = $false

$script:OperationalTemplates    = @()
$script:ParameterizedTemplates  = @()

$script:CatalogIndex            = @()       # decorated catalog entries (with grid display fields)
$global:CatalogFilterSuppress   = $false    # raised around programmatic facet mutation (wiring-gotchas section 0)

$script:LiveCIs                 = @()       # shaped Configuration Item rows
$script:LiveCBs                 = @()       # shaped Configuration Baseline rows

$script:EditorSettings          = @()       # shaped setting rows for the selected CI

$script:AuditDrift              = @()       # drift report rows
$script:AuditCompliance         = @()       # compliance summary rows (with Stale flag)

$script:CurrentTemplate    = $null         # selected template (operational or parameterized)
$script:CurrentTemplateRow = $null         # bound parameter rows for ItemsControl
$script:CurrentTemplateExpanded = ''       # most recent expanded query

# =============================================================================
# Action bar visibility and status bar summary.
# =============================================================================
function Update-ActionBarVisibility {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Toggles in-window Visibility only.')]
    param()

    switch ($script:ActiveView) {
        'Collections' {
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Visible
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Visible
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Visible
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Refresh'
            $txtFilter.Tag                  = 'Filter by name, ID, or comment...'
        }
        'WQL Editor' {
            # Hide every action-bar control except Refresh: the in-view tree's
            # own filter textbox handles collection filtering on this view, so
            # the wide global filter would just steal real estate at the top.
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Collapsed
            $btnRefresh.Content             = 'Refresh'
        }
        'Templates' {
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Reload Templates'
            $txtFilter.Tag                  = 'Filter by category or name...'
        }
        'Catalog' {
            # Structured facets live in the view's own left panel; the global bar
            # keeps only the free-text filter (name / Id) and Reload.
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Reload Catalog'
            $txtFilter.Tag                  = 'Filter by name or Id...'
        }
        'Live CI/CB' {
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Refresh'
            $txtFilter.Tag                  = 'Filter items / baselines by name...'
        }
        'Editor' {
            # Settings are filtered in-view by name; CI pick is via the combo.
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Reload CIs'
            $txtFilter.Tag                  = 'Filter settings by name...'
        }
        'Auditing' {
            $cboCollectionFilter.Visibility = [System.Windows.Visibility]::Collapsed
            $btnExportCsv.Visibility        = [System.Windows.Visibility]::Collapsed
            $btnExportHtml.Visibility       = [System.Windows.Visibility]::Collapsed
            $txtFilter.Visibility           = [System.Windows.Visibility]::Visible
            $btnRefresh.Content             = 'Refresh'
            $txtFilter.Tag                  = 'Filter by baseline name...'
        }
    }
    if ($txtFilter.Visibility -eq [System.Windows.Visibility]::Visible) {
        [MahApps.Metro.Controls.TextBoxHelper]::SetWatermark($txtFilter, [string]$txtFilter.Tag)
    }
}

function Update-StatusBarSummary {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates an in-window TextBlock only.')]
    param()

    $parts = @()
    if ($script:IsConnectedFromBg -and $global:Prefs.SiteCode) {
        $parts += "Connected to $($global:Prefs.SiteCode)"
    } elseif (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        $parts += 'Open Options to configure site code and SMS Provider'
    } else {
        $parts += 'Ready. Select Refresh.'
    }
    if ($script:RawCollections -and @($script:RawCollections).Count -gt 0) {
        $parts += ('{0} collections' -f @($script:RawCollections).Count)
    }
    if ($script:OperationalTemplates -and @($script:OperationalTemplates).Count -gt 0) {
        $parts += ('{0} operational templates' -f @($script:OperationalTemplates).Count)
    }
    if ($script:ParameterizedTemplates -and @($script:ParameterizedTemplates).Count -gt 0) {
        $parts += ('{0} parameterized templates' -f @($script:ParameterizedTemplates).Count)
    }
    if ($script:LastRefreshTime) {
        $parts += ('last refresh {0}' -f $script:LastRefreshTime.ToString('HH:mm:ss'))
    }
    Set-StatusText ($parts -join '   |   ')
}

# =============================================================================
# Filter and detail panels.
# =============================================================================
function Get-CollectionFilterValue {
    if (-not $cboCollectionFilter.SelectedItem) { return 'All' }
    $item = $cboCollectionFilter.SelectedItem
    if ($item -is [System.Windows.Controls.ComboBoxItem]) { return [string]$item.Content }
    return [string]$item
}

function Test-CollectionFilterMatch {
    param($Row, [string]$Filter)
    switch ($Filter) {
        'All'                  { return $true }
        'Built-In Only'        { return [bool]$Row.IsBuiltIn }
        'Custom Only'          { return -not [bool]$Row.IsBuiltIn }
        'Empty (Zero Members)' { return ([int]$Row.MemberCount -eq 0) }
        'Has Direct Members'   { return ([int]$Row.DirectCount -gt 0) }
        'Has Query Rules'      { return ([int]$Row.QueryCount -gt 0) }
        default                { return $true }
    }
}

function Update-Filter {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Recomputes ItemsSource on the active grid only.')]
    param()

    $needle = ([string]$txtFilter.Text).Trim().ToLowerInvariant()

    switch ($script:ActiveView) {
        'Collections' {
            $rows = $script:Collections
            if ($needle) {
                $rows = @($rows | Where-Object {
                    ([string]$_.Name).ToLowerInvariant().Contains($needle) -or
                    ([string]$_.CollectionID).ToLowerInvariant().Contains($needle) -or
                    ([string]$_.Comment).ToLowerInvariant().Contains($needle)
                })
            }
            $filterValue = Get-CollectionFilterValue
            if ($filterValue -ne 'All') {
                $rows = @($rows | Where-Object { Test-CollectionFilterMatch -Row $_ -Filter $filterValue })
            }
            $gridCollections.ItemsSource = $rows
        }
        'WQL Editor' {
            # No-op: the inline tree's own filter (txtWqlTreeFilter) drives
            # filtering on this view. The global filter textbox is hidden.
        }
        'Templates' {
            $opRows = $script:OperationalTemplates
            $paRows = $script:ParameterizedTemplates
            if ($needle) {
                $opRows = @($opRows | Where-Object {
                    ([string]$_.Name).ToLowerInvariant().Contains($needle) -or
                    ([string]$_.Category).ToLowerInvariant().Contains($needle)
                })
                $paRows = @($paRows | Where-Object {
                    ([string]$_.Name).ToLowerInvariant().Contains($needle) -or
                    ([string]$_.Category).ToLowerInvariant().Contains($needle)
                })
            }
            $gridOperationalTemplates.ItemsSource    = $opRows
            $gridParameterizedTemplates.ItemsSource  = $paRows
        }
        'Catalog' {
            $rows = $script:CatalogIndex
            if ($needle) {
                $rows = @($rows | Where-Object {
                    ([string]$_.DisplayName).ToLowerInvariant().Contains($needle) -or
                    ([string]$_.Id).ToLowerInvariant().Contains($needle)
                })
            }
            $sub = [string]$cboCatSubcategory.SelectedItem
            if ($sub -and $sub -ne 'All') { $rows = @($rows | Where-Object { $_.Subcategory -eq $sub }) }
            $sev = [string]$cboCatSeverity.SelectedItem
            if ($sev -and $sev -ne 'All') { $rows = @($rows | Where-Object { $_.Severity -eq $sev }) }
            $stat = [string]$cboCatStatus.SelectedItem
            if ($stat -and $stat -ne 'All') { $rows = @($rows | Where-Object { $_.Status -eq $stat }) }
            $os = [string]$cboCatOsScope.SelectedItem
            if ($os -and $os -ne 'All') {
                $rows = @($rows | Where-Object { (@($_.OsScope.Client) + @($_.OsScope.Server)) -contains $os })
            }
            $cve = ([string]$txtCatCve.Text).Trim().ToLowerInvariant()
            if ($cve) { $rows = @($rows | Where-Object { (@($_.Cves) -join ' ').ToLowerInvariant().Contains($cve) }) }
            $plugin = ([string]$txtCatTenable.Text).Trim()
            if ($plugin) { $rows = @($rows | Where-Object { (@($_.TenablePlugins) -join ' ').Contains($plugin) }) }
            $gridCatalog.ItemsSource = $rows
        }
        'Live CI/CB' {
            $ciRows = $script:LiveCIs
            $cbRows = $script:LiveCBs
            if ($needle) {
                $ciRows = @($ciRows | Where-Object { ([string]$_.Name).ToLowerInvariant().Contains($needle) })
                $cbRows = @($cbRows | Where-Object { ([string]$_.Name).ToLowerInvariant().Contains($needle) })
            }
            $gridLiveCIs.ItemsSource = $ciRows
            $gridLiveCBs.ItemsSource = $cbRows
        }
        'Editor' {
            $rows = $script:EditorSettings
            if ($needle) {
                $rows = @($rows | Where-Object { ([string]$_.SettingName).ToLowerInvariant().Contains($needle) })
            }
            $gridEditorSettings.ItemsSource = $rows
        }
        'Auditing' {
            $drift = $script:AuditDrift
            $comp  = $script:AuditCompliance
            if ($needle) {
                $drift = @($drift | Where-Object { ([string]$_.Baseline).ToLowerInvariant().Contains($needle) })
                $comp  = @($comp  | Where-Object { ([string]$_.Baseline).ToLowerInvariant().Contains($needle) })
            }
            $gridAuditDrift.ItemsSource      = $drift
            $gridAuditCompliance.ItemsSource = $comp
        }
    }
}

$txtFilter.Add_TextChanged({ Update-Filter })
$cboCollectionFilter.Add_SelectionChanged({ Update-Filter })

# Collection grid -> detail panel
$gridCollections.Add_SelectionChanged({
    $row = $gridCollections.SelectedItem
    if (-not $row) {
        $txtCollProperties.Text = 'Select a collection to see its properties.'
        $gridDirectMembers.ItemsSource = $null
        $gridQueryRules.ItemsSource    = $null
        $gridIncludeRules.ItemsSource  = $null
        $gridExcludeRules.ItemsSource  = $null
        return
    }

    $lines = @(
        ('Name: {0}' -f $row.Name),
        ('Collection ID: {0}' -f $row.CollectionID),
        ('Member Count: {0}' -f $row.MemberCount),
        ('Limiting Collection: {0}' -f $row.LimitingCollection),
        ('Refresh Type: {0}' -f $row.RefreshType),
        ('Built-In: {0}' -f $row.IsBuiltIn),
        '',
        'Comment:',
        $row.Comment
    )
    $txtCollProperties.Text = $lines -join [Environment]::NewLine

    $idx = $script:CollectionRulesIndex[$row.CollectionID]
    if ($idx) {
        $gridQueryRules.ItemsSource    = $idx.Query
        $gridIncludeRules.ItemsSource  = $idx.Include
        $gridExcludeRules.ItemsSource  = $idx.Exclude
    } else {
        $gridQueryRules.ItemsSource    = $null
        $gridIncludeRules.ItemsSource  = $null
        $gridExcludeRules.ItemsSource  = $null
    }

    # Direct members are loaded lazily to keep refresh times bounded for
    # large environments. Triggered when the user picks the Direct Members tab.
    $gridDirectMembers.ItemsSource = $null
    $gridDirectMembers.Tag = $row.CollectionID
})

$tabCollDetail.Add_SelectionChanged({
    if ($tabCollDetail.SelectedIndex -ne 1) { return }   # Direct Members tab
    $collId = [string]$gridDirectMembers.Tag
    if (-not $collId) { return }
    if ($gridDirectMembers.ItemsSource) { return }       # already loaded

    Invoke-LoadDirectMembers -CollectionID $collId
})

# WQL Editor: inline TreeView (left pane) drives rule list + editor on the right.
$script:WqlSelectedCollection = $null

function Apply-WqlCollectionSelection {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates in-window TextBlock + ListBox only.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification='Apply reads naturally as the action verb here.')]
    param($Collection)
    $script:WqlSelectedCollection = $Collection
    if (-not $Collection) {
        $txtSelectedColl.Text = 'Pick a collection from the tree on the left.'
        $lstWqlRules.ItemsSource = @()
        $lstWqlRules.Tag = @()
        return
    }
    $txtSelectedColl.Text = ('Editing Rules in: {0}  ({1}, {2} members)' -f $Collection.Name, $Collection.CollectionID, $Collection.MemberCount)
    $idx = $script:CollectionRulesIndex[$Collection.CollectionID]
    if ($idx) {
        $names = @($idx.Query | ForEach-Object { $_.RuleName })
        $lstWqlRules.Tag = $names
        $lstWqlRules.ItemsSource = $names
    } else {
        $lstWqlRules.Tag = @()
        $lstWqlRules.ItemsSource = @()
    }
    $txtRuleName.Text = ''
    $txtWqlEditor.Text = ''
    $txtWqlValidation.Text = ''
}

function Update-WqlTreeFromState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Rebuilds the in-window WQL TreeView only.')]
    param([string]$Needle = '')
    if (-not $treeWqlCollections) { return }
    if (-not $script:Collections -or @($script:Collections).Count -eq 0) {
        $treeWqlCollections.Items.Clear()
        return
    }
    Build-CollectionTree -TreeView $treeWqlCollections `
        -AllCollections $script:Collections `
        -AllFolders     $script:Folders `
        -Needle         $Needle
}

$txtWqlTreeFilter.Add_TextChanged({
    Update-WqlTreeFromState -Needle ([string]$txtWqlTreeFilter.Text)
})

$treeWqlCollections.Add_SelectedItemChanged({
    $node = $treeWqlCollections.SelectedItem
    if (-not $node -or -not $node.Tag) { return }
    if ($node.Tag.Type -eq 'Collection') {
        Apply-WqlCollectionSelection -Collection $node.Tag.Object
    }
})

$lstWqlRules.Add_SelectionChanged({
    $name = [string]$lstWqlRules.SelectedItem
    if (-not $name) { return }
    $coll = $script:WqlSelectedCollection
    if (-not $coll) { return }
    $idx = $script:CollectionRulesIndex[$coll.CollectionID]
    if (-not $idx) { return }
    $rule = $idx.Query | Where-Object { $_.RuleName -eq $name } | Select-Object -First 1
    if ($rule) {
        $txtRuleName.Text  = $rule.RuleName
        $txtWqlEditor.Text = $rule.QueryExpression
        $txtWqlValidation.Text = ''
    }
})

# Templates: selection -> populate detail + parameter form
$gridOperationalTemplates.Add_SelectionChanged({
    $row = $gridOperationalTemplates.SelectedItem
    if (-not $row) { return }
    Show-TemplateDetail -Template $row -IsParameterized $false
})

$gridParameterizedTemplates.Add_SelectionChanged({
    $row = $gridParameterizedTemplates.SelectedItem
    if (-not $row) { return }
    Show-TemplateDetail -Template $row -IsParameterized $true
})

function Show-TemplateDetail {
    param([Parameter(Mandatory)]$Template, [bool]$IsParameterized)

    $script:CurrentTemplate = $Template
    $txtTemplateDescription.Text = [string]$Template.Description
    $txtTemplateLimiting.Text    = [string]$Template.LimitingCollection

    if ($IsParameterized -and $Template.Parameters -and @($Template.Parameters).Count -gt 0) {
        $rows = New-Object System.Collections.ObjectModel.ObservableCollection[psobject]
        foreach ($p in @($Template.Parameters)) {
            $obj = [PSCustomObject]@{
                Placeholder = [string]$p.Placeholder
                Label       = [string]$p.Label
                HelpText    = [string]$p.HelpText
                Value       = [string]$p.DefaultValue
            }
            $rows.Add($obj)
        }
        $script:CurrentTemplateRow = $rows
        $itemsTemplateParams.ItemsSource = $rows
        $txtTemplateParamsHeader.Visibility = [System.Windows.Visibility]::Visible

        # Live re-expand when any value changes. ItemsControl bind is two-way;
        # use a CollectionChanged + property-change loop on each row to refresh.
        foreach ($r in $rows) {
            $r | Add-Member -MemberType NoteProperty -Name '__pcb' -Value $null -Force -ErrorAction SilentlyContinue
        }

        Update-TemplateExpandedQuery
    } else {
        $script:CurrentTemplateRow = $null
        $itemsTemplateParams.ItemsSource = $null
        $txtTemplateParamsHeader.Visibility = [System.Windows.Visibility]::Collapsed
        $script:CurrentTemplateExpanded = [string]$Template.Query
        $txtTemplateExpandedQuery.Text = $script:CurrentTemplateExpanded
    }
}

function Update-TemplateExpandedQuery {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Rewrites a text box in the window; it changes nothing on the site.')]
    param()
    if (-not $script:CurrentTemplate) { return }
    $tpl = $script:CurrentTemplate
    if (-not $script:CurrentTemplateRow) {
        $script:CurrentTemplateExpanded = [string]$tpl.Query
    } else {
        $values = @{}
        foreach ($r in $script:CurrentTemplateRow) {
            $values[[string]$r.Placeholder] = [string]$r.Value
        }
        $expanded = [string]$tpl.Query
        foreach ($k in $values.Keys) {
            $expanded = $expanded.Replace($k, $values[$k])
        }
        $script:CurrentTemplateExpanded = $expanded
    }
    $txtTemplateExpandedQuery.Text = $script:CurrentTemplateExpanded
}

# Re-expand on textbox edits inside the parameter ItemsControl. The
# ItemsControl binds Value Mode=TwoWay UpdateSourceTrigger=PropertyChanged,
# so each keystroke pushes the new value into the row. We just need to
# trigger Update-TemplateExpandedQuery on any descendant TextBox change.
$itemsTemplateParams.AddHandler(
    [System.Windows.Controls.TextBox]::TextChangedEvent,
    [System.Windows.RoutedEventHandler]{ Update-TemplateExpandedQuery }
)

# =============================================================================
# Background runspace for refresh and lazy member fetch.
# =============================================================================
$script:BgRunspace     = $null
$script:BgPowerShell   = $null
$script:BgInvokeHandle = $null
$script:BgState        = $null
$script:BgTimer        = $null
$script:BgGraveyard    = @()

# The compliance changes (dependency, catalog deploy, live deployment actions, setting add, edit and remove) run in the
# background runspace. Their handles are kept here: while one runs, the window does not close and Options does not open,
# because both close the runspace and would cut the change off.
$script:SiteWriteHandles = New-Object System.Collections.Generic.List[object]

function Test-SiteWriteRunning {
    return [bool](@($script:SiteWriteHandles | Where-Object { $_ -and -not $_.IsCompleted }).Count)
}

function Test-SiteWriteBlock {
    # Returns $true, and says why, when a site change still runs.
    param([Parameter(Mandatory)][string]$Action)
    if (-not (Test-SiteWriteRunning)) { return $false }
    $text = ('{0}: a change to the site is still running. Wait until the log reports it.' -f $Action)
    Add-LogLine $text
    Set-StatusText $text
    return $true
}

function Test-BgBusy {
    # All background jobs share one STA runspace. Posting a second pipeline while one is
    # running just queues it -- the new job's state never completes until the first frees,
    # leaving the UI showing a stale "loading" / disabled state. Refuse to start a new one
    # while the runspace is busy. ($script:BgRunspace is $null before the first job.)
    if ($script:BgRunspace -and $script:BgRunspace.RunspaceAvailability -eq 'Busy') {
        Add-LogLine 'A background operation is still running. Wait for it to finish.'
        return $true
    }
    return $false
}

function Initialize-BgRunspace {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Lazy-init of the background runspace; idempotent.')]
    param()
    if ($script:BgRunspace -and $script:BgRunspace.RunspaceStateInfo.State -eq 'Opened') { return }

    $script:BgRunspace = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
}

function Dispose-BgWork {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification='Dispose semantics intentional and reads as a single action.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Tears down ephemeral runspace plumbing only.')]
    param()
    $script:BgGraveyard = @(Stop-SuiteBgWork -PowerShell $script:BgPowerShell -Timer $script:BgTimer -Graveyard $script:BgGraveyard)
    $script:BgTimer        = $null
    $script:BgPowerShell   = $null
    $script:BgInvokeHandle = $null
}

# Cancel stops the running load. The cancel flag lets a worker that reads it stop at its next step; the pipeline is stopped
# without blocking the window, and the background runspace is dropped, so that the next load never queues behind a call
# that is stuck on an unresponsive provider.
function Invoke-CancelWork {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Stops ephemeral background work only.')]
    param()
    if (-not $script:BgPowerShell) { return }
    if ($script:BgState) { $script:BgState['Cancel'] = $true }
    Dispose-BgWork
    Close-SuiteBgRunspace -Runspace $script:BgRunspace
    $script:BgRunspace = $null
    $script:BgState = $null
    $script:IsConnectedFromBg = $false
    $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
    $btnRefresh.IsEnabled = $true
    Add-LogLine 'Cancelled. Nothing was changed.'
    Set-StatusText 'Cancelled.'
}$btnCancelWork.Add_Click({ Invoke-CancelWork })

function Invoke-Refresh {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts work to the background runspace and arms a DispatcherTimer.')]
    param()

    if ($script:ActiveView -eq 'Templates') {
        # Templates load locally from disk; no ConfigMgr dependency.
        Invoke-LoadTemplates
        return
    }

    if ($script:ActiveView -eq 'Catalog') {
        # Catalog reads a local clone from disk; no ConfigMgr dependency.
        Invoke-LoadCatalog
        return
    }

    if ($script:ActiveView -eq 'Live CI/CB') {
        Invoke-LoadLive
        return
    }

    if ($script:ActiveView -eq 'Editor') {
        Invoke-LoadEditorCIs
        return
    }

    if ($script:ActiveView -eq 'Auditing') {
        Invoke-LoadAuditing
        return
    }

    if (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        Add-LogLine 'Refresh: site code and SMS Provider must be set in Options first.'
        Set-StatusText 'Open Options to configure site code and SMS Provider, then refresh.'
        return
    }

    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    Dispose-BgWork

    $script:BgState = [hashtable]::Synchronized(@{
        Step     = 'Connecting...'
        Done     = $false
        Result   = $null
        ErrorMsg = $null
    })
    $script:LoadStarted = Get-Date
    Stop-RulesLoad

    $btnRefresh.IsEnabled = $false
    $txtProgressTitle.Text = 'Loading Collections'
    $txtProgressStep.Text  = 'Connecting...'
    $btnCancelWork.Visibility = [System.Windows.Visibility]::Visible
    $progressOverlay.Visibility = [System.Windows.Visibility]::Visible
    Add-LogLine ('Refresh: site={0} provider={1}' -f $global:Prefs.SiteCode, $global:Prefs.SMSProvider)
    Set-StatusText 'Refreshing...'

    $siteCode    = [string]$global:Prefs.SiteCode
    $smsProvider = [string]$global:Prefs.SMSProvider

    $script:BgPowerShell = [powershell]::Create()
    $script:BgPowerShell.Runspace = $script:BgRunspace
    [void]$script:BgPowerShell.AddScript({
        param($SiteCode, $SMSProvider, $State)
        try {
            if (-not (Test-CMConnection)) {
                $State.Step = "Connecting to $SiteCode..."
                $ok = Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider
                if (-not $ok) {
                    $State.ErrorMsg = "Failed to connect to site $SiteCode (provider $SMSProvider)."
                    return
                }
            }

            $State.Step = 'Loading folder hierarchy...'
            $folders   = @()
            $folderMap = @{}
            try {
                $folders   = @(Invoke-SuiteCMRead -Description 'Folder hierarchy' -ScriptBlock { Get-CMCollectionFolderTree -SMSProvider $SMSProvider -SiteCode $SiteCode })
                $folderMap = Invoke-SuiteCMRead -Description 'Folder map' -ScriptBlock { Get-CMCollectionFolderMap -SMSProvider $SMSProvider -SiteCode $SiteCode }
            } catch {
                # Non-fatal: if CIM is blocked, picker degrades to a flat root list.
                $folders = @()
                $folderMap = @{}
            }

            $State.Step = 'Loading device collections...'
            $collections = @(Invoke-SuiteCMRead -Description 'Device collections' -ScriptBlock { Get-AllDeviceCollections })

            # Annotate each collection with its FolderID (0 = tree root).
            $collections = @($collections | ForEach-Object {
                $fid = if ($folderMap.ContainsKey([string]$_.CollectionID)) { [int]$folderMap[[string]$_.CollectionID] } else { 0 }
                $_ | Add-Member -MemberType NoteProperty -Name FolderID -Value $fid -Force -PassThru
            })

            # One bulk query returned the list. The rules of each collection are read afterwards in their own runspace
            # (Start-RulesLoad), so that the window shows the list now and the shared runspace is free again.
            $State.Result = [PSCustomObject]@{
                Collections = $collections
                Folders     = $folders
            }
        }
        catch {
            Write-Log ('Refresh failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.'
        }
        finally {
            $State.Done = $true
        }
    }).AddArgument($siteCode).AddArgument($smsProvider).AddArgument($script:BgState)

    $script:BgInvokeHandle = $script:BgPowerShell.BeginInvoke()

    $script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:BgTimer.Add_Tick({
        if ($script:BgState -and -not $script:BgState.Done -and $script:LoadStarted -and ((Get-Date) - $script:LoadStarted).TotalSeconds -gt (Get-LoadTimeoutSeconds)) {
            # The list has a time limit. A provider that does not answer ends the load with a message that says what happened.
            Invoke-CancelWork
            $message = ('Loading the collection list took longer than {0} seconds, so it was stopped. Check the connection to the SMS Provider {1}, then refresh again.' -f (Get-LoadTimeoutSeconds), $global:Prefs.SMSProvider)
            Add-LogLine $message
            Set-StatusText $message
            return
        }
        if ($script:BgState) {
            $current = [string]$script:BgState.Step
            if ($txtProgressStep.Text -ne $current) { $txtProgressStep.Text = $current }
        }
        if ($script:BgState -and $script:BgState.Done) {
            $script:BgTimer.Stop()
            try { [void]$script:BgPowerShell.EndInvoke($script:BgInvokeHandle) } catch { $null = $_ }
            try { $script:BgPowerShell.Dispose() } catch { $null = $_ }
            $script:BgPowerShell   = $null
            $script:BgInvokeHandle = $null

            if ($script:BgState.ErrorMsg) {
                $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
                $btnRefresh.IsEnabled = $true
                $script:IsConnectedFromBg = $false
                Add-LogLine ('Refresh failed. {0}' -f $script:BgState.ErrorMsg)
                Set-StatusText 'Refresh failed.'
                return
            }

            $script:IsConnectedFromBg = $true
            $r = $script:BgState.Result
            $script:RawCollections       = @($r.Collections)
            $script:CollectionRulesIndex = [hashtable]::Synchronized(@{})
            $script:Folders              = @($r.Folders)
            $script:FolderById           = @{}
            foreach ($f in $script:Folders) { $script:FolderById[[int]$f.FolderID] = $f }
            $script:LastRefreshTime      = Get-Date

            $script:Collections = @($script:RawCollections | ForEach-Object {
                $idx = $script:CollectionRulesIndex[$_.CollectionID]
                $directCount = if ($idx) { @($idx.Direct).Count }  else { $null }
                $queryCount  = if ($idx) { @($idx.Query).Count }   else { $null }
                [PSCustomObject]@{
                    TypeGlyph          = Get-CollectionTypeGlyph -Collection $_
                    Name               = $_.Name
                    CollectionID       = $_.CollectionID
                    MemberCount        = $_.MemberCount
                    LimitingCollection = $_.LimitToCollectionName
                    RefreshType        = $_.RefreshType
                    Comment            = $_.Comment
                    IsBuiltIn          = $_.IsBuiltIn
                    DirectCount        = $directCount
                    QueryCount         = $queryCount
                    FolderID           = [int]$_.FolderID
                }
            })

            $gridCollections.ItemsSource = $script:Collections

            # Repaint the inline WQL Editor tree from the freshly-loaded state.
            Update-WqlTreeFromState -Needle ([string]$txtWqlTreeFilter.Text)
            # Re-apply the previously-selected collection's rule list, if any.
            if ($script:WqlSelectedCollection) {
                $reselected = $script:Collections | Where-Object { $_.CollectionID -eq $script:WqlSelectedCollection.CollectionID } | Select-Object -First 1
                if ($reselected) { Apply-WqlCollectionSelection -Collection $reselected }
                else { Apply-WqlCollectionSelection -Collection $null }
            }

            Update-Filter
            Update-StatusBarSummary
            Sync-FooterSite

            $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
            $btnRefresh.IsEnabled = $true

            Add-LogLine ('Loaded {0} collections. Loading the rules of each collection in the background.' -f @($script:RawCollections).Count)
            Start-RulesLoad
        }
    })
    $script:BgTimer.Start()
}

# The time limit for the collection list. The preferences file holds LoadTimeoutSeconds (1 or more); the default is 180 seconds.
function Get-LoadTimeoutSeconds {
    $value = 0
    try { $value = [int]$global:Prefs['LoadTimeoutSeconds'] } catch { $value = 0 }
    if ($value -lt 1) { $value = 180 }
    return $value
}

# The rules of each collection (direct, query, include, exclude) cost one provider round trip per collection. They are read after the
# list is on screen, one collection at a time, in a runspace of their own: the window stays free, the shared runspace is not
# held, and the counts fill in as they arrive. A new refresh, or closing the window, stops the pass.
function Start-RulesLoad {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Starts a read-only background pass.')]
    param()
    Stop-RulesLoad
    $ids = @($script:RawCollections | ForEach-Object { [string]$_.CollectionID })
    if ($ids.Count -eq 0) { return }
    # Four workers read the rules in parallel, each in a runspace of its own and each every fourth collection. The provider answers
    # the reads side by side, so the pass takes about a quarter of the time.
    $workers = 4
    $script:RulesState = [hashtable]::Synchronized(@{ Total = $ids.Count; DoneN = [int[]]::new($workers); FailedN = [int[]]::new($workers); FinishedN = [int[]]::new($workers); FirstError = ''; Workers = $workers; Cancel = $false; Index = $script:CollectionRulesIndex })
    $script:RulesRunspaces = @()
    $script:RulesPowerShells = @()
    # Each worker writes only its own slot of the counter arrays, so that no update is lost.
    $worker = {
        param($SiteCode, $SMSProvider, $State, $Ids, $W)
        try {
            [void](Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider)
            foreach ($id in $Ids) {
                if ($State['Cancel']) { break }
                # Invoke-SuiteCMRead tries a transient fault again (2 s and 6 s later) and logs each attempt.
                try { $State.Index[$id] = Invoke-SuiteCMRead -Description ('Rules of ' + $id) -ScriptBlock { Get-CollectionRuleSet -CollectionId $id }.GetNewClosure() }
                catch {
                    $State.FailedN[$W] = [int]$State.FailedN[$W] + 1
                    if (-not $State.FirstError) { $State.FirstError = ('{0}: {1}' -f $id, $_.Exception.Message) }
                    if ([int]$State.FailedN[$W] -le 3) { try { Write-Log ('Rules of {0}: {1}' -f $id, $_.Exception.Message) } catch { $null = $_ } }
                }
                $State.DoneN[$W] = [int]$State.DoneN[$W] + 1
            }
        }
        catch { $State.FailedN[$W] = [int]$State.FailedN[$W] + @($Ids).Count; $State.DoneN[$W] = [int]$State.DoneN[$W] + @($Ids).Count; try { Write-Log ('Rules load failed: {0}' -f $_.Exception.Message) } catch { $null = $_ } }
        finally { $State.FinishedN[$W] = 1 }
    }
    for ($w = 0; $w -lt $workers; $w++) {
        $mine = @(for ($i = $w; $i -lt $ids.Count; $i += $workers) { $ids[$i] })
        $rs = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript($worker).AddArgument([string]$global:Prefs.SiteCode).AddArgument([string]$global:Prefs.SMSProvider).AddArgument($script:RulesState).AddArgument($mine).AddArgument($w)
        [void]$ps.BeginInvoke()
        $script:RulesRunspaces += $rs
        $script:RulesPowerShells += $ps
    }

    $btnCancelRules.Visibility = [System.Windows.Visibility]::Visible
    $script:RulesTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:RulesTimer.Interval = [TimeSpan]::FromSeconds(1)
    $script:RulesTimer.Add_Tick({
        $rs = $script:RulesState
        if (-not $rs) { return }
        $allFinished = (@($rs.FinishedN | Where-Object { $_ -eq 1 }).Count -ge [int]$rs.Workers)
        $doneNow = [int](($rs.DoneN | Measure-Object -Sum).Sum)
        # The grid is refreshed every 5 seconds at most: a refresh of 2,000 rows costs the window time.
        if ($allFinished -or -not $script:LastCountApply -or ((Get-Date) - $script:LastCountApply).TotalSeconds -ge 5) {
            $script:LastCountApply = Get-Date
            Update-RuleCountsFromIndex
        }
        if ($allFinished) {
            $failed = [int](($rs.FailedN | Measure-Object -Sum).Sum)
            $total = [int]$rs.Total
            $done = $doneNow
            $firstError = [string]$rs.FirstError
            Stop-RulesLoad
            Update-RuleCountsFromIndex -Final
            if ($failed -gt 0) { Add-LogLine ('Rules loaded for {0} of {1} collections; {2} could not be read. First error: {3}' -f ($done - $failed), $total, $failed, $firstError) }
            else { Add-LogLine ('Rules loaded for {0} of {1} collections.' -f $done, $total) }
            Update-StatusBarSummary
        }
        else {
            Set-StatusText ('Loaded {0} collections. Loading rules: {1} of {2}.' -f $rs.Total, $doneNow, $rs.Total)
        }
    })
    $script:RulesTimer.Start()
}

function Stop-RulesLoad {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Stops ephemeral background work only.')]
    param()
    if ($script:RulesTimer) { try { $script:RulesTimer.Stop() } catch { $null = $_ }; $script:RulesTimer = $null }
    if ($script:RulesState) { $script:RulesState['Cancel'] = $true }
    foreach ($ps in @($script:RulesPowerShells)) { try { [void]$ps.BeginStop($null, $null) } catch { $null = $_ } }
    foreach ($rs in @($script:RulesRunspaces)) { try { Close-SuiteBgRunspace -Runspace $rs } catch { $null = $_ } }
    $script:RulesPowerShells = @()
    $script:RulesRunspaces = @()
    $script:RulesState = $null
    $btnCancelRules.Visibility = [System.Windows.Visibility]::Collapsed
}

# The Cancel button next to Refresh stops the rules pass. The list and the rules read so far stay.
function Invoke-CancelRules {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Stops ephemeral background work only.')]
    param()
    $rs = $script:RulesState
    if (-not $rs) { $btnCancelRules.Visibility = [System.Windows.Visibility]::Collapsed; return }
    $done = [int](($rs.DoneN | Measure-Object -Sum).Sum)
    $total = [int]$rs.Total
    Stop-RulesLoad
    Update-RuleCountsFromIndex -Final
    Add-LogLine ('Cancelled: rules read for {0} of {1} collections. The list stays; select Refresh to read the rest.' -f $done, $total)
    Set-StatusText ('Cancelled. Rules read for {0} of {1} collections.' -f $done, $total)
}
$btnCancelRules.Add_Click({ Invoke-CancelRules })

# Copies the rule counts that the rules pass has read so far into the grid rows, and shows the rules of the selected collection when they arrive.
function Update-RuleCountsFromIndex {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Updates in-window row values only.')]
    param([switch]$Final)

    $changed = $false
    foreach ($row in @($script:Collections)) {
        if ($null -ne $row.DirectCount) { continue }
        $idx = $script:CollectionRulesIndex[[string]$row.CollectionID]
        if (-not $idx) { continue }
        $row.DirectCount = @($idx.Direct).Count
        $row.QueryCount  = @($idx.Query).Count
        $changed = $true
    }
    if (-not $changed) { return }
    try { $gridCollections.Items.Refresh() } catch { $null = $_ }
    $selected = $gridCollections.SelectedItem
    if ($selected -and -not $gridQueryRules.ItemsSource) {
        $idx = $script:CollectionRulesIndex[[string]$selected.CollectionID]
        if ($idx) {
            $gridQueryRules.ItemsSource   = $idx.Query
            $gridIncludeRules.ItemsSource = $idx.Include
            $gridExcludeRules.ItemsSource = $idx.Exclude
        }
    }
    if ($script:WqlSelectedCollection -and @($lstWqlRules.ItemsSource).Count -eq 0) { Apply-WqlCollectionSelection -Collection $script:WqlSelectedCollection }
    if ($Final) { Update-Filter }
}

function Invoke-LoadTemplates {
    Add-LogLine 'Loading templates from disk...'
    try {
        $opPath = Join-Path $PSScriptRoot 'Templates\operational-collections.json'
        $paPath = Join-Path $PSScriptRoot 'Templates\parameterized-templates.json'
        $script:OperationalTemplates = @(Get-OperationalTemplates  -TemplatesPath $opPath)
        $script:ParameterizedTemplates = @(Get-ParameterizedTemplates -TemplatesPath $paPath | ForEach-Object {
            $_ | Add-Member -MemberType NoteProperty -Name 'ParameterCount' -Value (@($_.Parameters).Count) -Force -PassThru
        })
        Add-LogLine ('Loaded {0} operational + {1} parameterized templates.' -f @($script:OperationalTemplates).Count, @($script:ParameterizedTemplates).Count)
        $gridOperationalTemplates.ItemsSource    = $script:OperationalTemplates
        $gridParameterizedTemplates.ItemsSource  = $script:ParameterizedTemplates
        Update-StatusBarSummary
    } catch {
        Write-Log ('Template load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Template load failed. See the log file.'
    }
}

# =============================================================================
# Catalog (CI / CB) view.
# =============================================================================
function Add-CatalogDisplayFields {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Attaches grid-display NoteProperties to an in-memory object.')]
    param($Entry)
    $glyph  = if ($Entry.IsValid) { '' } else { [string][char]0x26A0 }   # warn glyph for schema issues
    $reboot = if ($Entry.RebootRequired) { 'Yes' } else { 'No' }
    $Entry | Add-Member -NotePropertyName 'StatusGlyph'   -NotePropertyValue $glyph  -Force
    $Entry | Add-Member -NotePropertyName 'CveCount'      -NotePropertyValue (@($Entry.Cves).Count) -Force
    $Entry | Add-Member -NotePropertyName 'RebootDisplay' -NotePropertyValue $reboot -Force
    return $Entry
}

function Set-CatalogComboItems {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Sets ItemsSource / selection on an in-window combo only.')]
    param($Combo, $Items)
    $prev = [string]$Combo.SelectedItem
    $Combo.ItemsSource = $Items
    if ($prev -and ($Items -contains $prev)) { $Combo.SelectedItem = $prev }
    else { $Combo.SelectedIndex = 0 }
}

function Update-CatalogFacets {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Repopulates in-window facet combos only.')]
    param()
    $subs  = @('All') + @($script:CatalogIndex | ForEach-Object { $_.Subcategory } | Where-Object { $_ } | Sort-Object -Unique)
    $sevs  = @('All') + @($script:CatalogIndex | ForEach-Object { $_.Severity }    | Where-Object { $_ } | Sort-Object -Unique)
    $stats = @('All') + @($script:CatalogIndex | ForEach-Object { $_.Status }      | Where-Object { $_ } | Sort-Object -Unique)
    $oses  = @('All') + @($script:CatalogIndex | ForEach-Object { @($_.OsScope.Client) + @($_.OsScope.Server) } | Where-Object { $_ } | Sort-Object -Unique)
    $global:CatalogFilterSuppress = $true
    try {
        Set-CatalogComboItems -Combo $cboCatSubcategory -Items $subs
        Set-CatalogComboItems -Combo $cboCatSeverity    -Items $sevs
        Set-CatalogComboItems -Combo $cboCatStatus      -Items $stats
        Set-CatalogComboItems -Combo $cboCatOsScope     -Items $oses
    } finally {
        $global:CatalogFilterSuppress = $false
    }
}

function Format-CatalogDetail {
    param($Entry)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add([string]$Entry.DisplayName)
    $lines.Add(('Id:          {0}' -f $Entry.Id))
    if ($Entry.Metadata) { $lines.Add(('Version:     {0}' -f $Entry.Metadata.Version)) }
    $lines.Add(('Subcategory: {0}' -f $Entry.Subcategory))
    $lines.Add(('Mechanism:   {0}' -f $Entry.Mechanism))
    $lines.Add(('Status:      {0}' -f $Entry.Status))
    $lines.Add(('Severity:    {0}' -f $Entry.Severity))
    $lines.Add(('Reboot:      {0}' -f $Entry.RebootDisplay))
    $lines.Add('')

    if (-not $Entry.IsValid) {
        $lines.Add('** SCHEMA ISSUES **')
        foreach ($e in @($Entry.ValidationErrors)) { $lines.Add(('  - {0}' -f $e)) }
        $lines.Add('')
    }

    if ($Entry.Metadata) {
        $lines.Add('Description:')
        $lines.Add(('  {0}' -f $Entry.Metadata.Description))
        $lines.Add('')

        if ($Entry.OsScope) {
            $lines.Add(('OS Scope (Client): {0}' -f ((@($Entry.OsScope.Client)) -join ', ')))
            $lines.Add(('OS Scope (Server): {0}' -f ((@($Entry.OsScope.Server)) -join ', ')))
            $lines.Add('')
        }

        if (@($Entry.Cves).Count)           { $lines.Add(('CVEs: {0}' -f (@($Entry.Cves) -join ', '))) }
        if (@($Entry.TenablePlugins).Count) { $lines.Add(('Tenable Plugins: {0}' -f (@($Entry.TenablePlugins) -join ', '))) }
        if (@($Entry.KbReferences).Count)   { $lines.Add(('KB References: {0}' -f (@($Entry.KbReferences) -join ', '))) }
        if (@($Entry.Cves).Count -or @($Entry.TenablePlugins).Count -or @($Entry.KbReferences).Count) { $lines.Add('') }

        $lines.Add('Registry Surface:')
        foreach ($r in @($Entry.RegistrySurface)) {
            $lines.Add(('  {0}\{1}' -f $r.Hive, $r.KeyPath))
            $lines.Add(('    Values: {0}' -f ((@($r.Values)) -join ', ')))
        }
        $lines.Add('')

        if ($Entry.Builder) {
            $lines.Add(('Builder: {0}' -f $Entry.Builder.ScriptPath))
            foreach ($p in @($Entry.Builder.Parameters)) {
                $req = if ($p.Required) { 'required' } else { 'optional' }
                $def = if ($null -ne $p.Default) { (' default={0}' -f $p.Default) } else { '' }
                $lines.Add(('  - {0} [{1}, {2}{3}]' -f $p.Name, $p.Type, $req, $def))
                if ($p.Description) { $lines.Add(('      {0}' -f $p.Description)) }
            }
            $lines.Add('')
        }

        $dep = @($Entry.DependsOn)
        if ($dep.Count) {
            $lines.Add('Depends On:')
            foreach ($d in $dep) {
                $cb = if ($d.CreatedBy) { (' (creator: {0})' -f $d.CreatedBy) } else { '' }
                $lines.Add(('  - {0}: {1}{2}' -f $d.Type, $d.Name, $cb))
            }
            $lines.Add('')
        }

        if ($Entry.Produces) {
            $lines.Add('Produces:')
            $lines.Add(('  Configuration Items:     {0}' -f ((@($Entry.Produces.ConfigurationItems)) -join '; ')))
            $lines.Add(('  Configuration Baselines: {0}' -f ((@($Entry.Produces.ConfigurationBaselines)) -join '; ')))
        }
    }

    return ($lines -join [Environment]::NewLine)
}

function Invoke-LoadCatalog {
    $path = Get-CmCatalogRoot
    if (-not $path) {
        Add-LogLine 'Catalog: set a Catalog Path in Options first (the bundled catalog is .\Catalog).'
        Set-StatusText 'Open Options and set the Catalog Path (the bundled catalog ships under .\Catalog).'
        $script:CatalogIndex = @()
        $gridCatalog.ItemsSource = $null
        return
    }
    if (-not (Test-Path -LiteralPath $path)) {
        Add-LogLine ('Catalog path not found: {0}' -f $path)
        Set-StatusText 'Catalog path not found. Check the Catalog Path in Options.'
        $script:CatalogIndex = @()
        $gridCatalog.ItemsSource = $null
        return
    }

    Add-LogLine ('Loading catalog from {0}...' -f $path)
    try {
        $raw = @(Get-CatalogIndex -CatalogPath $path)
        $script:CatalogIndex = @($raw | ForEach-Object { Add-CatalogDisplayFields -Entry $_ })
        $invalid = @($script:CatalogIndex | Where-Object { -not $_.IsValid }).Count
        $suffix  = if ($invalid -gt 0) { (' ({0} with schema issues)' -f $invalid) } else { '' }
        Add-LogLine ('Loaded {0} catalog entries{1}.' -f $script:CatalogIndex.Count, $suffix)
        Update-CatalogFacets
        Update-Filter
        Update-StatusBarSummary
    } catch {
        Write-Log ('Catalog load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Catalog load failed. See the log file.'
        Set-StatusText 'Catalog load failed. See log output.'
    }
}

# Catalog grid -> detail pane
$gridCatalog.Add_SelectionChanged({
    $row = $gridCatalog.SelectedItem
    if (-not $row) {
        $txtCatSelected.Text = 'Select a catalog entry to see its metadata.'
        $txtCatDetail.Text   = 'Select a catalog entry to see its full metadata.'
        $btnCatDeploy.IsEnabled = $false
        return
    }
    $ver = if ($row.Metadata) { [string]$row.Metadata.Version } else { '?' }
    $txtCatSelected.Text = ('{0}  ({1}@{2})' -f $row.DisplayName, $row.Id, $ver)
    $txtCatDetail.Text   = Format-CatalogDetail -Entry $row
    # Only schema-valid entries can be deployed.
    $btnCatDeploy.IsEnabled = [bool]$row.IsValid
})

# Facet filter controls -> recompute (guarded so combo init during load is cheap)
# During-init guard: setting ItemsSource/SelectedIndex/.Text fires these handlers
# while the facets are being (re)populated. $global:CatalogFilterSuppress is raised
# around that programmatic mutation so the filter recomputes once, explicitly.
$cboCatSubcategory.Add_SelectionChanged({ if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$cboCatSeverity.Add_SelectionChanged({    if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$cboCatStatus.Add_SelectionChanged({      if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$cboCatOsScope.Add_SelectionChanged({     if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$txtCatCve.Add_TextChanged({              if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$txtCatTenable.Add_TextChanged({          if (-not $global:CatalogFilterSuppress -and $script:ActiveView -eq 'Catalog') { Update-Filter } })
$btnCatClearFilters.Add_Click({
    $global:CatalogFilterSuppress = $true
    try {
        if ($cboCatSubcategory.Items.Count) { $cboCatSubcategory.SelectedIndex = 0 }
        if ($cboCatSeverity.Items.Count)    { $cboCatSeverity.SelectedIndex = 0 }
        if ($cboCatStatus.Items.Count)      { $cboCatStatus.SelectedIndex = 0 }
        if ($cboCatOsScope.Items.Count)     { $cboCatOsScope.SelectedIndex = 0 }
        $txtCatCve.Text = ''
        $txtCatTenable.Text = ''
    } finally {
        $global:CatalogFilterSuppress = $false
    }
    Update-Filter
})

# =============================================================================
# Catalog deploy (A.2): form from Builder.Parameters -> confirm -> bg build + tag.
# =============================================================================
$script:DialogButtonStyleXaml = @'
            <!-- The two dialog button styles, defined once for every dialog. The primary style is DialogAccentButton: white text on the accent blue. The one secondary style is DialogButton: a gray fill, the theme text color and a visible border. Cancel and Browse use it. -->
            <Style x:Key="DialogButton" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Gray10}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
            </Style>
            <Style x:Key="DialogAccentButton" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square.Accent}">
                <Setter Property="Template" Value="{DynamicResource SuiteAccentButtonTemplate}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
            </Style>
'@

function Show-CatalogDeployDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param([Parameter(Mandatory)]$Entry)

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Deploy"
    Width="660" Height="640" MinWidth="560" MinHeight="500"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="16,12,16,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0">
            <TextBlock x:Name="txtDeployTitle" FontSize="16" FontWeight="SemiBold"/>
            <TextBlock x:Name="txtDeploySub" FontSize="11" Margin="0,2,0,8"
                       Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
        </StackPanel>

        <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
            <StackPanel>
                <TextBlock Text="Parameters" FontSize="11" FontWeight="SemiBold" Margin="0,8,0,4"/>
                <StackPanel x:Name="panelForm"/>
                <TextBlock Text="Dependencies (Verified at Deploy)" FontSize="11" FontWeight="SemiBold" Margin="0,14,0,4"/>
                <StackPanel x:Name="panelDeps"/>
                <TextBlock Text="Will Create" FontSize="11" FontWeight="SemiBold" Margin="0,14,0,4"/>
                <TextBlock x:Name="txtProduces" FontSize="12" TextWrapping="Wrap"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>
        </ScrollViewer>

        <Border Grid.Row="2" Padding="0,12,0,0">
            <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                    <Button x:Name="btnDeploy" ToolTip="Deploy the catalog entry to the site with the values above."       Content="Deploy" Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
                    <Button x:Name="btnDeployCancel" ToolTip="Close the dialog and deploy nothing." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
                </StackPanel>
                <TextBlock x:Name="txtDeployErr" FontSize="11" TextWrapping="Wrap" VerticalAlignment="Center"
                           Visibility="Collapsed"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </DockPanel>
        </Border>
    </Grid>
</Controls:MetroWindow>
'@

    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg

    Set-DialogTheme -Dialog $dlg

    $txtDeployTitle = $dlg.FindName('txtDeployTitle')
    $txtDeploySub   = $dlg.FindName('txtDeploySub')
    $panelForm      = $dlg.FindName('panelForm')
    $panelDeps      = $dlg.FindName('panelDeps')
    $txtProduces    = $dlg.FindName('txtProduces')
    $txtDeployErr   = $dlg.FindName('txtDeployErr')
    $btnDeploy      = $dlg.FindName('btnDeploy')
    $btnDeployCancel= $dlg.FindName('btnDeployCancel')

    $ver = if ($Entry.Metadata) { [string]$Entry.Metadata.Version } else { '?' }
    $txtDeployTitle.Text = [string]$Entry.DisplayName
    $txtDeploySub.Text   = ('{0}@{1}  -  {2}  -  {3}' -f $Entry.Id, $ver, $Entry.Subcategory, $Entry.Severity)
    $txtProduces.Text    = ("Configuration Items:     {0}`r`nConfiguration Baselines: {1}" -f `
        ((@($Entry.Produces.ConfigurationItems)) -join ', '), ((@($Entry.Produces.ConfigurationBaselines)) -join ', '))

    # Build one input row per builder parameter; track controls for read-back.
    $formControls = @{}
    foreach ($p in @($Entry.Builder.Parameters)) {
        $pname = [string]$p.Name
        if (-not $pname) { continue }
        $row = New-Object System.Windows.Controls.DockPanel
        $row.Margin = [System.Windows.Thickness]::new(0, 3, 0, 3)
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = $pname + $(if ($p.Required) { ' *' } else { '' })
        $lbl.Width = 170
        $lbl.FontSize = 12
        $lbl.VerticalAlignment = 'Center'
        [System.Windows.Controls.DockPanel]::SetDock($lbl, 'Left')
        [void]$row.Children.Add($lbl)

        if ([string]$p.Type -eq 'Switch') {
            $ctl = New-Object System.Windows.Controls.CheckBox
            # Detect is the default mode: a catalog entry cannot start a deploy in the remediating mode (the user clears the box).
            $ctl.IsChecked = if ($pname -eq 'DetectOnly') { $true } else { [bool]$p.Default }
            $ctl.VerticalAlignment = 'Center'
        } else {
            $ctl = New-Object System.Windows.Controls.TextBox
            $ctl.FontSize = 12
            $ctl.Height = 28
            $ctl.VerticalContentAlignment = 'Center'
            $ctl.Padding = [System.Windows.Thickness]::new(6, 0, 6, 0)
            $prefill = switch ($pname) {
                'SiteCode'   { [string]$global:Prefs.SiteCode }
                'SiteServer' { [string]$global:Prefs.SMSProvider }
                default      { if ($null -ne $p.Default) { [string]$p.Default } else { '' } }
            }
            $ctl.Text = $prefill
        }
        $ctl.ToolTip = 'The value of this parameter of the catalog entry.'
        if ($p.Description) { $ctl.ToolTip = [string]$p.Description }
        if ($pname -in 'SiteCode', 'SiteServer') {
            # The dependency check and the baseline tag use the connection of the window, so the builder writes to the site of Options.
            $ctl.IsReadOnly = $true
            $ctl.ToolTip = 'Change this value in Options.'
        }
        [void]$row.Children.Add($ctl)
        [void]$panelForm.Children.Add($row)
        $formControls[$pname] = $ctl
    }

    # Dependency rows: name/type + a Create button when a creator script is present on disk.
    $deps = @($Entry.DependsOn)
    if (-not $deps.Count) {
        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = 'None.'; $t.FontSize = 12
        [void]$panelDeps.Children.Add($t)
    } else {
        foreach ($d in $deps) {
            $rp = New-Object System.Windows.Controls.DockPanel
            $rp.Margin = [System.Windows.Thickness]::new(0, 2, 0, 2)
            $canCreate = $false
            $notAllowed = $false
            if ($d.CreatedBy) {
                $cr = Resolve-CatalogScriptPath -BasePath $Entry.EntryPath -RelativePath ([string]$d.CreatedBy) -ToolRoot $PSScriptRoot
                if ($cr.IsContained) { $canCreate = Test-Path -LiteralPath $cr.Path } else { $notAllowed = $true }
            }
            if ($canCreate) {
                $btnC = New-Object System.Windows.Controls.Button
                $btnC.ToolTip = 'Run the creator script of the catalog entry for this missing dependency.'
                $btnC.Content = 'Create'
                # Code-built buttons need style + casing set explicitly (wiring-gotchas section 3),
                # else they render default-styled / UPPER-CASED.
                [MahApps.Metro.Controls.ControlsHelper]::SetContentCharacterCasing($btnC, [System.Windows.Controls.CharacterCasing]::Normal)
                $btnC.SetResourceReference([System.Windows.FrameworkElement]::StyleProperty, 'DialogButton')
                $btnC.Height = 28; $btnC.MinWidth = 80
                $btnC.Margin = [System.Windows.Thickness]::new(8, 0, 0, 0)
                $btnC.Tag = @{ Dep = $d; EntryPath = $Entry.EntryPath }
                $btnC.Add_Click({ $i = $this.Tag; Invoke-CreateDependency -Dependency $i.Dep -EntryPath $i.EntryPath })
                [System.Windows.Controls.DockPanel]::SetDock($btnC, 'Right')
                [void]$rp.Children.Add($btnC)
            }
            $tl = New-Object System.Windows.Controls.TextBlock
            $note = if ($canCreate) { ' (creator available)' } elseif ($notAllowed) { ' (creator not allowed)' } elseif ($d.CreatedBy) { ' (creator missing)' } else { '' }
            $tl.Text = ('{0}: {1}{2}' -f $d.Type, $d.Name, $note)
            $tl.FontSize = 12; $tl.VerticalAlignment = 'Center'; $tl.TextTrimming = 'CharacterEllipsis'
            [void]$rp.Children.Add($tl)
            [void]$panelDeps.Children.Add($rp)
        }
    }

    $global:__ccmDeployValues = $null
    $btnDeploy.Add_Click({
        $vals = @{}
        foreach ($n in $formControls.Keys) {
            $c = $formControls[$n]
            if ($c -is [System.Windows.Controls.CheckBox]) { $vals[$n] = [bool]$c.IsChecked }
            else { $vals[$n] = ([string]$c.Text).Trim() }
        }
        $missing = @()
        foreach ($p in @($Entry.Builder.Parameters)) {
            if ($p.Required -and ([string]$p.Type -ne 'Switch') -and -not [string]$vals[[string]$p.Name]) {
                $missing += [string]$p.Name
            }
        }
        if ($missing.Count) {
            $txtDeployErr.Text = ('Required: {0}' -f ($missing -join ', '))
            $txtDeployErr.Visibility = [System.Windows.Visibility]::Visible
            return
        }
        $global:__ccmDeployValues = $vals
        $dlg.DialogResult = $true
        $dlg.Close()
    })
    $btnDeployCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    if ([bool]$dlg.ShowDialog()) { return $global:__ccmDeployValues } else { return $null }
}

function Get-CreateDependencyMessage {
    # The question before a creator script runs. It names the script, what vouches for it, and the site that it writes to.
    param([Parameter(Mandatory)]$Dependency, [Parameter(Mandatory)]$Check, [string]$SiteCode, [string]$SMSProvider)
    $vouch = if ($Check.Method -eq 'Signature') { 'Signed by {0}' -f $Check.Detail } else { 'Pinned hash {0}' -f ([string]$Check.Detail).Substring(0, [Math]::Min(16, ([string]$Check.Detail).Length)) }
    return ("Run the creator script for the dependency '{0}'?`r`n`r`nScript: {1}`r`nChecked: {2}`r`nSite: {3} on {4}`r`n`r`nThe script runs with your rights and creates the collection on the site." -f `
        $Dependency.Name, $Check.Path, $vouch, $SiteCode, $SMSProvider)
}

function Invoke-CreateDependency {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a one-shot dependency-builder run to the bg runspace.')]
    param($Dependency, [Parameter(Mandatory)][string]$EntryPath)

    $check = Get-CatalogCreatorCheck -Dependency $Dependency -EntryPath $EntryPath -ToolRoot $PSScriptRoot
    if (-not $check.Allowed) {
        Add-LogLine ('Create dependency: {0}' -f $check.Refusal)
        Set-StatusText 'Create refused. See the log.'
        return
    }
    if (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        Add-LogLine 'Create dependency: set Site Code and SMS Provider in Options first.'
        return
    }
    $creator = $check.Path
    if (-not (Show-ConfirmDialog -Title 'Confirm Create' -Message (Get-CreateDependencyMessage -Dependency $Dependency -Check $check -SiteCode ([string]$global:Prefs.SiteCode) -SMSProvider ([string]$global:Prefs.SMSProvider)) -Owner $window)) { return }

    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    Add-LogLine ('Creating dependency ''{0}'' with {1} on {2}...' -f $Dependency.Name, (Split-Path -Leaf $creator), $global:Prefs.SMSProvider)
    Set-StatusText ('Creating dependency {0}...' -f $Dependency.Name)

    $state = [hashtable]::Synchronized(@{ Done = $false; Output = @(); ExitCode = $null; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($Dependency, $EntryPath, $ToolRoot, $SiteCode, $SiteServer, $State)
        try {
            $run = Invoke-CatalogCreator -Dependency $Dependency -EntryPath $EntryPath -ToolRoot $ToolRoot -SiteCode $SiteCode -SiteServer $SiteServer
            $State.Output = @($run.Output)
            $State.ExitCode = [int]$run.ExitCode
        } catch { Write-Log ('Create dependency failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($Dependency).AddArgument($EntryPath).AddArgument([string]$PSScriptRoot).AddArgument([string]$global:Prefs.SiteCode).AddArgument([string]$global:Prefs.SMSProvider).AddArgument($state)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $state; name = $Dependency.Name }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        foreach ($line in @($i.state.Output)) { Add-LogLine $line }
        if ($i.state.ErrorMsg) { Add-LogLine ('Create dependency failed. {0}' -f $i.state.ErrorMsg) }
        else { Add-LogLine ('Dependency creator finished (exit {0}) for {1}. Re-open Deploy to verify.' -f $i.state.ExitCode, $i.name) }
        Set-StatusText 'Ready.'
    })
    $timer.Start()
}

function Get-CatalogDeployRefusal {
    # The dependency check and the baseline tag use the connection of the window, which is the site of Options. A builder
    # that writes to another server leaves baselines that this window neither checked nor tagged.
    param([Parameter(Mandatory)][hashtable]$Values, [string]$SiteCode, [string]$SMSProvider)
    foreach ($pair in @(@{ Name = 'SiteCode'; Option = $SiteCode }, @{ Name = 'SiteServer'; Option = $SMSProvider })) {
        $value = ([string]$Values[$pair.Name]).Trim()
        if ($Values.ContainsKey($pair.Name) -and $value -ne $pair.Option.Trim()) {
            return ('Deploy refused: {0} is ''{1}'' and Options has ''{2}''. Nothing was changed.' -f $pair.Name, $value, $pair.Option.Trim())
        }
    }
    return ''
}

function Invoke-CatalogDeploy {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the build + tag to the bg runspace; confirmed upstream.')]
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][hashtable]$Values)

    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Deploy: select Refresh first to connect (needed for dependency checks and baseline tagging).'
        Set-StatusText 'Deploy needs a site connection -- Refresh first.'
        return
    }

    $refusal = Get-CatalogDeployRefusal -Values $Values -SiteCode ([string]$global:Prefs.SiteCode) -SMSProvider ([string]$global:Prefs.SMSProvider)
    if ($refusal) {
        Add-LogLine $refusal
        Set-StatusText 'Deploy refused. See the log.'
        return
    }

    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $btnCatDeploy.IsEnabled = $false
    $ver = if ($Entry.Metadata) { [string]$Entry.Metadata.Version } else { '?' }
    Add-LogLine ('Deploying {0} ({1}@{2})...' -f $Entry.DisplayName, $Entry.Id, $ver)
    Set-StatusText ('Deploying {0}...' -f $Entry.Id)

    $state = [hashtable]::Synchronized(@{ Done = $false; Output = @(); ExitCode = $null; Success = $false; Tags = @(); Missing = @(); Conflicts = @(); ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($Entry, $Values, $State)
        try {
            $missing = @()
            foreach ($d in @($Entry.DependsOn)) {
                $r = Test-CatalogDependency -Dependency $d -EntryPath $Entry.EntryPath
                if (-not $r.Exists) { $missing += $r }
            }
            if ($missing.Count) { $State.Missing = @($missing); return }

            # A builder creates its items without a check for the name: stop when an item of this entry already exists.
            $conflicts = @(Test-CatalogProduceConflict -Entry $Entry)
            if ($conflicts.Count) { $State.Conflicts = $conflicts; return }

            $build = Invoke-CatalogBuilder -Entry $Entry -Values $Values
            $State.Output   = @($build.Output)
            $State.ExitCode = $build.ExitCode
            $State.Success  = $build.Success

            if ($build.Success -and $Entry.Produces) {
                foreach ($cb in @($Entry.Produces.ConfigurationBaselines)) {
                    $ok = Set-BaselineDriftTag -BaselineName $cb -Id $Entry.Id -Version $Entry.Metadata.Version
                    $State.Tags += [pscustomobject]@{ Baseline = $cb; Tagged = $ok }
                }
            }
        } catch { Write-Log ('Deploy failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($Entry).AddArgument($Values).AddArgument($state)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $state; entry = $Entry }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        $st = $i.state
        if ($st.ErrorMsg) {
            Add-LogLine ('Deploy failed. {0}' -f $st.ErrorMsg)
            Set-StatusText 'Deploy failed. See log.'
        } elseif (@($st.Missing).Count) {
            Add-LogLine ('Deploy blocked: {0} dependency/dependencies missing:' -f @($st.Missing).Count)
            foreach ($m in @($st.Missing)) {
                $hint = if ($m.CanCreate) { ' (use Create in the Deploy dialog)' } else { '' }
                Add-LogLine ('  - {0} [{1}]{2}' -f $m.Name, $m.Type, $hint)
            }
            Set-StatusText 'Deploy blocked: missing dependencies.'
        } elseif (@($st.Conflicts).Count) {
            Add-LogLine ('Deploy blocked: {0} already exist(s) on the site:' -f @($st.Conflicts).Count)
            foreach ($c in @($st.Conflicts)) { Add-LogLine ('  - {0}' -f $c) }
            Add-LogLine 'Nothing was changed. Remove the items or use the Live CI/CB view for the existing baseline.'
            Set-StatusText 'Deploy blocked: the items exist.'
        } else {
            foreach ($line in @($st.Output)) { Add-LogLine $line }
            if ($st.Success) {
                foreach ($t in @($st.Tags)) {
                    Add-LogLine ('  tag {0}: {1}' -f $t.Baseline, $(if ($t.Tagged) { 'set' } else { 'FAILED' }))
                }
                Add-LogLine ('Deploy complete: {0}.' -f $i.entry.Id)
                Set-StatusText 'Deploy complete.'
            } else {
                Add-LogLine ('Deploy: builder exited {0}; no tags applied.' -f $st.ExitCode)
                Set-StatusText 'Deploy: builder reported failure.'
            }
        }
        $sel = $gridCatalog.SelectedItem
        $btnCatDeploy.IsEnabled = [bool]($sel -and $sel.IsValid)
    })
    $timer.Start()
}

function Get-CatalogDeployMessage {
    # The question before a deploy. It names the site and the SMS Provider that the builder writes to. With -Target (the
    # collections read from the site) it also shows the id and the member count of each target. With -Check (the result of
    # Test-CatalogScriptAllowed) it names the builder script and what vouches for it.
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][hashtable]$Values, [object[]]$Target, $Check)
    $mode = if ([bool]$Values['DetectOnly']) { 'Detect only (no remediation)' } else { 'Detect + Remediate (changes the settings on every member)' }
    $targets = @()
    if ($PSBoundParameters.ContainsKey('Target')) {
        foreach ($t in @($Target)) {
            if ($t.Found) { $targets += ('{0} ({1}, {2} members)' -f $t.Name, $t.CollectionID, $t.MemberCount) } else { $targets += [string]$t.Name }
        }
    } else {
        foreach ($k in $Values.Keys) { if ($k -match 'Collection' -and [string]$Values[$k]) { $targets += [string]$Values[$k] } }
    }
    $cis = (@($Entry.Produces.ConfigurationItems) -join "`r`n  ")
    $cbs = (@($Entry.Produces.ConfigurationBaselines) -join "`r`n  ")
    $msg = ("Deploy '{0}' to site {5} on {6}?`r`n`r`nConfiguration Items:`r`n  {1}`r`n`r`nConfiguration Baselines:`r`n  {2}`r`n`r`nMode: {3}`r`nTarget collection(s): {4}" -f `
        $Entry.DisplayName, $cis, $cbs, $mode, $(if ($targets.Count) { $targets -join ', ' } else { '(none specified)' }), [string]$Values['SiteCode'], [string]$Values['SiteServer'])
    if ($Check) {
        $vouch = if ($Check.Method -eq 'Signature') { 'Signed by {0}' -f $Check.Detail } else { 'Pinned hash {0}' -f ([string]$Check.Detail).Substring(0, [Math]::Min(16, ([string]$Check.Detail).Length)) }
        $msg += ("`r`n`r`nBuilder script: {0}`r`nChecked: {1}" -f $Check.Path, $vouch)
    }
    return $msg
}

function Get-CatalogDeployTarget {
    # The collections that a deploy targets, read from the site (id and member count). Throws when the read fails.
    param([Parameter(Mandatory)][hashtable]$Values)
    $names = @(Get-CatalogDeployTargetName -Values $Values)
    if (-not $names.Count) { return @() }
    $found = Invoke-SiteAction -ReadOnly -Title 'Check Collection' -Message 'Reading the target collection from the site...' -ArgumentList ($names -join [string][char]31) -ScriptBlock {
        param($State, $NameText)
        $State['Result'] = @($NameText.Split([char]31) | ForEach-Object { Get-DeployCollectionInfo -Name $_ })
    }
    return @($found)
}

function Get-CatalogDeployLimit {
    # The member count above which a remediating deploy needs a second confirm. A missing or invalid value gives the default.
    $limit = 0
    if (-not [int]::TryParse([string]$global:Prefs.LargeCollectionMembers, [ref]$limit) -or $limit -lt 1) { return 500 }
    return $limit
}

$btnCatDeploy.Add_Click({
    $row = $gridCatalog.SelectedItem
    if (-not $row) { return }
    $catalogRoot = Get-CmCatalogRoot
    if (-not $catalogRoot) { Add-LogLine 'Deploy: set a Catalog Path in Options first.'; return }
    $entry = Get-CatalogEntry -CatalogPath $catalogRoot -Id ([string]$row.Id)
    if (-not $entry) { Add-LogLine ('Deploy: entry {0} not found on disk.' -f $row.Id); return }
    $entry = Add-CatalogDisplayFields -Entry $entry
    if (-not $entry.IsValid) {
        Add-LogLine ('Deploy: {0} has schema issues; not deployable.' -f $entry.Id)
        foreach ($e in @($entry.ValidationErrors)) { Add-LogLine ('  - {0}' -f $e) }
        return
    }

    # The builder runs with your rights: it must stay under the folder of this tool and a pinned hash or a signature must vouch for it.
    $builderCheck = Test-CatalogScriptAllowed -FullPath ([string]$entry.BuilderPath) -ToolRoot $PSScriptRoot
    if (-not $builderCheck.Allowed) {
        Add-LogLine ('Deploy: {0}' -f $builderCheck.Refusal)
        Add-LogLine 'Nothing was changed.'
        Set-StatusText 'Deploy refused. See the log.'
        return
    }

    $values = Show-CatalogDeployDialog -Entry $entry
    if (-not $values) { return }

    try { $targets = @(Get-CatalogDeployTarget -Values $values) }
    catch [System.OperationCanceledException] { return }
    catch {
        Write-Log ('Deploy: the target collection could not be read: {0}' -f $_.Exception.Message) -Level ERROR -Quiet
        Add-LogLine 'Deploy: the target collection could not be read. Nothing was changed. See the log file.'
        return
    }
    $guard = Get-CatalogDeployGuard -Target $targets -Remediate (-not [bool]$values['DetectOnly']) -LargeMemberCount (Get-CatalogDeployLimit)
    if ($guard.Refusal) {
        Add-LogLine ('Deploy refused: {0} Nothing was changed.' -f $guard.Refusal)
        Set-StatusText 'Deploy refused. See the log.'
        return
    }

    $msg = Get-CatalogDeployMessage -Entry $entry -Values $values -Target $targets -Check $builderCheck
    if (-not (Show-ConfirmDialog -Title 'Confirm Deploy' -Message $msg -Owner $window)) { return }
    if ($guard.ExtraConfirm) {
        $extra = "This deploy remediates: it changes the settings on the members of the collection.`r`n`r`n{0}`r`n`r`nContinue with remediation?" -f ($guard.Warnings -join "`r`n")
        if (-not (Show-ConfirmDialog -Title 'Confirm Remediation' -Message $extra -Owner $window)) { return }
    }
    Invoke-CatalogDeploy -Entry $entry -Values $values
})

# =============================================================================
# Live CI/CB (Phase B) view.
# =============================================================================
function Format-CMDate {
    param($Value)
    if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm') }
    if ($Value) { return [string]$Value }
    return ''
}

function Get-CcmTagFromDescription {
    param([string]$Description)
    if ($Description -match '\[ccm:([^\]]+)\]') { return $Matches[1] }
    return ''
}

function Invoke-LoadLive {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a live CI/CB load to the bg runspace and arms a DispatcherTimer.')]
    param()

    if (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        Add-LogLine 'Live CI/CB: site code and SMS Provider must be set in Options first.'
        Set-StatusText 'Open Options to configure site code and SMS Provider, then refresh.'
        return
    }

    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    Dispose-BgWork

    $script:BgState = [hashtable]::Synchronized(@{ Step = 'Connecting...'; Done = $false; Result = $null; ErrorMsg = $null })

    $btnRefresh.IsEnabled = $false
    $txtProgressTitle.Text = 'Loading CI / CB'
    $txtProgressStep.Text  = 'Connecting...'
    $btnCancelWork.Visibility = [System.Windows.Visibility]::Collapsed
    $progressOverlay.Visibility = [System.Windows.Visibility]::Visible
    Set-StatusText 'Loading configuration items and baselines...'

    $siteCode    = [string]$global:Prefs.SiteCode
    $smsProvider = [string]$global:Prefs.SMSProvider

    $script:BgPowerShell = [powershell]::Create()
    $script:BgPowerShell.Runspace = $script:BgRunspace
    [void]$script:BgPowerShell.AddScript({
        param($SiteCode, $SMSProvider, $State)
        try {
            if (-not (Test-CMConnection)) {
                $State.Step = "Connecting to $SiteCode..."
                $ok = Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider
                if (-not $ok) { $State.ErrorMsg = "Failed to connect to site $SiteCode (provider $SMSProvider)."; return }
            }
            $State.Step = 'Loading configuration items...'
            $cis = @(Get-DeployedConfigurationItems)
            $State.Step = 'Loading configuration baselines...'
            $cbs = @(Get-DeployedConfigurationBaselines)
            # Snapshot display fields off each live CM object into a clean PSCustomObject. Do NOT
            # run per-row CM queries here (e.g. Get-CMComplianceSetting): they leave provider state
            # on the shared runspace that breaks the next load (Editor CI names came back blank).
            $ciRows = foreach ($ci in $cis) {
                [pscustomobject]@{ Name = [string]$ci.LocalizedDisplayName; Version = $ci.CIVersion; InUse = [bool]$ci.InUse; Modified = $ci.DateLastModified; Id = $ci.CI_ID }
            }
            $cbRows = foreach ($cb in $cbs) {
                [pscustomobject]@{ Name = [string]$cb.LocalizedDisplayName; Version = $cb.CIVersion; ComplianceCount = $cb.ComplianceCount; NonComplianceCount = $cb.NonComplianceCount; AssignedCount = $cb.AssignedCount; Description = [string]$cb.LocalizedDescription; Modified = $cb.DateLastModified }
            }
            $State.Result = [pscustomobject]@{ CIs = @($ciRows); CBs = @($cbRows) }
        } catch { Write-Log ('Live CI/CB load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($siteCode).AddArgument($smsProvider).AddArgument($script:BgState)

    $script:BgInvokeHandle = $script:BgPowerShell.BeginInvoke()

    $script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:BgTimer.Add_Tick({
        if ($script:BgState) {
            $current = [string]$script:BgState.Step
            if ($txtProgressStep.Text -ne $current) { $txtProgressStep.Text = $current }
        }
        if ($script:BgState -and $script:BgState.Done) {
            $script:BgTimer.Stop()
            try { [void]$script:BgPowerShell.EndInvoke($script:BgInvokeHandle) } catch { $null = $_ }
            try { $script:BgPowerShell.Dispose() } catch { $null = $_ }
            $script:BgPowerShell = $null; $script:BgInvokeHandle = $null

            if ($script:BgState.ErrorMsg) {
                $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
                $btnRefresh.IsEnabled = $true
                $script:IsConnectedFromBg = $false
                Add-LogLine ('Live CI/CB load failed. {0}' -f $script:BgState.ErrorMsg)
                Set-StatusText 'Live CI/CB load failed.'
                return
            }

            $script:IsConnectedFromBg = $true
            $res = $script:BgState.Result
            $script:LiveCIs = @(@($res.CIs) | ForEach-Object {
                    [pscustomobject]@{
                        Name       = $_.Name
                        Version    = $_.Version
                        InBaseline = if ($_.InUse) { 'Yes' } else { 'No' }   # SMS_ConfigurationItem.InUse ([read], present under -Fast)
                        Modified   = (Format-CMDate $_.Modified)
                        Id         = $_.Id
                    }
                })
            $script:LiveCBs = @(@($res.CBs) | ForEach-Object {
                    [pscustomobject]@{
                        Name         = $_.Name
                        Version      = $_.Version
                        Compliant    = $_.ComplianceCount
                        NonCompliant = $_.NonComplianceCount
                        Targeted     = $_.AssignedCount
                        Tag          = (Get-CcmTagFromDescription ([string]$_.Description))
                        Modified     = (Format-CMDate $_.Modified)
                    }
                })

            $gridLiveDeployments.ItemsSource = $null
            $txtLiveDeplHeader.Text = 'Deployments -- Select a Baseline'
            Update-Filter
            Update-StatusBarSummary
            Sync-FooterSite

            $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
            $btnRefresh.IsEnabled = $true

            Add-LogLine ('Live CI/CB loaded: {0} items, {1} baselines.' -f @($script:LiveCIs).Count, @($script:LiveCBs).Count)
        }
    })
    $script:BgTimer.Start()
}

function Invoke-LoadBaselineDeployments {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a one-shot deployment fetch to the bg runspace.')]
    param([Parameter(Mandatory)][string]$BaselineName)

    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Live CI/CB: select Refresh first to connect to the site.'
        return
    }
    # Stamp the selection token BEFORE the busy-guard: if a load for the previous baseline is
    # still in flight, the new token makes that job's completion discard its stale result
    # instead of applying it under the now-current selection.
    $gridLiveDeployments.Tag = $BaselineName
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $txtLiveDeplHeader.Text = ('Deployments of "{0}"...' -f $BaselineName)

    $local = [hashtable]::Synchronized(@{ Done = $false; Result = $null; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($Name, $State)
        try { $State.Result = @(Get-BaselineDeployments -BaselineName $Name) }
        catch { Write-Log ('Deployments load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($BaselineName).AddArgument($local)
    $handle = $ps.BeginInvoke()

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $local; name = $BaselineName }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        # Only apply if the user hasn't moved to a different baseline meanwhile.
        if ([string]$gridLiveDeployments.Tag -ne [string]$i.name) { return }
        if ($i.state.ErrorMsg) {
            Add-LogLine ('Deployments load failed for "{0}". {1}' -f $i.name, $i.state.ErrorMsg)
            $txtLiveDeplHeader.Text = ('Deployments of "{0}" -- Load Failed' -f $i.name)
            return
        }
        $rows = @(@($i.state.Result) | ForEach-Object {
                [pscustomobject]@{
                    Collection   = [string]$_.CollectionName
                    CollectionId = [string]$_.CollectionID
                    Targeted     = $_.NumberTargeted
                    Compliant    = $_.NumberSuccess
                    Error        = $_.NumberErrors
                    InProgress   = $_.NumberInProgress
                    Unknown      = $_.NumberUnknown
                    Enforcement  = if ($null -eq $_.EnforcementEnabled) { '' } elseif ($_.EnforcementEnabled) { 'Remediate' } else { 'Detect only' }
                    Modified     = (Format-CMDate $_.ModificationTime)
                    LastSummary  = (Format-CMDate $_.SummarizationTime)
                }
            })
        $gridLiveDeployments.ItemsSource = $rows
        $txtLiveDeplHeader.Text = ('Deployments of "{0}" ({1})' -f $i.name, @($rows).Count)
    })
    $timer.Start()
}

# Baseline grid -> deployments detail
$gridLiveCBs.Add_SelectionChanged({
    $row = $gridLiveCBs.SelectedItem
    if (-not $row) {
        $gridLiveDeployments.ItemsSource = $null
        $txtLiveDeplHeader.Text = 'Deployments -- Select a Baseline'
        return
    }
    Invoke-LoadBaselineDeployments -BaselineName ([string]$row.Name)
})

function Get-SelectedLiveDeployments {
    $bn = [string]$gridLiveDeployments.Tag
    return @(@($gridLiveDeployments.SelectedItems) | ForEach-Object {
            [pscustomobject]@{ BaselineName = $bn; CollectionName = [string]$_.Collection; OriginalEnforcement = ([string]$_.Enforcement -eq 'Remediate') }
        })
}

function Invoke-LiveDeploymentAction {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the deployment action to the bg runspace; confirmed upstream.')]
    param(
        [Parameter(Mandatory)][ValidateSet('EnableRemediation', 'DisableRemediation', 'Delete', 'Redeploy', 'Reassign')][string]$Action,
        [Parameter(Mandatory)][object[]]$Deployments,
        [string]$NewCollectionName
    )
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    foreach ($b in @($btnLiveEnableRem, $btnLiveDisableRem, $btnLiveRedeploy, $btnLiveReassign, $btnLiveDelete)) { $b.IsEnabled = $false }
    $count = @($Deployments).Count
    $bn = if ($count) { [string]$Deployments[0].BaselineName } else { '' }
    Add-LogLine ('Live action: {0} on {1} deployment(s) of "{2}".' -f $Action, $count, $bn)
    Set-StatusText ('{0}...' -f $Action)

    $state = [hashtable]::Synchronized(@{ Done = $false; Results = @(); ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($Action, $Deployments, $NewCollection, $State)
        $results = @()
        foreach ($d in $Deployments) {
            $b = [string]$d.BaselineName
            $c = [string]$d.CollectionName
            try {
                switch ($Action) {
                    'EnableRemediation'  { Set-BaselineDeploymentRemediation -BaselineName $b -CollectionName $c -EnableEnforcement $true }
                    'DisableRemediation' { Set-BaselineDeploymentRemediation -BaselineName $b -CollectionName $c -EnableEnforcement $false }
                    'Delete'             { Remove-CMBaselineDeployment -Name $b -CollectionName $c -Force -ErrorAction Stop }
                    'Redeploy'           {
                        # Same baseline+collection can't hold two deployments, so this is remove-then-create.
                        # If the detect-only re-create fails, restore the original deployment (with its original
                        # enforcement) so the collection is never left undeployed.
                        Remove-CMBaselineDeployment -Name $b -CollectionName $c -Force -ErrorAction Stop
                        try { New-BaselineDeployment -BaselineName $b -CollectionName $c -EnableEnforcement $false }
                        catch { New-BaselineDeployment -BaselineName $b -CollectionName $c -EnableEnforcement ([bool]$d.OriginalEnforcement); throw }
                    }
                    'Reassign'           { New-BaselineDeployment -BaselineName $b -CollectionName $NewCollection -EnableEnforcement $false; Remove-CMBaselineDeployment -Name $b -CollectionName $c -Force -ErrorAction Stop }
                }
                $results += [pscustomobject]@{ Collection = $c; Ok = $true; Error = $null }
            } catch {
                Write-Log ('Live action failed on {0}: {1}' -f $c, $_.Exception.Message) -Level ERROR -Quiet
                $results += [pscustomobject]@{ Collection = $c; Ok = $false; Error = 'See the log file.' }
            }
        }
        $State.Results = $results
        $State.Done = $true
    }).AddArgument($Action).AddArgument($Deployments).AddArgument($NewCollectionName).AddArgument($state)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $state; baseline = $bn; action = $Action }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        $ok = 0; $fail = 0
        foreach ($r in @($i.state.Results)) {
            if ($r.Ok) { $ok++ } else { $fail++; Add-LogLine ('  {0} failed on {1}: {2}' -f $i.action, $r.Collection, $r.Error) }
        }
        Add-LogLine ('Live action {0} complete: {1} ok, {2} failed.' -f $i.action, $ok, $fail)
        Set-StatusText ('{0}: {1} ok, {2} failed.' -f $i.action, $ok, $fail)
        foreach ($b in @($btnLiveEnableRem, $btnLiveDisableRem, $btnLiveRedeploy, $btnLiveReassign, $btnLiveDelete)) { $b.IsEnabled = $true }
        if ($i.baseline -and [string]$gridLiveCBs.SelectedItem.Name -eq [string]$i.baseline) { Invoke-LoadBaselineDeployments -BaselineName $i.baseline }
    })
    $timer.Start()
}

function Invoke-LiveDeploymentBulk {
    param([Parameter(Mandatory)][string]$Action)

    if (-not $script:IsConnectedFromBg) { Add-LogLine 'Live action: refresh first to connect.'; return }
    $deps = Get-SelectedLiveDeployments
    if (-not @($deps).Count) { Add-LogLine 'Live action: select one or more deployments first.'; return }
    $bn = [string]$gridLiveDeployments.Tag

    $newColl = $null
    if ($Action -eq 'Reassign') {
        $picked = Show-CollectionPickerDialog -Owner $window -Collections $script:Collections -Folders $script:Folders -Title 'Reassign to Collection'
        if (-not $picked) { return }
        $newColl = [string]$picked.Name
    }

    $verb = switch ($Action) {
        'EnableRemediation'  { 'enable remediation on' }
        'DisableRemediation' { 'disable remediation on' }
        'Delete'             { 'delete' }
        'Redeploy'           { 're-create' }
        'Reassign'           { 'reassign' }
    }
    # With remediation on, a deployment changes the settings on every member: show the member count of each collection.
    # A name that is not in the list, or that two collections share, has no known member count.
    $known = @{}
    $shared = @{}
    foreach ($c in @($script:Collections)) {
        if (-not ($c -and $c.Name)) { continue }
        if ($known.ContainsKey([string]$c.Name)) { $shared[[string]$c.Name] = $true }
        $known[[string]$c.Name] = $c
    }
    $targets = @()
    if ($Action -eq 'EnableRemediation') {
        $targets = @(@($deps) | ForEach-Object {
                $c = $known[[string]$_.CollectionName]
                if ($c -and -not $shared.ContainsKey([string]$_.CollectionName)) { [pscustomobject]@{ Name = [string]$_.CollectionName; Found = $true; Ambiguous = $false; CollectionID = [string]$c.CollectionID; MemberCount = [int]$c.MemberCount; IsBuiltIn = [bool]($c.CollectionID -like 'SMS*'); IsAllSystems = ([string]$c.CollectionID -eq 'SMS00001') } }
                else { [pscustomobject]@{ Name = [string]$_.CollectionName; Found = $true; Ambiguous = $false; CollectionID = '?'; MemberCount = -1; IsBuiltIn = $false; IsAllSystems = $false } }
            })
    }
    $collList = (@($deps) | ForEach-Object {
            $c = $known[[string]$_.CollectionName]
            if ($Action -eq 'EnableRemediation' -and $c -and -not $shared.ContainsKey([string]$_.CollectionName)) { '  - {0} ({1} members)' -f $_.CollectionName, $c.MemberCount } elseif ($Action -eq 'EnableRemediation') { '  - {0} (member count not known)' -f $_.CollectionName } else { '  - ' + $_.CollectionName }
        }) -join "`r`n"
    $msg = ("About to {0} {1} deployment(s) of baseline '{2}':`r`n{3}" -f $verb, @($deps).Count, $bn, $collList)
    if ($Action -eq 'Reassign') { $msg += ("`r`n`r`nNew collection: {0}  (created detect-only)" -f $newColl) }
    if ($Action -eq 'Redeploy') { $msg += "`r`n`r`nEach is removed and re-created as detect-only." }

    if (-not (Show-ConfirmDialog -Title 'Confirm Action' -Message $msg -Owner $window)) { return }
    if ($Action -eq 'EnableRemediation') {
        $guard = Get-CatalogDeployGuard -Target $targets -Remediate $true -LargeMemberCount (Get-CatalogDeployLimit)
        if ($guard.ExtraConfirm) {
            $extra = "Remediation changes the settings on the members of the collection.`r`n`r`n{0}`r`n`r`nContinue with remediation?" -f ($guard.Warnings -join "`r`n")
            if (-not (Show-ConfirmDialog -Title 'Confirm Remediation' -Message $extra -Owner $window)) { return }
        }
    }
    Invoke-LiveDeploymentAction -Action $Action -Deployments $deps -NewCollectionName $newColl
}

$btnLiveEnableRem.Add_Click({ Invoke-LiveDeploymentBulk -Action 'EnableRemediation' })
$btnLiveDisableRem.Add_Click({ Invoke-LiveDeploymentBulk -Action 'DisableRemediation' })
$btnLiveRedeploy.Add_Click({ Invoke-LiveDeploymentBulk -Action 'Redeploy' })
$btnLiveReassign.Add_Click({ Invoke-LiveDeploymentBulk -Action 'Reassign' })
$btnLiveDelete.Add_Click({ Invoke-LiveDeploymentBulk -Action 'Delete' })

# =============================================================================
# Editor (Phase C) view.
# =============================================================================
function Get-SettingDisplayName {
    param($Setting)
    foreach ($p in 'Name', 'LocalizedDisplayName', 'SettingName') {
        $v = $null
        try { $v = $Setting.$p } catch { $v = $null }
        if ($v) { return [string]$v }
    }
    return '(unnamed)'
}

function Invoke-LoadEditorCIs {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a CI list load to the bg runspace and arms a DispatcherTimer.')]
    param()
    if (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        Add-LogLine 'Editor: site code and SMS Provider must be set in Options first.'
        Set-StatusText 'Open Options to configure site code and SMS Provider, then refresh.'
        return
    }
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    Dispose-BgWork
    $script:BgState = [hashtable]::Synchronized(@{ Step = 'Connecting...'; Done = $false; Result = $null; ErrorMsg = $null })
    $btnRefresh.IsEnabled = $false
    $txtProgressTitle.Text = 'Loading Configuration Items'
    $txtProgressStep.Text = 'Connecting...'
    $btnCancelWork.Visibility = [System.Windows.Visibility]::Collapsed
    $progressOverlay.Visibility = [System.Windows.Visibility]::Visible
    Set-StatusText 'Loading configuration items...'
    $siteCode = [string]$global:Prefs.SiteCode
    $smsProvider = [string]$global:Prefs.SMSProvider
    $script:BgPowerShell = [powershell]::Create()
    $script:BgPowerShell.Runspace = $script:BgRunspace
    [void]$script:BgPowerShell.AddScript({
        param($SiteCode, $SMSProvider, $State)
        try {
            if (-not (Test-CMConnection)) {
                $State.Step = "Connecting to $SiteCode..."
                $ok = Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider
                if (-not $ok) { $State.ErrorMsg = "Failed to connect to site $SiteCode (provider $SMSProvider)."; return }
            }
            $State.Step = 'Loading configuration items...'
            $State.Result = @(Get-DeployedConfigurationItems | ForEach-Object { [string]$_.LocalizedDisplayName })
        } catch { Write-Log ('Editor: CI load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($siteCode).AddArgument($smsProvider).AddArgument($script:BgState)
    $script:BgInvokeHandle = $script:BgPowerShell.BeginInvoke()
    $script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:BgTimer.Add_Tick({
        if ($script:BgState) {
            $current = [string]$script:BgState.Step
            if ($txtProgressStep.Text -ne $current) { $txtProgressStep.Text = $current }
        }
        if ($script:BgState -and $script:BgState.Done) {
            $script:BgTimer.Stop()
            try { [void]$script:BgPowerShell.EndInvoke($script:BgInvokeHandle) } catch { $null = $_ }
            try { $script:BgPowerShell.Dispose() } catch { $null = $_ }
            $script:BgPowerShell = $null; $script:BgInvokeHandle = $null
            if ($script:BgState.ErrorMsg) {
                $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
                $btnRefresh.IsEnabled = $true; $script:IsConnectedFromBg = $false
                Add-LogLine ('Editor: CI load failed. {0}' -f $script:BgState.ErrorMsg)
                Set-StatusText 'CI load failed.'
                return
            }
            $script:IsConnectedFromBg = $true
            $cboEditorCI.ItemsSource = @($script:BgState.Result | Sort-Object)
            $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
            $btnRefresh.IsEnabled = $true
            Add-LogLine ('Editor: loaded {0} configuration items.' -f @($cboEditorCI.ItemsSource).Count)
            Update-StatusBarSummary
            Sync-FooterSite
        }
    })
    $script:BgTimer.Start()
}

function Invoke-LoadEditorSettings {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a one-shot setting fetch to the bg runspace.')]
    param([Parameter(Mandatory)][string]$ConfigurationItemName)
    if (-not $script:IsConnectedFromBg) { Add-LogLine 'Editor: reload CIs first to connect to the site.'; return }
    # Stamp the selection token before the busy-guard (see Invoke-LoadBaselineDeployments).
    $gridEditorSettings.Tag = $ConfigurationItemName
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $txtEditorDetail.Text = ('Loading settings for "{0}"...' -f $ConfigurationItemName)
    $local = [hashtable]::Synchronized(@{ Done = $false; Result = $null; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($Name, $State)
        try { $State.Result = @(Get-ConfigurationItemSettings -ConfigurationItemName $Name) }
        catch { Write-Log ('Editor: settings load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($ConfigurationItemName).AddArgument($local)
    $handle = $ps.BeginInvoke()
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $local; name = $ConfigurationItemName }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        if ([string]$gridEditorSettings.Tag -ne [string]$i.name) { return }
        if ($i.state.ErrorMsg) {
            Add-LogLine ('Editor: settings load failed for "{0}". {1}' -f $i.name, $i.state.ErrorMsg)
            $txtEditorDetail.Text = ('Settings load failed. {0}' -f $i.state.ErrorMsg)
            return
        }
        $script:EditorSettings = @(@($i.state.Result) | ForEach-Object {
                [pscustomobject]@{
                    SettingName = (Get-SettingDisplayName $_)
                    SettingType = [string]$_.SourceType            # live object exposes SourceType (e.g. 'Script'/'Registry'), not SettingType
                    DataType    = [string]$_.SettingDataType.Name  # SettingDataType is an object; .Name is the display value (e.g. 'Int64')
                    __raw       = $_
                }
            })
        Update-Filter
        $txtEditorDetail.Text = ('{0} setting(s) on "{1}". Select one to see its detail.' -f @($script:EditorSettings).Count, $i.name)
    })
    $timer.Start()
}

function Invoke-EditorRemoveSetting {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the setting removal to the bg runspace; confirmed upstream.')]
    param([Parameter(Mandatory)][string]$ConfigurationItemName, [Parameter(Mandatory)][string]$SettingName)
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $btnEditorRemoveSetting.IsEnabled = $false
    Add-LogLine ('Editor: removing setting "{0}" from "{1}"...' -f $SettingName, $ConfigurationItemName)
    Set-StatusText 'Removing setting...'
    $local = [hashtable]::Synchronized(@{ Done = $false; Ok = $false; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($CI, $Setting, $State)
        try { $State.Ok = [bool](Remove-ConfigurationItemSetting -ConfigurationItemName $CI -SettingName $Setting) }
        catch { Write-Log ('Editor: remove setting failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($ConfigurationItemName).AddArgument($SettingName).AddArgument($local)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $local; ci = $ConfigurationItemName }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        $btnEditorRemoveSetting.IsEnabled = $true
        if ($i.state.ErrorMsg) {
            Add-LogLine ('Editor: remove failed. {0}' -f $i.state.ErrorMsg)
            Set-StatusText 'Remove failed.'
            return
        }
        Add-LogLine 'Editor: setting removed (CI re-versioned).'
        Set-StatusText 'Setting removed.'
        if ([string]$cboEditorCI.SelectedItem -eq [string]$i.ci) { Invoke-LoadEditorSettings -ConfigurationItemName $i.ci }
    })
    $timer.Start()
}

$cboEditorCI.Add_SelectionChanged({
    $ci = [string]$cboEditorCI.SelectedItem
    if (-not $ci) { return }
    Invoke-LoadEditorSettings -ConfigurationItemName $ci
})

$gridEditorSettings.Add_SelectionChanged({
    $row = $gridEditorSettings.SelectedItem
    if (-not $row) { return }
    $detail = ''
    try { $detail = ($row.__raw | Format-List | Out-String) } catch { $detail = 'Unable to format setting.' }
    if (-not $detail.Trim()) { $detail = ('Setting: {0}' -f $row.SettingName) }
    $txtEditorDetail.Text = $detail
})

$btnEditorRemoveSetting.Add_Click({
    if (-not $script:IsConnectedFromBg) { Add-LogLine 'Editor: reload CIs first to connect.'; return }
    $ci = [string]$cboEditorCI.SelectedItem
    $row = $gridEditorSettings.SelectedItem
    if (-not $ci -or -not $row) { Add-LogLine 'Editor: select a CI and a setting first.'; return }
    $settingName = [string]$row.SettingName
    $msg = ("Remove setting '{0}' from configuration item '{1}'?`r`n`r`nThis creates a new CI version." -f $settingName, $ci)
    if (-not (Show-ConfirmDialog -Title 'Remove Setting' -Message $msg -Owner $window)) { return }
    Invoke-EditorRemoveSetting -ConfigurationItemName $ci -SettingName $settingName
})

function Show-AddSettingDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param()

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Add Setting"
    Width="680" Height="700" MinWidth="560" MinHeight="540"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <Style x:Key="FieldLabel" TargetType="TextBlock">
                <Setter Property="FontSize" Value="11"/>
                <Setter Property="FontWeight" Value="Bold"/>
                <Setter Property="Margin" Value="0,8,0,2"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray1}"/>
            </Style>
            <Style x:Key="FieldBox" TargetType="TextBox">
                <Setter Property="FontSize" Value="12"/>
                <Setter Property="Height" Value="28"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Padding" Value="6,0,6,0"/>
            </Style>
            <Style x:Key="ScriptBox" TargetType="TextBox">
                <Setter Property="FontFamily" Value="Cascadia Code, Consolas, Courier New"/>
                <Setter Property="FontSize" Value="12"/>
                <Setter Property="AcceptsReturn" Value="True"/>
                <Setter Property="TextWrapping" Value="NoWrap"/>
                <Setter Property="VerticalScrollBarVisibility" Value="Auto"/>
                <Setter Property="HorizontalScrollBarVisibility" Value="Auto"/>
                <Setter Property="Height" Value="80"/>
                <Setter Property="Padding" Value="6"/>
            </Style>
            <Style TargetType="ComboBoxItem" BasedOn="{StaticResource MahApps.Styles.ComboBoxItem}">
                <Style.Triggers>
                    <Trigger Property="IsHighlighted" Value="True">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Accent}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="16,12,16,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto">
            <StackPanel>
                <TextBlock Text="Setting Name *" Style="{StaticResource FieldLabel}"/>
                <TextBox x:Name="txtSetName" ToolTip="Enter the name of the setting." Style="{StaticResource FieldBox}"/>

                <TextBlock Text="Setting Type" Style="{StaticResource FieldLabel}"/>
                <ComboBox x:Name="cboSetType" ToolTip="Select how the setting reads its value: from a registry value or from a script." FontSize="12">
                    <ComboBoxItem Content="Registry" IsSelected="True"/>
                    <ComboBoxItem Content="Script"/>
                </ComboBox>

                <TextBlock Text="Data Type" Style="{StaticResource FieldLabel}"/>
                <ComboBox x:Name="cboSetDataType" ToolTip="Select the data type of the value that the setting returns." FontSize="12">
                    <ComboBoxItem Content="String" IsSelected="True"/>
                    <ComboBoxItem Content="Integer"/>
                    <ComboBoxItem Content="DateTime"/>
                    <ComboBoxItem Content="FloatingPoint"/>
                    <ComboBoxItem Content="Version"/>
                    <ComboBoxItem Content="StringArray"/>
                </ComboBox>

                <StackPanel x:Name="panelReg">
                    <TextBlock Text="Hive" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboSetHive" ToolTip="Select the registry hive that holds the key." FontSize="12">
                        <ComboBoxItem Content="LocalMachine" IsSelected="True"/>
                        <ComboBoxItem Content="CurrentUser"/>
                        <ComboBoxItem Content="ClassesRoot"/>
                        <ComboBoxItem Content="CurrentConfig"/>
                        <ComboBoxItem Content="Users"/>
                    </ComboBox>
                    <TextBlock Text="Key Name * (Example: SOFTWARE\Vendor\Product)" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtSetKeyName" ToolTip="Enter the registry key path without the hive." Style="{StaticResource FieldBox}"/>
                    <TextBlock Text="Value Name" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtSetValueName" ToolTip="Enter the name of the registry value to read." Style="{StaticResource FieldBox}"/>
                    <CheckBox x:Name="chkSetRemediateDword" ToolTip="Remediate the registry value as a DWORD." Content="Remediate as DWORD" Margin="0,10,0,0"/>
                    <CheckBox x:Name="chkSet64Bit" ToolTip="Read the registry key from the 64-bit registry view." Content="64-Bit Registry Key" Margin="0,6,0,0"/>
                </StackPanel>

                <StackPanel x:Name="panelScript" Visibility="Collapsed">
                    <TextBlock Text="Discovery Script Language" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboSetDiscLang" ToolTip="Select the language of the discovery script." FontSize="12">
                        <ComboBoxItem Content="PowerShell" IsSelected="True"/>
                        <ComboBoxItem Content="VBScript"/>
                        <ComboBoxItem Content="JScript"/>
                        <ComboBoxItem Content="ShellScript"/>
                    </ComboBox>
                    <TextBlock Text="Discovery Script *" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtSetDiscScript" ToolTip="Enter the script that discovers the current value on a device." Style="{StaticResource ScriptBox}"/>
                    <TextBlock Text="Remediation Script Language" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboSetRemLang" ToolTip="Select the language of the remediation script." FontSize="12">
                        <ComboBoxItem Content="PowerShell" IsSelected="True"/>
                        <ComboBoxItem Content="VBScript"/>
                        <ComboBoxItem Content="JScript"/>
                        <ComboBoxItem Content="ShellScript"/>
                    </ComboBox>
                    <TextBlock Text="Remediation Script (Optional)" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtSetRemScript" ToolTip="Enter the optional script that corrects a noncompliant device." Style="{StaticResource ScriptBox}"/>
                </StackPanel>

                <TextBlock Text="Rule Name *" Style="{StaticResource FieldLabel}"/>
                <TextBox x:Name="txtSetRuleName" ToolTip="Enter the name of the compliance rule." Style="{StaticResource FieldBox}"/>
                <TextBlock Text="Operator" Style="{StaticResource FieldLabel}"/>
                <ComboBox x:Name="cboSetOperator" ToolTip="Select how the discovered value is compared with the expected value." FontSize="12">
                    <ComboBoxItem Content="IsEquals" IsSelected="True"/>
                    <ComboBoxItem Content="NotEquals"/>
                    <ComboBoxItem Content="GreaterThan"/>
                    <ComboBoxItem Content="GreaterEquals"/>
                    <ComboBoxItem Content="LessThan"/>
                    <ComboBoxItem Content="LessEquals"/>
                    <ComboBoxItem Content="Between"/>
                    <ComboBoxItem Content="OneOf"/>
                    <ComboBoxItem Content="NoneOf"/>
                    <ComboBoxItem Content="BeginsWith"/>
                    <ComboBoxItem Content="EndsWith"/>
                    <ComboBoxItem Content="Contains"/>
                    <ComboBoxItem Content="NotContains"/>
                </ComboBox>
                <TextBlock Text="Expected Value *" Style="{StaticResource FieldLabel}"/>
                <TextBox x:Name="txtSetExpected" ToolTip="Enter the value that a compliant device returns." Style="{StaticResource FieldBox}"/>
                <TextBlock Text="Noncompliance Severity" Style="{StaticResource FieldLabel}"/>
                <ComboBox x:Name="cboSetSeverity" ToolTip="Select the severity that is reported when a device is noncompliant." FontSize="12">
                    <ComboBoxItem Content="None"/>
                    <ComboBoxItem Content="Informational"/>
                    <ComboBoxItem Content="Warning" IsSelected="True"/>
                    <ComboBoxItem Content="Critical"/>
                    <ComboBoxItem Content="CriticalWithEvent"/>
                </ComboBox>
                <CheckBox x:Name="chkSetRemediate" ToolTip="Correct the value on a noncompliant device." Content="Remediate Noncompliance" Margin="0,10,0,0"/>
                <CheckBox x:Name="chkSetReport" ToolTip="Report a noncompliant result of this rule to the site." Content="Report Noncompliance" Margin="0,6,0,0"/>
            </StackPanel>
        </ScrollViewer>
        <Border Grid.Row="1" Padding="0,12,0,0">
            <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                    <Button x:Name="btnAddOk"     Content="Add" ToolTip="Add the setting to the configuration item on the site."    Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
                    <Button x:Name="btnAddCancel" ToolTip="Close the dialog and add nothing." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
                </StackPanel>
                <TextBlock x:Name="txtAddErr" FontSize="11" TextWrapping="Wrap" VerticalAlignment="Center"
                           Visibility="Collapsed" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </DockPanel>
        </Border>
    </Grid>
</Controls:MetroWindow>
'@

    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $dlg = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dx))
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $get = { param($n) $dlg.FindName($n) }
    $cboSetType    = & $get 'cboSetType'
    $cboSetDataType = & $get 'cboSetDataType'
    $panelReg     = & $get 'panelReg'
    $panelScript  = & $get 'panelScript'
    $btnAddOk     = & $get 'btnAddOk'
    $btnAddCancel = & $get 'btnAddCancel'
    $txtAddErr    = & $get 'txtAddErr'

    $cboSetType.Add_SelectionChanged({
        $isReg = ([string]$cboSetType.SelectedItem.Content -eq 'Registry')
        $panelReg.Visibility    = if ($isReg) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $panelScript.Visibility = if ($isReg) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
        # Swap the Data Type options to the target cmdlet's accepted set: Registry accepts
        # StringArray (not Boolean); Script accepts Boolean (not StringArray). Verified vs MS Learn.
        $dtCommon = @('String', 'Integer', 'DateTime', 'FloatingPoint', 'Version')
        $dtTypes  = if ($isReg) { $dtCommon + 'StringArray' } else { $dtCommon + 'Boolean' }
        $cboSetDataType.Items.Clear()
        foreach ($t in $dtTypes) {
            $it = New-Object System.Windows.Controls.ComboBoxItem
            $it.Content = $t
            [void]$cboSetDataType.Items.Add($it)
        }
        $cboSetDataType.SelectedIndex = 0
    })

    $global:__ccmAddSetting = $null
    $btnAddOk.Add_Click({
        $val = { param($n) [string](& $get $n).Text }
        $sel = { param($n) [string](& $get $n).SelectedItem.Content }
        $chk = { param($n) [bool](& $get $n).IsChecked }

        $name = (& $val 'txtSetName').Trim()
        $type = & $sel 'cboSetType'
        $dataType = & $sel 'cboSetDataType'
        $ruleName = (& $val 'txtSetRuleName').Trim()
        $expected = (& $val 'txtSetExpected').Trim()
        $operator = & $sel 'cboSetOperator'
        $severity = & $sel 'cboSetSeverity'

        $missing = @()
        if (-not $name) { $missing += 'Setting name' }
        if (-not $ruleName) { $missing += 'Rule name' }
        if (-not $expected) { $missing += 'Expected value' }
        if ($type -eq 'Registry' -and -not (& $val 'txtSetKeyName').Trim()) { $missing += 'Key name' }
        if ($type -eq 'Script' -and -not (& $val 'txtSetDiscScript').Trim()) { $missing += 'Discovery script' }
        if ($missing.Count) {
            $txtAddErr.Text = ('Required: {0}' -f ($missing -join ', '))
            $txtAddErr.Visibility = [System.Windows.Visibility]::Visible
            return
        }

        $p = @{
            Name = $name; DataType = $dataType; RuleName = $ruleName
            ExpressionOperator = $operator; ExpectedValue = @($expected)
            NoncomplianceSeverity = $severity; ValueRule = $true
        }
        if (& $chk 'chkSetRemediate') { $p.Remediate = $true }
        if (& $chk 'chkSetReport')    { $p.ReportNoncompliance = $true }

        if ($type -eq 'Registry') {
            $p.Hive = & $sel 'cboSetHive'
            $p.KeyName = (& $val 'txtSetKeyName').Trim()
            $vn = (& $val 'txtSetValueName').Trim()
            if ($vn) { $p.ValueName = $vn }
            if (& $chk 'chkSetRemediateDword') { $p.RemediateDword = $true }
            if (& $chk 'chkSet64Bit') { $p.Is64Bit = $true }
        } else {
            $p.DiscoveryScriptLanguage = & $sel 'cboSetDiscLang'
            $p.DiscoveryScriptText = & $val 'txtSetDiscScript'
            $rem = & $val 'txtSetRemScript'
            if ($rem.Trim()) { $p.RemediationScriptLanguage = & $sel 'cboSetRemLang'; $p.RemediationScriptText = $rem }
        }

        $global:__ccmAddSetting = @{ SettingType = $type; Parameters = $p }
        $dlg.DialogResult = $true
        $dlg.Close()
    })
    $btnAddCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    if ([bool]$dlg.ShowDialog()) { return $global:__ccmAddSetting } else { return $null }
}

function Invoke-EditorAddSetting {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the setting add to the bg runspace; validated upstream.')]
    param([Parameter(Mandatory)][string]$ConfigurationItemName, [Parameter(Mandatory)][string]$SettingType, [Parameter(Mandatory)][hashtable]$Parameters)
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $btnEditorAddSetting.IsEnabled = $false
    Add-LogLine ('Editor: adding {0} setting "{1}" to "{2}"...' -f $SettingType, $Parameters.Name, $ConfigurationItemName)
    Set-StatusText 'Adding setting...'
    $local = [hashtable]::Synchronized(@{ Done = $false; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($CI, $Type, $Params, $State)
        try { Add-ConfigurationItemSetting -ConfigurationItemName $CI -SettingType $Type -Parameters $Params }
        catch { Write-Log ('Editor: add setting failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($ConfigurationItemName).AddArgument($SettingType).AddArgument($Parameters).AddArgument($local)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $local; ci = $ConfigurationItemName }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        $btnEditorAddSetting.IsEnabled = $true
        if ($i.state.ErrorMsg) {
            Add-LogLine ('Editor: add setting failed. {0}' -f $i.state.ErrorMsg)
            Set-StatusText 'Add setting failed.'
            return
        }
        Add-LogLine 'Editor: setting added (CI re-versioned).'
        Set-StatusText 'Setting added.'
        if ([string]$cboEditorCI.SelectedItem -eq [string]$i.ci) { Invoke-LoadEditorSettings -ConfigurationItemName $i.ci }
    })
    $timer.Start()
}

$btnEditorAddSetting.Add_Click({
    if (-not $script:IsConnectedFromBg) { Add-LogLine 'Editor: reload CIs first to connect.'; return }
    $ci = [string]$cboEditorCI.SelectedItem
    if (-not $ci) { Add-LogLine 'Editor: select a configuration item first.'; return }
    $result = Show-AddSettingDialog
    if (-not $result) { return }
    Invoke-EditorAddSetting -ConfigurationItemName $ci -SettingType $result.SettingType -Parameters $result.Parameters
})

function Show-EditSettingDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param([Parameter(Mandatory)][string]$SettingName, [string]$TypeHint, $Setting)

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Edit Setting"
    Width="680" Height="620" MinWidth="560" MinHeight="500"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <Style x:Key="FieldLabel" TargetType="TextBlock">
                <Setter Property="FontSize" Value="11"/>
                <Setter Property="FontWeight" Value="Bold"/>
                <Setter Property="Margin" Value="0,8,0,2"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray1}"/>
            </Style>
            <Style x:Key="FieldBox" TargetType="TextBox">
                <Setter Property="FontSize" Value="12"/>
                <Setter Property="Height" Value="28"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Padding" Value="6,0,6,0"/>
            </Style>
            <Style x:Key="ScriptBox" TargetType="TextBox">
                <Setter Property="FontFamily" Value="Cascadia Code, Consolas, Courier New"/>
                <Setter Property="FontSize" Value="12"/>
                <Setter Property="AcceptsReturn" Value="True"/>
                <Setter Property="TextWrapping" Value="NoWrap"/>
                <Setter Property="VerticalScrollBarVisibility" Value="Auto"/>
                <Setter Property="HorizontalScrollBarVisibility" Value="Auto"/>
                <Setter Property="Height" Value="130"/>
                <Setter Property="Padding" Value="6"/>
            </Style>
            <Style TargetType="ComboBoxItem" BasedOn="{StaticResource MahApps.Styles.ComboBoxItem}">
                <Style.Triggers>
                    <Trigger Property="IsHighlighted" Value="True">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Accent}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="16,12,16,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto">
            <StackPanel>
                <TextBlock x:Name="txtEditHeader" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,4"/>
                <TextBlock Text="Current values are pre-filled -- edit any field; only what you change is saved. (Registry key fields: blank = keep.)"
                           FontSize="11" TextWrapping="Wrap" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>

                <TextBlock Text="Setting Type" Style="{StaticResource FieldLabel}"/>
                <ComboBox x:Name="cboEditType" ToolTip="Select how the setting reads its value: from a registry value or from a script." FontSize="12">
                    <ComboBoxItem Content="Registry"/>
                    <ComboBoxItem Content="Script"/>
                </ComboBox>

                <TextBlock Text="Setting Name" Style="{StaticResource FieldLabel}"/>
                <TextBox x:Name="txtEditNewName" ToolTip="Enter the new name of the setting." Style="{StaticResource FieldBox}"/>

                <StackPanel x:Name="panelEditReg">
                    <TextBlock Text="Hive" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboEditHive" ToolTip="Select the registry hive, or keep (Unchanged) to leave it as it is." FontSize="12">
                        <ComboBoxItem Content="(Unchanged)" IsSelected="True"/>
                        <ComboBoxItem Content="LocalMachine"/>
                        <ComboBoxItem Content="CurrentUser"/>
                        <ComboBoxItem Content="ClassesRoot"/>
                        <ComboBoxItem Content="CurrentConfig"/>
                        <ComboBoxItem Content="Users"/>
                    </ComboBox>
                    <TextBlock Text="Key Name (Blank keeps it)" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtEditKeyName" ToolTip="Enter the new registry key path, or leave it blank to keep the current one." Style="{StaticResource FieldBox}"/>
                    <TextBlock Text="Value Name (Blank keeps it)" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtEditValueName" ToolTip="Enter the new registry value name, or leave it blank to keep the current one." Style="{StaticResource FieldBox}"/>
                </StackPanel>

                <StackPanel x:Name="panelEditScript" Visibility="Collapsed">
                    <TextBlock Text="Discovery Script Language" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboEditDiscLang" ToolTip="Select the language of the discovery script, or (Unchanged) to keep it." FontSize="12">
                        <ComboBoxItem Content="(Unchanged)" IsSelected="True"/>
                        <ComboBoxItem Content="PowerShell"/>
                        <ComboBoxItem Content="VBScript"/>
                        <ComboBoxItem Content="JScript"/>
                        <ComboBoxItem Content="ShellScript"/>
                    </ComboBox>
                    <TextBlock Text="Discovery Script" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtEditDiscScript" ToolTip="Enter the discovery script of the setting." Style="{StaticResource ScriptBox}"/>
                    <TextBlock Text="Remediation Script Language" Style="{StaticResource FieldLabel}"/>
                    <ComboBox x:Name="cboEditRemLang" ToolTip="Select the language of the remediation script, or (Unchanged) to keep it." FontSize="12">
                        <ComboBoxItem Content="(Unchanged)" IsSelected="True"/>
                        <ComboBoxItem Content="PowerShell"/>
                        <ComboBoxItem Content="VBScript"/>
                        <ComboBoxItem Content="JScript"/>
                        <ComboBoxItem Content="ShellScript"/>
                    </ComboBox>
                    <TextBlock Text="Remediation Script" Style="{StaticResource FieldLabel}"/>
                    <TextBox x:Name="txtEditRemScript" ToolTip="Enter the remediation script of the setting." Style="{StaticResource ScriptBox}"/>
                </StackPanel>
            </StackPanel>
        </ScrollViewer>
        <Border Grid.Row="1" Padding="0,12,0,0">
            <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                    <Button x:Name="btnEditOk"     Content="Save" ToolTip="Save the changes of the setting to the configuration item on the site."   Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
                    <Button x:Name="btnEditCancel" ToolTip="Close the dialog and save nothing." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
                </StackPanel>
                <TextBlock x:Name="txtEditErr" FontSize="11" TextWrapping="Wrap" VerticalAlignment="Center"
                           Visibility="Collapsed" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </DockPanel>
        </Border>
    </Grid>
</Controls:MetroWindow>
'@

    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $dlg = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dx))
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $get = { param($n) $dlg.FindName($n) }
    $cboEditType    = & $get 'cboEditType'
    $panelEditReg   = & $get 'panelEditReg'
    $panelEditScript = & $get 'panelEditScript'
    (& $get 'txtEditHeader').Text = ('Editing Setting: {0}' -f $SettingName)

    # --- Capture current values for pre-fill + change detection. $Setting is the raw
    #     ConfigurationItemSetting; script text/lang live on DiscoveryScript/RemediationScript. ---
    $origName = if ($Setting) { [string]$Setting.Name } else { $SettingName }
    $origDisc = ''; $origDiscLang = ''; $origRem = ''; $origRemLang = ''
    if ($Setting -and $Setting.DiscoveryScript)   { $origDisc = [string]$Setting.DiscoveryScript.Script;   $origDiscLang = [string]$Setting.DiscoveryScript.ScriptLanguage }
    if ($Setting -and $Setting.RemediationScript) { $origRem  = [string]$Setting.RemediationScript.Script; $origRemLang  = [string]$Setting.RemediationScript.ScriptLanguage }
    $norm = { param($t) ([string]$t) -replace "`r`n", "`n" }   # normalize EOLs so the TextBox doesn't flag a phantom change
    $selectCombo = { param($cbo, $value) foreach ($it in $cbo.Items) { if ([string]$it.Content -eq $value) { $cbo.SelectedItem = $it; break } } }

    # Pre-select type from the hint, default Registry.
    if ($TypeHint -match '(?i)script') { $cboEditType.SelectedIndex = 1 } else { $cboEditType.SelectedIndex = 0 }
    $applyType = {
        $isReg = ([string]$cboEditType.SelectedItem.Content -eq 'Registry')
        $panelEditReg.Visibility    = if ($isReg) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $panelEditScript.Visibility = if ($isReg) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    }
    & $applyType
    $cboEditType.Add_SelectionChanged({ & $applyType })

    # --- Pre-fill the fields with the current values (script settings; registry key fields stay blank=keep). ---
    (& $get 'txtEditNewName').Text     = $origName
    (& $get 'txtEditDiscScript').Text  = $origDisc
    (& $get 'txtEditRemScript').Text   = $origRem
    if ($origDiscLang) { & $selectCombo (& $get 'cboEditDiscLang') $origDiscLang }
    if ($origRemLang)  { & $selectCombo (& $get 'cboEditRemLang')  $origRemLang }

    $global:__ccmEditSetting = $null
    (& $get 'btnEditOk').Add_Click({
        $val = { param($n) ([string](& $get $n).Text).Trim() }
        $sel = { param($n) [string](& $get $n).SelectedItem.Content }
        $type = & $sel 'cboEditType'
        $changes = @{}
        $newName = & $val 'txtEditNewName'
        if ($newName -and ($newName -ne $origName)) { $changes.NewSettingName = $newName }

        if ($type -eq 'Registry') {
            # Registry key fields are not pre-filled yet -> delta-edit (blank = keep).
            $hive = & $sel 'cboEditHive'
            if ($hive -ne '(Unchanged)') { $changes.Hive = $hive }
            $kn = & $val 'txtEditKeyName';   if ($kn) { $changes.KeyName = $kn }
            $vn = & $val 'txtEditValueName'; if ($vn) { $changes.ValueName = $vn }
        } else {
            # Pre-filled -> only include a script if its text or language actually changed.
            $dl = & $sel 'cboEditDiscLang'
            $ds = [string](& $get 'txtEditDiscScript').Text
            if (((& $norm $ds) -ne (& $norm $origDisc)) -or ($dl -ne '(Unchanged)' -and $dl -ne $origDiscLang)) {
                $changes.DiscoveryScriptText = $ds
                if ($dl -ne '(Unchanged)') { $changes.DiscoveryScriptLanguage = $dl }
            }
            $rl = & $sel 'cboEditRemLang'
            $rs = [string](& $get 'txtEditRemScript').Text
            if (((& $norm $rs) -ne (& $norm $origRem)) -or ($rl -ne '(Unchanged)' -and $rl -ne $origRemLang)) {
                $changes.RemediationScriptText = $rs
                if ($rl -ne '(Unchanged)') { $changes.RemediationScriptLanguage = $rl }
            }
        }

        if ($changes.Count -eq 0) {
            (& $get 'txtEditErr').Text = 'No changes detected -- edit a field, or Cancel.'
            (& $get 'txtEditErr').Visibility = [System.Windows.Visibility]::Visible
            return
        }
        $global:__ccmEditSetting = @{ SettingType = $type; Changes = $changes }
        $dlg.DialogResult = $true
        $dlg.Close()
    })
    (& $get 'btnEditCancel').Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    if ([bool]$dlg.ShowDialog()) { return $global:__ccmEditSetting } else { return $null }
}

function Invoke-EditorEditSetting {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the setting update to the bg runspace; validated upstream.')]
    param([Parameter(Mandatory)][string]$ConfigurationItemName, [Parameter(Mandatory)][string]$SettingName, [Parameter(Mandatory)][string]$SettingType, [Parameter(Mandatory)][hashtable]$Changes)
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    $btnEditorEditSetting.IsEnabled = $false
    Add-LogLine ('Editor: updating setting "{0}" on "{1}"...' -f $SettingName, $ConfigurationItemName)
    Set-StatusText 'Updating setting...'
    $local = [hashtable]::Synchronized(@{ Done = $false; ErrorMsg = $null })
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript({
        param($CI, $Setting, $Type, $Changes, $State)
        try { Set-ConfigurationItemSetting -ConfigurationItemName $CI -SettingName $Setting -SettingType $Type -Changes $Changes }
        catch { Write-Log ('Editor: update setting failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($ConfigurationItemName).AddArgument($SettingName).AddArgument($SettingType).AddArgument($Changes).AddArgument($local)
    $handle = $ps.BeginInvoke()
    $script:SiteWriteHandles.Add($handle)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = @{ ps = $ps; handle = $handle; state = $local; ci = $ConfigurationItemName }
    $timer.Add_Tick({
        $i = $this.Tag
        if (-not $i.state.Done) { return }
        $this.Stop()
        try { [void]$i.ps.EndInvoke($i.handle) } catch { $null = $_ }
        try { $i.ps.Dispose() } catch { $null = $_ }
        $btnEditorEditSetting.IsEnabled = $true
        if ($i.state.ErrorMsg) {
            Add-LogLine ('Editor: update failed. {0}' -f $i.state.ErrorMsg)
            Set-StatusText 'Update failed.'
            return
        }
        Add-LogLine 'Editor: setting updated (CI re-versioned).'
        Set-StatusText 'Setting updated.'
        if ([string]$cboEditorCI.SelectedItem -eq [string]$i.ci) { Invoke-LoadEditorSettings -ConfigurationItemName $i.ci }
    })
    $timer.Start()
}

$btnEditorEditSetting.Add_Click({
    if (-not $script:IsConnectedFromBg) { Add-LogLine 'Editor: reload CIs first to connect.'; return }
    $ci = [string]$cboEditorCI.SelectedItem
    $row = $gridEditorSettings.SelectedItem
    if (-not $ci -or -not $row) { Add-LogLine 'Editor: select a CI and a setting first.'; return }
    $stype = [string]$row.SettingType
    if ($stype -notmatch '(?i)^(registry|script)') {
        Add-LogLine ('Editor: "{0}" is a {1} setting -- only Registry and Script settings can be edited here.' -f [string]$row.SettingName, $stype)
        return
    }
    $result = Show-EditSettingDialog -SettingName ([string]$row.SettingName) -TypeHint ([string]$row.SettingType) -Setting $row.__raw
    if (-not $result) { return }
    Invoke-EditorEditSetting -ConfigurationItemName $ci -SettingName ([string]$row.SettingName) -SettingType $result.SettingType -Changes $result.Changes
})

# =============================================================================
# Auditing (Phase D) view.
# =============================================================================
function Invoke-LoadAuditing {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts the auditing load to the bg runspace and arms a DispatcherTimer.')]
    param()
    if (-not $global:Prefs.SiteCode -or -not $global:Prefs.SMSProvider) {
        Add-LogLine 'Auditing: site code and SMS Provider must be set in Options first.'
        Set-StatusText 'Open Options to configure site code and SMS Provider, then refresh.'
        return
    }
    if (Test-BgBusy) { return }
    Initialize-BgRunspace
    Dispose-BgWork
    $script:BgState = [hashtable]::Synchronized(@{ Step = 'Connecting...'; Done = $false; Result = $null; ErrorMsg = $null })
    $btnRefresh.IsEnabled = $false
    $txtProgressTitle.Text = 'Auditing'
    $txtProgressStep.Text = 'Connecting...'
    $btnCancelWork.Visibility = [System.Windows.Visibility]::Collapsed
    $progressOverlay.Visibility = [System.Windows.Visibility]::Visible
    Set-StatusText 'Loading compliance + drift...'
    $siteCode = [string]$global:Prefs.SiteCode
    $smsProvider = [string]$global:Prefs.SMSProvider
    $catalogPath = Get-CmCatalogRoot
    $script:BgPowerShell = [powershell]::Create()
    $script:BgPowerShell.Runspace = $script:BgRunspace
    [void]$script:BgPowerShell.AddScript({
        param($SiteCode, $SMSProvider, $CatalogPath, $State)
        try {
            if (-not (Test-CMConnection)) {
                $State.Step = "Connecting to $SiteCode..."
                $ok = Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider
                if (-not $ok) { $State.ErrorMsg = "Failed to connect to site $SiteCode (provider $SMSProvider)."; return }
            }
            $hasCatalog = [bool]($CatalogPath -and (Test-Path -LiteralPath $CatalogPath))
            $State.Step = 'Computing drift...'
            $drift = if ($hasCatalog) { @(Get-DriftReport -CatalogPath $CatalogPath) } else { @() }
            $State.Step = 'Loading compliance summary...'
            $compliance = @(Get-ComplianceSummary)
            $State.Step = 'Checking evaluation freshness...'
            $freshness = @(Get-EvaluationFreshness)
            $State.Result = [pscustomobject]@{ Drift = $drift; Compliance = $compliance; Freshness = $freshness; HadCatalog = $hasCatalog }
        } catch { Write-Log ('Auditing load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'See the log file.' } finally { $State.Done = $true }
    }).AddArgument($siteCode).AddArgument($smsProvider).AddArgument($catalogPath).AddArgument($script:BgState)
    $script:BgInvokeHandle = $script:BgPowerShell.BeginInvoke()
    $script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:BgTimer.Add_Tick({
        if ($script:BgState) {
            $current = [string]$script:BgState.Step
            if ($txtProgressStep.Text -ne $current) { $txtProgressStep.Text = $current }
        }
        if ($script:BgState -and $script:BgState.Done) {
            $script:BgTimer.Stop()
            try { [void]$script:BgPowerShell.EndInvoke($script:BgInvokeHandle) } catch { $null = $_ }
            try { $script:BgPowerShell.Dispose() } catch { $null = $_ }
            $script:BgPowerShell = $null; $script:BgInvokeHandle = $null
            if ($script:BgState.ErrorMsg) {
                $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
                $btnRefresh.IsEnabled = $true; $script:IsConnectedFromBg = $false
                Add-LogLine ('Auditing load failed. {0}' -f $script:BgState.ErrorMsg)
                Set-StatusText 'Auditing load failed.'
                return
            }
            $script:IsConnectedFromBg = $true
            $res = $script:BgState.Result
            $script:AuditDrift = @($res.Drift)
            $stale = @{}
            foreach ($f in @($res.Freshness)) { $stale[('{0}|{1}' -f $f.Baseline, $f.Collection)] = [bool]$f.IsStale }
            $script:AuditCompliance = @(@($res.Compliance) | ForEach-Object {
                    $key = ('{0}|{1}' -f $_.Baseline, $_.Collection)
                    [pscustomobject]@{
                        Baseline    = $_.Baseline
                        Collection  = $_.Collection
                        Targeted    = $_.Targeted
                        Compliant   = $_.Compliant
                        Percent     = $_.CompliancePercent
                        Error       = $_.Error
                        Unknown     = $_.Unknown
                        LastSummary = (Format-CMDate $_.LastModified)
                        Stale       = if ($stale.ContainsKey($key) -and $stale[$key]) { 'Yes' } else { '' }
                    }
                })
            Update-Filter
            Update-StatusBarSummary
            Sync-FooterSite
            $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
            $btnRefresh.IsEnabled = $true
            $drifted = @($script:AuditDrift | Where-Object { $_.Status -eq 'Drifted' }).Count
            $catNote = if (-not $res.HadCatalog) { ' (drift skipped: set Catalog Path in Options)' } else { '' }
            Add-LogLine ('Auditing loaded: {0} drift rows ({1} drifted), {2} compliance rows.{3}' -f @($script:AuditDrift).Count, $drifted, @($script:AuditCompliance).Count, $catNote)
        }
    })
    $script:BgTimer.Start()
}

$btnAuditExport.Add_Click({
    $isDrift = ($tabAudit.SelectedIndex -eq 0)
    $rows = if ($isDrift) { $script:AuditDrift } else { $script:AuditCompliance }
    if (-not @($rows).Count) { Add-LogLine 'Auditing: nothing to export on this tab.'; return }
    $kind = if ($isDrift) { 'drift' } else { 'compliance' }
    $sfd = New-Object Microsoft.Win32.SaveFileDialog
    $sfd.Filter = 'CSV Files (*.csv)|*.csv'
    $sfd.FileName = ('CCM-{0}-{1}.csv' -f $kind, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $reportsDir = Resolve-CcmReportsFolder -ToolRoot $PSScriptRoot -Site $script:Site -Create
    $sfd.InitialDirectory = $reportsDir
    if ($sfd.ShowDialog() -eq $true) {
        try {
            [void](Export-ComplianceReport -Rows @($rows) -Path $sfd.FileName)
            Add-LogLine ('Exported {0} rows to {1}.' -f @($rows).Count, $sfd.FileName)
        } catch { Write-Log ('Export failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Export failed. See the log file.' }
    }
})

# The member loads run in their own background runspace, so that a refresh and a member load never wait for each other.
function Get-MemberRunspace {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Lazy-init of the member-load runspace; idempotent.')]
    param()
    if (-not $script:MemberRunspace -or $script:MemberRunspace.RunspaceStateInfo.State -ne 'Opened') {
        $script:MemberRunspace = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
    }
    return $script:MemberRunspace
}
function Invoke-LoadDirectMembers {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Posts a one-shot member fetch to the bg runspace.')]
    param([Parameter(Mandatory)][string]$CollectionID)

    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Direct members: select Refresh first to connect to the site.'
        return
    }

    # A new load discards the one that is still running. The load reads the members in ResourceID ranges in its own
    # background runspace (retry of transient faults, partial data and a note for a range that fails for good) and the
    # grid fills from a timer, so the window stays usable on a collection of 50,000 members.
    if ($script:MemberLoad) { $script:BgGraveyard = @(Stop-SuiteBgWork -Handle $script:MemberLoad -Discard -Graveyard $script:BgGraveyard); $script:MemberLoad = $null }
    $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    $gridDirectMembers.ItemsSource = $rows
    $collId = $CollectionID
    $script:MemberLoad = Start-SuiteBgWork -Runspace (Get-MemberRunspace) `
        -ArgumentList $CollectionID, $global:Prefs.SMSProvider, ('root\sms\site_' + $global:Prefs.SiteCode) `
        -ScriptBlock { param($State, $Id, $Provider, $Namespace) Read-SuiteCollectionMember -State $State -CollectionId $Id -ComputerName $Provider -Namespace $Namespace } `
        -OnItem {
            param($chunk, $state)
            if ([string]$gridDirectMembers.Tag -ne [string]$state['CollectionId']) { return }
            foreach ($m in $chunk) { $state['Rows'].Add($m) }
            Set-StatusText ([string]$state['Progress'])
        } `
        -OnDone {
            param($state)
            foreach ($note in @($state['Notes'])) { Add-LogLine ('Direct members: {0}' -f $note) }
            if ($state['Error']) { Write-Log ('Direct members load failed: {0}' -f $state['Error']) -Level ERROR -Quiet; Add-LogLine 'Direct members load failed. See the log file.'; return }
            if ($state['Cancelled']) { return }
            if ([string]$gridDirectMembers.Tag -eq [string]$state['CollectionId']) {
                Add-LogLine ('Loaded {0} direct members for {1}.' -f $state['Rows'].Count, $state['CollectionId'])
            }
        }
    # The callbacks read their context from the state of the work (they run on the UI thread, in this script's scope).
    $script:MemberLoad.State['Rows'] = $rows
    $script:MemberLoad.State['CollectionId'] = $collId
}
$btnRefresh.Add_Click({ Invoke-Refresh })

# =============================================================================
# WQL editor wiring (validate / preview / add / update / remove).
# =============================================================================
$btnValidateWql.Add_Click({
    $wql = ([string]$txtWqlEditor.Text).Trim()
    if (-not $wql) {
        $txtWqlValidation.Text = 'Enter a WQL query first.'
        return
    }
    try {
        $result = Invoke-SiteAction -ReadOnly -Title 'Validate Query' -Message 'Checking the query on the site...' -ArgumentList $wql -ScriptBlock {
            param($State, $Wql)
            $State['Result'] = Test-WqlQuery -QueryExpression $Wql
        }
    }
    catch [System.OperationCanceledException] {
        $txtWqlValidation.Text = 'Validate cancelled. Nothing was changed.'
        return
    } catch {
        Write-Log ('Validate failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet
        $txtWqlValidation.Text = 'Validate failed. See the log file.'
        Add-LogLine $txtWqlValidation.Text
        return
    }
    if ($result.IsValid) {
        $txtWqlValidation.Text = ('OK: query parses ({0} {1} returned).' -f $result.ResultCount, $(if ($result.ResultCount -eq 1) { 'row' } else { 'rows' }))
    } else {
        $txtWqlValidation.Text = [string]$result.ErrorMessage
    }
    Add-LogLine ('WQL validate: {0}' -f $txtWqlValidation.Text)
})

# The preview of a query opens a window with the returned rows in a grid, read only. The query runs in a runspace of its own, so
# Cancel can end a long query without dropping the connection of the main background runspace. The window shows at most 200 rows
# and says how many the query returned.
function Show-WqlPreviewDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show; reads as a single action.')]
    param([Parameter(Mandatory)][string]$Wql)

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Preview Results"
    Width="900" Height="520" MinWidth="560" MinHeight="320"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,16,20,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock x:Name="txtSummary" Grid.Row="0" FontSize="13" TextWrapping="Wrap" Text="Running the query on the site..."/>
        <ProgressBar x:Name="barRunning" Grid.Row="1" Height="4" Margin="0,8,0,0" IsIndeterminate="True"/>
        <DataGrid x:Name="gridPreview" ToolTip="The first 200 rows that the query returns from the site." Grid.Row="2" Margin="0,12,0,0" IsReadOnly="True" AutoGenerateColumns="True"
                  CanUserAddRows="False" CanUserDeleteRows="False" SelectionMode="Single" SelectionUnit="FullRow"
                  HeadersVisibility="Column" GridLinesVisibility="Horizontal" RowHeaderWidth="0" FontSize="11"
                  Background="{DynamicResource MahApps.Brushes.ThemeBackground}"
                  Foreground="{DynamicResource MahApps.Brushes.ThemeForeground}"
                  BorderBrush="{DynamicResource MahApps.Brushes.Gray8}" BorderThickness="1"
                  HorizontalGridLinesBrush="{DynamicResource MahApps.Brushes.Gray8}"/>
        <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="btnCancel" ToolTip="Stop the running query, or close the dialog when the query has ended." Content="Cancel" Style="{StaticResource DialogButton}"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $txtSummary  = $dlg.FindName('txtSummary')
    $barRunning  = $dlg.FindName('barRunning')
    $gridPreview = $dlg.FindName('gridPreview')
    $btnCancel   = $dlg.FindName('btnCancel')

    $wqlStatus   = $txtWqlValidation
    $siteCode    = [string]$global:Prefs.SiteCode
    $smsProvider = [string]$global:Prefs.SMSProvider
    $limit       = 200
    $state = [hashtable]::Synchronized(@{ Done = $false; Result = $null; ErrorMsg = $null; Cancelled = $false })
    $rs = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($Wql, $SiteCode, $SMSProvider, $Limit, $State)
        try {
            if (-not (Connect-CMSite -SiteCode $SiteCode -SMSProvider $SMSProvider)) { $State.ErrorMsg = 'The connection to the site failed. See the log file.'; return }
            $State.Result = Invoke-WqlPreview -QueryExpression $Wql -MaxResults $Limit
        }
        catch { Write-Log ('WQL preview failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; $State.ErrorMsg = 'The preview failed. See the log file.' }
        finally { $State.Done = $true }
    }).AddArgument($Wql).AddArgument($siteCode).AddArgument($smsProvider).AddArgument($limit).AddArgument($state)
    $handle = $ps.BeginInvoke()

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(120)
    $finish = {
        $barRunning.Visibility = [System.Windows.Visibility]::Collapsed
        $btnCancel.Content = 'Close'
    }.GetNewClosure()
    $timer.Add_Tick({
        if (-not $state.Done) { return }
        $timer.Stop()
        try { [void]$ps.EndInvoke($handle) } catch { $null = $_ }
        try { $ps.Dispose() } catch { $null = $_ }
        Close-SuiteBgRunspace -Runspace $rs
        & $finish
        $r = $state.Result
        if ($state.ErrorMsg -or ($r -and -not $r.IsValid)) {
            $msg = if ($state.ErrorMsg) { $state.ErrorMsg } else { $r.ErrorMessage }
            $txtSummary.Text = [string]$msg
            Add-LogLine ('WQL preview failed. {0}' -f $msg)
            return
        }
        $total = [int]$r.TotalCount
        $rows = @($r.Rows)
        $table = New-Object System.Data.DataTable
        foreach ($c in @($r.Columns)) { [void]$table.Columns.Add([string]$c, [string]) }
        foreach ($row in $rows) {
            $dr = $table.NewRow()
            foreach ($c in @($r.Columns)) { $dr[[string]$c] = [string]$row.$c }
            [void]$table.Rows.Add($dr)
        }
        $gridPreview.ItemsSource = $table.DefaultView
        $word = if ($total -eq 1) { 'row' } else { 'rows' }
        $txtSummary.Text = if ($total -eq 0) { 'The query returned no rows.' } elseif ($rows.Count -lt $total) { ('Showing {0} of {1} {2}.' -f $rows.Count, $total, $word) } else { ('Showing {0} of {0} {1}.' -f $total, $word) }
        Add-LogLine ('WQL preview: {0}' -f $txtSummary.Text)
        $wqlStatus.Text = ('Preview: {0} {1} returned.' -f $total, $word)
    }.GetNewClosure())
    $btnCancel.Add_Click({
        if (-not $state.Done -and -not $state.Cancelled) {
            $state.Cancelled = $true
            $timer.Stop()
            try { [void]$ps.BeginStop($null, $null) } catch { $null = $_ }
            Close-SuiteBgRunspace -Runspace $rs
            & $finish
            $txtSummary.Text = 'The preview was cancelled.'
            Add-LogLine 'WQL preview cancelled.'
            return
        }
        $dlg.Close()
    }.GetNewClosure())
    $dlg.Add_Closing({
        if (-not $state.Done -and -not $state.Cancelled) {
            $state.Cancelled = $true
            $timer.Stop()
            try { [void]$ps.BeginStop($null, $null) } catch { $null = $_ }
            Close-SuiteBgRunspace -Runspace $rs
        }
    }.GetNewClosure())
    # Escape does what the button does: it cancels a running query, and it closes the window when the query has ended.
    $dlg.Add_PreviewKeyDown({
        if ($_.Key -eq [System.Windows.Input.Key]::Escape) { $_.Handled = $true; $btnCancel.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    }.GetNewClosure())
    $timer.Start()
    [void]$dlg.ShowDialog()
}

$btnPreviewWql.Add_Click({
    $wql = ([string]$txtWqlEditor.Text).Trim()
    if (-not $wql) {
        $txtWqlValidation.Text = 'Enter a WQL query first.'
        return
    }
    if (-not $script:IsConnectedFromBg) {
        $txtWqlValidation.Text = 'Select Refresh first to connect to the site.'
        return
    }
    Show-WqlPreviewDialog -Wql $wql
})

# =============================================================================
# Site changes off the UI thread (Q-143)
# =============================================================================
# A change to the site runs in a runspace of its own behind the work dialog of SuiteCommon (Invoke-SuiteUiWork). The
# dialog has Cancel. A call that changes the site is never stopped in the middle: when Cancel comes after the call
# started, the call is not stopped. This function does not know the outcome: the caller reports what changed from the
# real result. -ReadOnly work is dropped at once on Cancel.
$script:SiteActionRunspace = $null

function Invoke-SiteAction {
    # Runs one site call in the background and returns what the script block put in State['Result']. A failure and a
    # cancel that stopped the call before it started are thrown. A cancel is an OperationCanceledException, so that
    # the caller shows the cancel text and not its failure text. Any other exception is a failure.
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @(),
        [switch]$ReadOnly,
        $Owner = $window
    )
    if (-not $script:SiteActionRunspace -or $script:SiteActionRunspace.RunspaceStateInfo.State -ne 'Opened') {
        $script:SiteActionRunspace = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
    }
    $work = Invoke-SuiteUiWork -Owner $Owner -Runspace $script:SiteActionRunspace -Title $Title -Message $Message `
        -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList -ReadOnly:$ReadOnly `
        -SiteCode ([string]$global:Prefs.SiteCode) -SMSProvider ([string]$global:Prefs.SMSProvider)
    if ($work.Abandoned -or $work.State['Cancelled']) {
        # Dropped read-only work, and a Cancel while the connection was made, had not reached the site. A write that was
        # dropped because the window closed can have changed the site, so the text does not say that nothing changed.
        $cancelText = if ($work.Abandoned -and ($ReadOnly -or $work.NoSiteChange)) { 'Cancelled. Nothing was changed.' }
        elseif ($work.Abandoned) { 'The window closed before the call ended. The result is not known. Check the site before you try again.' }
        else { 'Cancelled before the call to the site. Nothing was changed.' }
        Add-LogLine ('{0}: {1}' -f $Title, $cancelText)
        throw (New-Object System.OperationCanceledException($cancelText))
    }
    if ($work.Error) { throw $work.Error }
    if ($work.CancelRequested -and -not $ReadOnly) {
        Add-LogLine ('{0}: Cancel was selected after the call to the site started. The call was not stopped.' -f $Title)
    }
    return $work.Result
}

$btnAddRule.Add_Click({
    $coll = $script:WqlSelectedCollection
    $name = ([string]$txtRuleName.Text).Trim()
    $wql  = ([string]$txtWqlEditor.Text).Trim()
    if (-not $coll -or -not $name -or -not $wql) {
        $txtWqlValidation.Text = 'Select a collection and enter rule name + WQL.'
        return
    }
    try {
        [void](Invoke-SiteAction -Title 'Add Rule' -Message 'Adding the query rule...' -ArgumentList ([string]$coll.CollectionID), $name, $wql -ScriptBlock {
                param($State, $CollectionId, $Name, $Wql)
                Add-QueryRule -CollectionId $CollectionId -RuleName $Name -QueryExpression $Wql
            })
        Add-LogLine ('Added rule "{0}" to collection {1}.' -f $name, $coll.Name)
        Invoke-Refresh
    } catch [System.OperationCanceledException] {
        $txtWqlValidation.Text = 'Cancelled. See the log for what was changed.'
    } catch {
        Write-Log ('Add rule failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet
        $txtWqlValidation.Text = 'Add rule failed. See the log file.'
        Add-LogLine $txtWqlValidation.Text
    }
})

$btnUpdateRule.Add_Click({
    $coll = $script:WqlSelectedCollection
    $name = ([string]$txtRuleName.Text).Trim()
    $wql  = ([string]$txtWqlEditor.Text).Trim()
    if (-not $coll -or -not $name -or -not $wql) {
        $txtWqlValidation.Text = 'Select a collection and a rule, and enter updated WQL.'
        return
    }
    $oldName = [string]$lstWqlRules.SelectedItem
    if (-not $oldName) { $oldName = $name }
    try {
        [void](Invoke-SiteAction -Title 'Update Rule' -Message 'Replacing the query rule...' -ArgumentList ([string]$coll.CollectionID), $oldName, $name, $wql -ScriptBlock {
                param($State, $CollectionId, $OldName, $NewName, $Wql)
                Update-QueryRule -CollectionId $CollectionId -OldRuleName $OldName -NewRuleName $NewName -NewQueryExpression $Wql
            })
        Add-LogLine ('Updated rule "{0}" -> "{1}" on collection {2}.' -f $oldName, $name, $coll.Name)
        Invoke-Refresh
    } catch [System.OperationCanceledException] {
        $txtWqlValidation.Text = 'Cancelled. See the log for what was changed.'
    } catch {
        Write-Log ('Update rule failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet
        $txtWqlValidation.Text = 'Update rule failed. See the log file.'
        Add-LogLine $txtWqlValidation.Text
    }
})

$btnRemoveRule.Add_Click({
    $coll = $script:WqlSelectedCollection
    $name = [string]$lstWqlRules.SelectedItem
    if (-not $coll -or -not $name) {
        $txtWqlValidation.Text = 'Select a collection and a rule to remove.'
        return
    }
    if (-not (Show-ConfirmDialog -Title 'Remove Rule' -Message ("Remove query rule '$name' from '$($coll.Name)'?") -Owner $window)) {
        return
    }
    try {
        [void](Invoke-SiteAction -Title 'Remove Rule' -Message 'Removing the query rule...' -ArgumentList ([string]$coll.CollectionID), $name -ScriptBlock {
                param($State, $CollectionId, $Name)
                Remove-QueryRule -CollectionId $CollectionId -RuleName $Name
            })
        Add-LogLine ('Removed rule "{0}" from collection {1}.' -f $name, $coll.Name)
        Invoke-Refresh
    } catch [System.OperationCanceledException] {
        $txtWqlValidation.Text = 'Cancelled. See the log for what was changed.'
    } catch {
        Write-Log ('Remove rule failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet
        $txtWqlValidation.Text = 'Remove rule failed. See the log file.'
        Add-LogLine $txtWqlValidation.Text
    }
})

# =============================================================================
# Templates wiring (Copy to WQL Editor / Apply to Collection).
# =============================================================================
$btnCopyToWqlEditor.Add_Click({
    if (-not $script:CurrentTemplate -or -not $script:CurrentTemplateExpanded) {
        Add-LogLine 'Copy to WQL Editor: select a template first.'
        return
    }
    Set-ActiveView -View 'WQL Editor'
    $txtRuleName.Text  = [string]$script:CurrentTemplate.Name
    $txtWqlEditor.Text = [string]$script:CurrentTemplateExpanded
    $txtWqlValidation.Text = 'Template loaded into editor. Pick target collection and Validate / Add Rule.'
    Add-LogLine ('Loaded template "{0}" into the WQL Editor.' -f $script:CurrentTemplate.Name)
})

$btnApplyTemplate.Add_Click({
    if (Show-ApplyTemplateDialog) { Invoke-Refresh }
})

# =============================================================================
# Per-action modal dialogs (theme-honoring, drag-fallback installed).
# =============================================================================

function Show-NewCollectionDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param()

    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'New Collection: select Refresh first to connect to the site.'
        return $false
    }

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="New Collection"
    Width="540" SizeToContent="Height"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ResizeMode="NoResize"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <Style TargetType="ComboBoxItem" BasedOn="{StaticResource MahApps.Styles.ComboBoxItem}">
                <Style.Triggers>
                    <Trigger Property="IsHighlighted" Value="True">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Accent}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,16,20,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0">
            <TextBlock Text="Name" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBox x:Name="txtName" ToolTip="Enter the name of the new device collection." FontSize="12" Padding="6,4,6,4"
                     Controls:TextBoxHelper.Watermark="Example: Workstations - Pilot Ring"/>

            <TextBlock Text="Limiting Collection" FontSize="11" FontWeight="Bold" Margin="0,12,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" BorderThickness="1"
                        BorderBrush="{DynamicResource MahApps.Brushes.Gray8}"
                        Background="{DynamicResource MahApps.Brushes.ThemeBackground}"
                        Padding="8,5,8,5" Margin="0,0,8,0">
                    <TextBlock x:Name="txtLimiting" FontSize="12" Text="(none)"
                               Foreground="{DynamicResource MahApps.Brushes.Gray1}"
                               VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                </Border>
                <Button x:Name="btnPickLimiting" Grid.Column="1" Content="Browse..."
                        Style="{StaticResource DialogButton}" Margin="0"
                        ToolTip="Pick the limiting collection from the folder tree."/>
            </Grid>

            <TextBlock Text="Comment" FontSize="11" FontWeight="Bold" Margin="0,12,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBox x:Name="txtComment" ToolTip="Enter an optional comment for the collection." FontSize="12" Padding="6,4,6,4"
                     Controls:TextBoxHelper.Watermark="Optional"/>

            <TextBlock Text="Refresh Type" FontSize="11" FontWeight="Bold" Margin="0,12,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <ComboBox x:Name="cboRefresh" ToolTip="Select how the membership of the collection is updated." FontSize="12">
                <ComboBoxItem Content="Manual"/>
                <ComboBoxItem Content="Periodic"/>
                <ComboBoxItem Content="Continuous"/>
                <ComboBoxItem Content="Both" IsSelected="True"/>
            </ComboBox>
        </StackPanel>
        <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
            <Button x:Name="btnOk"     Content="Create" ToolTip="Create the device collection on the site." Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
            <Button x:Name="btnCancel" ToolTip="Close the dialog and create no collection." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0"        IsCancel="True"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $txtName        = $dlg.FindName('txtName')
    $txtLimiting    = $dlg.FindName('txtLimiting')
    $btnPickLimiting= $dlg.FindName('btnPickLimiting')
    $txtComment     = $dlg.FindName('txtComment')
    $cboRefresh     = $dlg.FindName('cboRefresh')
    $btnOk          = $dlg.FindName('btnOk')
    $btnCancel      = $dlg.FindName('btnCancel')

    $script:NewLimiting = $script:Collections | Where-Object { $_.Name -eq 'All Systems' } | Select-Object -First 1
    if ($script:NewLimiting) {
        $txtLimiting.Text = ('{0}  ({1})' -f $script:NewLimiting.Name, $script:NewLimiting.CollectionID)
    }
    $btnPickLimiting.Add_Click({
        $picked = Show-CollectionPickerDialog -Owner $window -Collections $script:Collections -Folders $script:Folders -Title 'Pick Limiting Collection'
        if ($picked) {
            $script:NewLimiting = $picked
            $txtLimiting.Text = ('{0}  ({1})' -f $picked.Name, $picked.CollectionID)
        }
    })

    $script:NewCollResult = $false
    $btnOk.Add_Click({
        $name = ([string]$txtName.Text).Trim()
        $lim  = $script:NewLimiting
        if (-not $name -or -not $lim) {
            Add-LogLine 'New Collection: name and limiting collection are required.'
            return
        }
        $rt = if ($cboRefresh.SelectedItem) { [string]$cboRefresh.SelectedItem.Content } else { 'Both' }
        try {
            $params = @{
                Name                   = $name
                LimitingCollectionName = $lim.Name
                RefreshType            = $rt
            }
            if ($txtComment.Text) { $params['Comment'] = ([string]$txtComment.Text) }
            [void](Invoke-SiteAction -Owner $dlg -Title 'New Collection' -Message ('Creating collection {0}...' -f $name) -ArgumentList $params -ScriptBlock {
                    param($State, $Values)
                    New-ManagedCollection @Values | Out-Null
                })
            Add-LogLine ('Created collection "{0}" (limiting: {1}, refresh: {2}).' -f $name, $lim.Name, $rt)
            $script:NewCollResult = $true
            $dlg.DialogResult = $true
            $dlg.Close()
        } catch [System.OperationCanceledException] {
            $null = $_
        } catch {
            Write-Log ('New Collection failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'New Collection failed. See the log file.'
        }
    })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    [void]$dlg.ShowDialog()
    return $script:NewCollResult
}

function Show-CopyCollectionDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param([Parameter(Mandatory)]$Source)

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Copy Collection"
    Width="520" SizeToContent="Height"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ResizeMode="NoResize"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,16,20,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0">
            <TextBlock Text="Source" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBlock x:Name="txtSource" FontSize="13" FontWeight="SemiBold"/>
        </StackPanel>
        <StackPanel Grid.Row="1" Margin="0,16,0,0">
            <TextBlock Text="New Name" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBox x:Name="txtNewName" ToolTip="Enter the name of the copy." FontSize="12" Padding="6,4,6,4"
                     Controls:TextBoxHelper.Watermark="Name of the new collection"/>
        </StackPanel>
        <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
            <Button x:Name="btnOk"     Content="Copy" ToolTip="Create a copy of the source collection with the new name."   Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
            <Button x:Name="btnCancel" ToolTip="Close the dialog and copy nothing." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $txtSource  = $dlg.FindName('txtSource')
    $txtNewName = $dlg.FindName('txtNewName')
    $btnOk      = $dlg.FindName('btnOk')
    $btnCancel  = $dlg.FindName('btnCancel')

    $txtSource.Text  = ('{0} ({1})' -f $Source.Name, $Source.CollectionID)
    $txtNewName.Text = ('Copy of ' + $Source.Name)

    $script:CopyCollResult = $false
    $btnOk.Add_Click({
        $newName = ([string]$txtNewName.Text).Trim()
        if (-not $newName) { Add-LogLine 'Copy: new name is required.'; return }
        try {
            [void](Invoke-SiteAction -Owner $dlg -Title 'Copy Collection' -Message ('Copying to {0}...' -f $newName) -ArgumentList ([string]$Source.CollectionID), $newName -ScriptBlock {
                    param($State, $SourceId, $NewName)
                    Copy-ManagedCollection -SourceCollectionId $SourceId -NewName $NewName | Out-Null
                })
            Add-LogLine ('Copied "{0}" -> "{1}".' -f $Source.Name, $newName)
            $script:CopyCollResult = $true
            $dlg.DialogResult = $true
            $dlg.Close()
        } catch [System.OperationCanceledException] {
            $null = $_
        } catch {
            Write-Log ('Copy failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Copy failed. See the log file.'
        }
    })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    [void]$dlg.ShowDialog()
    return $script:CopyCollResult
}

# Add and remove of direct members run in the background too: a runspace of its own for the dialog, one write at a time, the
# dialog buttons off while it runs. The window never waits for a Configuration Manager call. Kind is 'Add' or 'Remove'.
function Start-DirectMemberWrite {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Starts ephemeral background work that the user asked for with a button.')]
    param(
        [Parameter(Mandatory)][hashtable]$DlgState,
        [Parameter(Mandatory)][ValidateSet('Add', 'Remove')][string]$Kind,
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][object[]]$Argument,
        [Parameter(Mandatory)]$Button,
        [Parameter(Mandatory)][scriptblock]$OnDone,
        [hashtable]$Context = @{}
    )
    if ($DlgState.Write) { return }
    if (-not $DlgState.WriteRunspace -or $DlgState.WriteRunspace.RunspaceStateInfo.State -ne 'Opened') {
        $DlgState.WriteRunspace = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
    }
    $work = if ($Kind -eq 'Add') {
        {
            param($State, $Provider, $Site, $CollectionId, $Name)
            if (-not (Test-CMConnection)) { if (-not (Connect-CMSite -SiteCode $Site -SMSProvider $Provider)) { throw 'The background session could not connect to the site.' } }
            # Close during the connection asks the write to stop: no member is added after it.
            if ($State['Cancel']) { throw (New-Object System.OperationCanceledException('The member add was cancelled before the call to the site.')) }
            $State['Result'] = [bool](Add-DirectMember -CollectionId $CollectionId -DeviceName $Name)
        }
    } else {
        {
            param($State, $Provider, $Site, $CollectionId, $Ids)
            if (-not (Test-CMConnection)) { if (-not (Connect-CMSite -SiteCode $Site -SMSProvider $Provider)) { throw 'The background session could not connect to the site.' } }
            $done = New-Object System.Collections.ArrayList
            foreach ($id in $Ids) {
                if ($State['Cancel']) { break }
                try { Remove-DirectMember -CollectionId $CollectionId -ResourceId ([int]$id); [void]$done.Add([int]$id) }
                catch { [void]$State['Notes'].Add(('{0}|{1}' -f $id, $_.Exception.Message)) }
            }
            $State['Result'] = @($done)
        }
    }
    foreach ($b in @($Button)) { $b.IsEnabled = $false }
    $DlgState.Write = Start-SuiteBgWork -Runspace $DlgState.WriteRunspace -ScriptBlock $work -OnDone $OnDone `
        -ArgumentList (@([string]$global:Prefs.SMSProvider, [string]$global:Prefs.SiteCode, $CollectionId) + $Argument)
    $DlgState.Write.State['Context'] = $Context
    $DlgState.Write.State['Button'] = @($Button)
}
function Show-EditMembershipDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param([Parameter(Mandatory)]$Collection)

    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Edit Membership: select Refresh first to connect to the site.'
        return $false
    }

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Edit Membership"
    Width="720" Height="540"
    MinWidth="640" MinHeight="480"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!--DIALOG_BUTTON_STYLES-->
            <Style x:Key="MemberRowStyle" TargetType="DataGridRow" BasedOn="{StaticResource MahApps.Styles.DataGridRow}">
                <Style.Triggers>
                    <Trigger Property="IsSelected" Value="True">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Accent}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
            <Style x:Key="MemberCellStyle" TargetType="DataGridCell" BasedOn="{StaticResource MahApps.Styles.DataGridCell}">
                <Style.Triggers>
                    <Trigger Property="IsSelected" Value="True">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="16,12,16,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock x:Name="txtCollName" FontSize="14" FontWeight="SemiBold" Margin="0,0,0,12"/>

        <DataGrid x:Name="gridMembers" ToolTip="The members of the collection, including members from query and include rules." Grid.Row="1" AutoGenerateColumns="False"
                  CanUserAddRows="False" CanUserDeleteRows="False" IsReadOnly="True"
                  SelectionMode="Extended" SelectionUnit="FullRow"
                  Background="{DynamicResource MahApps.Brushes.ThemeBackground}"
                  Foreground="{DynamicResource MahApps.Brushes.ThemeForeground}"
                  RowStyle="{StaticResource MemberRowStyle}" CellStyle="{StaticResource MemberCellStyle}"
                  RowHeaderWidth="0" BorderThickness="0" FontSize="11">
            <DataGrid.Columns>
                <DataGridTextColumn Header="Name"        Width="2*" Binding="{Binding Name}"/>
                <DataGridTextColumn Header="Resource ID" Width="120" Binding="{Binding ResourceID}"><DataGridTextColumn.HeaderStyle><Style TargetType="DataGridColumnHeader" BasedOn="{StaticResource MahApps.Styles.DataGridColumnHeader}"><Setter Property="ToolTip" Value="The ID that ConfigMgr gives to the device resource."/></Style></DataGridTextColumn.HeaderStyle></DataGridTextColumn>
                <DataGridTextColumn Header="Domain"      Width="*"  Binding="{Binding Domain}"/>
            </DataGrid.Columns>
        </DataGrid>

        <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,12,0,0">
            <TextBox x:Name="txtAddDevice" ToolTip="Enter the name of the device to add as a direct member." Width="240" FontSize="12" Padding="6,4,6,4"
                     Controls:TextBoxHelper.Watermark="Device name"/>
            <Button x:Name="btnAddDevice" ToolTip="Add the device as a direct member of the collection."    Content="Add Direct Member"  Style="{StaticResource DialogButton}" Margin="8,0,0,0" MinWidth="160"/>
            <Button x:Name="btnRemoveSel" ToolTip="Remove the selected devices from the direct members."    Content="Remove Selected"    Style="{StaticResource DialogButton}" Margin="8,0,0,0" MinWidth="140"/>
            <Button x:Name="btnReloadMembers" ToolTip="Reload the members of the collection from the site." Content="Reload"            Style="{StaticResource DialogButton}" Margin="8,0,0,0" MinWidth="100"/>
        </StackPanel>

        <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
            <Button x:Name="btnClose" ToolTip="Close the dialog." Content="Close" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $txtCollName     = $dlg.FindName('txtCollName')
    $gridMembers     = $dlg.FindName('gridMembers')
    $txtAddDevice    = $dlg.FindName('txtAddDevice')
    $btnAddDevice    = $dlg.FindName('btnAddDevice')
    $btnRemoveSel    = $dlg.FindName('btnRemoveSel')
    $btnReloadMembers = $dlg.FindName('btnReloadMembers')
    $btnClose        = $dlg.FindName('btnClose')

    $txtCollName.Text = ('Direct Members: {0} ({1})' -f $Collection.Name, $Collection.CollectionID)

    # The member list loads in the background (own runspace, ResourceID ranges, retry, cancel on close). The window never
    # waits for a Configuration Manager call. The state lives in a hashtable so that the handlers can change it.
    $dlgState = @{ Load = $null; Runspace = $null; Write = $null; WriteRunspace = $null; CloseRequested = $false }
    $reload = {
        try {
            if ($dlgState.Load) { $null = Stop-SuiteBgWork -Handle $dlgState.Load -Discard }
            if (-not $dlgState.Runspace -or $dlgState.Runspace.RunspaceStateInfo.State -ne 'Opened') {
                $dlgState.Runspace = New-SuiteBgRunspace -ModulePath (Join-Path $PSScriptRoot 'Module\CCMCommon.psd1') -LogPath $script:ToolLogPath
            }
            $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
            $gridMembers.ItemsSource = $rows
            $btnReloadMembers.IsEnabled = $false
            $dlgState.Load = Start-SuiteBgWork -Runspace $dlgState.Runspace `
                -ArgumentList $Collection.CollectionID, $global:Prefs.SMSProvider, ('root\sms\site_' + $global:Prefs.SiteCode) `
                -ScriptBlock { param($State, $Id, $Provider, $Namespace) Read-SuiteCollectionMember -State $State -CollectionId $Id -ComputerName $Provider -Namespace $Namespace } `
                -OnItem { param($chunk, $state) foreach ($m in $chunk) { $state['Rows'].Add($m) } } `
                -OnDone {
                    param($state)
                    $state['Button'].IsEnabled = $true
                    foreach ($note in @($state['Notes'])) { Add-LogLine ('Edit Membership: {0}' -f $note) }
                    if ($state['Error']) { Write-Log ('Edit Membership: load failed: {0}' -f $state['Error']) -Level ERROR -Quiet; Add-LogLine 'Edit Membership: load failed. See the log file.' }
                }
            $dlgState.Load.State['Rows'] = $rows
            $dlgState.Load.State['Button'] = $btnReloadMembers
        } catch {
            $btnReloadMembers.IsEnabled = $true
            Write-Log ('Edit Membership: load failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Edit Membership: load failed. See the log file.'
        }
    }
    & $reload
    # A member write in progress is never stopped in the middle. Close asks the write to stop after the call that runs
    # now, and the dialog closes when the write has reported what it changed.
    $dlg.Add_Closing({
        param($s, $e)
        $null = $s
        if (-not $dlgState.Write) { return }
        $e.Cancel = $true
        if ($dlgState.CloseRequested) { return }
        $dlgState.CloseRequested = $true
        $dlgState.Write.State['Cancel'] = $true
        Add-LogLine 'Edit Membership: the dialog closes when the member change ends. The call that runs now finishes; no further member is changed.'
    })
    $dlg.Add_Closed({
        if ($dlgState.Load) { $null = Stop-SuiteBgWork -Handle $dlgState.Load -Discard }
        Close-SuiteBgRunspace -Runspace $dlgState.Runspace
        Close-SuiteBgRunspace -Runspace $dlgState.WriteRunspace
    })

    $btnAddDevice.Add_Click({
        $name = ([string]$txtAddDevice.Text).Trim()
        if (-not $name) { return }
        Start-DirectMemberWrite -DlgState $dlgState -Kind 'Add' -CollectionId $Collection.CollectionID -Argument @($name) -Button @($btnAddDevice, $btnRemoveSel, $btnReloadMembers) -Context @{ Name = $name; CollectionName = $Collection.Name; Reload = $reload; DlgState = $dlgState; Input = $txtAddDevice; Dialog = $dlg } -OnDone {
            param($state)
            $ctx = $state['Context']
            foreach ($b in $state['Button']) { $b.IsEnabled = $true }
            $ctx.DlgState.Write = $null
            if ($state['Error']) { Write-Log ('Add direct member failed: {0}' -f $state['Error']) -Level ERROR -Quiet; Add-LogLine 'Add direct member failed. See the log file.'; if ($ctx.DlgState.CloseRequested) { $ctx.Dialog.Close() }; return }
            if ($state['Cancelled']) { Add-LogLine ('Add direct member cancelled: "{0}" was not added.' -f $ctx.Name); if ($ctx.DlgState.CloseRequested) { $ctx.Dialog.Close() }; return }
            if ($state['Result']) {
                Add-LogLine ('Added "{0}" to {1}.' -f $ctx.Name, $ctx.CollectionName)
                $ctx.Input.Text = ''
                & $ctx.Reload
            } else {
                Add-LogLine ('Add direct member: no device was added for "{0}". The name must match one device exactly, and the site lookup must work. See the log for the reason.' -f $ctx.Name)
            }
            if ($ctx.DlgState.CloseRequested) { $ctx.Dialog.Close() }
        }
    })

    $btnRemoveSel.Add_Click({
        $rows = @($gridMembers.SelectedItems)
        if (@($rows).Count -eq 0) { return }
        if (-not (Show-ConfirmDialog -Title 'Remove Members' -Message ("Remove $(@($rows).Count) selected member(s) from $($Collection.Name)?") -Owner $window)) {
            return
        }
        $names = @{}
        foreach ($r in $rows) { $names[[string][int]$r.ResourceID] = [string]$r.Name }
        Start-DirectMemberWrite -DlgState $dlgState -Kind 'Remove' -CollectionId $Collection.CollectionID -Argument @(,@($rows | ForEach-Object { [int]$_.ResourceID })) -Button @($btnAddDevice, $btnRemoveSel, $btnReloadMembers) -Context @{ Names = $names; CollectionName = $Collection.Name; Reload = $reload; DlgState = $dlgState; Dialog = $dlg } -OnDone {
            param($state)
            $ctx = $state['Context']
            foreach ($b in $state['Button']) { $b.IsEnabled = $true }
            $ctx.DlgState.Write = $null
            if ($state['Error']) { Write-Log ('Remove failed: {0}' -f $state['Error']) -Level ERROR -Quiet; Add-LogLine 'Remove failed. See the log file.'; if ($ctx.DlgState.CloseRequested) { $ctx.Dialog.Close() } else { & $ctx.Reload }; return }
            foreach ($id in @($state['Result'])) { Add-LogLine ('Removed "{0}" (ResourceID {1}) from {2}.' -f $ctx.Names[[string]$id], $id, $ctx.CollectionName) }
            foreach ($note in @($state['Notes'])) { $p = ([string]$note) -split '\|', 2; Write-Log ('Remove failed for ResourceID {0}: {1}' -f $p[0], $p[1]) -Level ERROR -Quiet; Add-LogLine ('Remove failed for ResourceID {0}. See the log file.' -f $p[0]) }
            if ($state['Cancel']) {
                # String-keyed sets, built once: the members of a large removal are not converted again for each ID.
                $doneSet = New-Object 'System.Collections.Generic.HashSet[string]'
                foreach ($id in @($state['Result'])) { [void]$doneSet.Add([string]$id) }
                $failedSet = New-Object 'System.Collections.Generic.HashSet[string]'
                foreach ($note in @($state['Notes'])) { [void]$failedSet.Add((([string]$note) -split '\|', 2)[0]) }
                $left = @($ctx.Names.Keys | Where-Object { -not $doneSet.Contains([string]$_) -and -not $failedSet.Contains([string]$_) })
                if ($left.Count) { Add-LogLine ('Remove cancelled: {0} member(s) were not removed: {1}' -f $left.Count, (@($left | ForEach-Object { $ctx.Names[$_] }) -join ', ')) }
            }
            if ($ctx.DlgState.CloseRequested) { $ctx.Dialog.Close() } else { & $ctx.Reload }
        }
    })
    $btnReloadMembers.Add_Click({ & $reload })
    $btnClose.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    [void]$dlg.ShowDialog()
    return $true
}

function Show-ApplyTemplateDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param()

    if (-not $script:CurrentTemplate -or -not $script:CurrentTemplateExpanded) {
        Add-LogLine 'Apply Template: select a template first.'
        return $false
    }
    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Apply Template: select Refresh first to connect to the site.'
        return $false
    }

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Apply Template to Collection"
    Width="640" Height="500"
    MinWidth="540" MinHeight="440"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,16,20,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0">
            <TextBlock Text="Template" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBlock x:Name="txtTemplateName" FontSize="13" FontWeight="SemiBold"/>
        </StackPanel>
        <StackPanel Grid.Row="1" Margin="0,12,0,0">
            <TextBlock Text="Target Collection" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" BorderThickness="1"
                        BorderBrush="{DynamicResource MahApps.Brushes.Gray8}"
                        Background="{DynamicResource MahApps.Brushes.ThemeBackground}"
                        Padding="8,5,8,5" Margin="0,0,8,0">
                    <TextBlock x:Name="txtTarget" FontSize="12" Text="(no target selected)"
                               Foreground="{DynamicResource MahApps.Brushes.Gray1}"
                               VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                </Border>
                <Button x:Name="btnPickTarget" Grid.Column="1" Content="Browse..."
                        Style="{StaticResource DialogButton}" Margin="0"
                        ToolTip="Pick the target collection from the folder tree."/>
            </Grid>
        </StackPanel>
        <StackPanel Grid.Row="2" Margin="0,12,0,0">
            <TextBlock Text="Rule Name" FontSize="11" FontWeight="Bold" Margin="0,0,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            <TextBox x:Name="txtRuleName" ToolTip="Enter the name of the query rule." FontSize="12" Padding="6,4,6,4"/>
        </StackPanel>
        <TextBlock Grid.Row="3" Text="Expanded WQL" FontSize="11" FontWeight="Bold" Margin="0,12,0,4" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
        <TextBox x:Name="txtExpanded" Grid.Row="4" IsReadOnly="True" ToolTip="The query of the template with its values filled in, read only."
                 AcceptsReturn="True" TextWrapping="NoWrap"
                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                 FontFamily="Cascadia Code, Consolas, Courier New" FontSize="12" Padding="8"
                 Background="{DynamicResource MahApps.Brushes.ThemeBackground}"
                 Foreground="{DynamicResource MahApps.Brushes.ThemeForeground}"
                 BorderThickness="1"
                 BorderBrush="{DynamicResource MahApps.Brushes.Gray8}"/>
        <StackPanel Grid.Row="5" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="btnOk"     Content="Apply" ToolTip="Add the expanded query as a query rule to the target collection."  Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
            <Button x:Name="btnCancel" ToolTip="Close the dialog and add no query rule." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg

    $txtTemplateName = $dlg.FindName('txtTemplateName')
    $txtTarget       = $dlg.FindName('txtTarget')
    $btnPickTarget   = $dlg.FindName('btnPickTarget')
    $txtRuleName2    = $dlg.FindName('txtRuleName')
    $txtExpanded     = $dlg.FindName('txtExpanded')
    $btnOk           = $dlg.FindName('btnOk')
    $btnCancel       = $dlg.FindName('btnCancel')

    $script:ApplyTarget = $null
    $btnPickTarget.Add_Click({
        # Built-ins (SMS prefix) can't host new query rules; filter them out.
        $picked = Show-CollectionPickerDialog -Owner $window -Collections $script:Collections -Folders $script:Folders -Title 'Pick Target Collection' -IncludeBuiltIn $false
        if ($picked) {
            $script:ApplyTarget = $picked
            $txtTarget.Text = ('{0}  ({1})' -f $picked.Name, $picked.CollectionID)
        }
    })

    $txtTemplateName.Text = [string]$script:CurrentTemplate.Name
    $txtRuleName2.Text    = [string]$script:CurrentTemplate.Name
    $txtExpanded.Text     = [string]$script:CurrentTemplateExpanded

    $script:ApplyTplResult = $false
    $btnOk.Add_Click({
        $target = $script:ApplyTarget
        $ruleName = ([string]$txtRuleName2.Text).Trim()
        if (-not $target -or -not $ruleName) {
            Add-LogLine 'Apply Template: pick a target collection and rule name.'
            return
        }
        try {
            [void](Invoke-SiteAction -Owner $dlg -Title 'Apply Template' -Message ('Adding the rule to {0}...' -f $target.Name) -ArgumentList ([string]$target.CollectionID), $ruleName, ([string]$txtExpanded.Text) -ScriptBlock {
                    param($State, $CollectionId, $Name, $Wql)
                    Add-QueryRule -CollectionId $CollectionId -RuleName $Name -QueryExpression $Wql
                })
            Add-LogLine ('Applied template "{0}" as rule "{1}" on {2}.' -f $script:CurrentTemplate.Name, $ruleName, $target.Name)
            $script:ApplyTplResult = $true
            $dlg.DialogResult = $true
            $dlg.Close()
        } catch [System.OperationCanceledException] {
            $null = $_
        } catch {
            Write-Log ('Apply Template failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Apply Template failed. See the log file.'
        }
    })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })

    [void]$dlg.ShowDialog()
    return $script:ApplyTplResult
}

# =============================================================================
# Wired action button handlers.
# =============================================================================
$btnNewCollection.Add_Click({
    if (Show-NewCollectionDialog) { Invoke-Refresh }
})
$btnCopyCollection.Add_Click({
    $row = $gridCollections.SelectedItem
    if (-not $row) { Add-LogLine 'Copy: pick a source collection first.'; return }
    if (Show-CopyCollectionDialog -Source $row) { Invoke-Refresh }
})
$btnEditMembership.Add_Click({
    $row = $gridCollections.SelectedItem
    if (-not $row) { Add-LogLine 'Edit Membership: pick a collection first.'; return }
    if ($row.IsBuiltIn) {
        Add-LogLine 'Edit Membership: built-in collections are read-only.'
        return
    }
    [void](Show-EditMembershipDialog -Collection $row)
    Invoke-Refresh
})
$btnEvaluateColl.Add_Click({
    $row = $gridCollections.SelectedItem
    if (-not $row) {
        Add-LogLine 'Evaluate: pick a collection first.'
        return
    }
    if (-not $script:IsConnectedFromBg) {
        Add-LogLine 'Evaluate: select Refresh first to connect to the site.'
        return
    }
    try {
        [void](Invoke-SiteAction -Title 'Evaluate Membership' -Message ('Requesting an evaluation of {0}...' -f $row.Name) -ArgumentList ([string]$row.CollectionID) -ScriptBlock {
                param($State, $CollectionId)
                Invoke-CollectionEvaluation -CollectionId $CollectionId
            })
        Add-LogLine ('Triggered membership evaluation for {0}.' -f $row.Name)
    } catch [System.OperationCanceledException] {
        $null = $_
    } catch {
        Write-Log ('Evaluate failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Evaluate failed. See the log file.'
    }
})
$btnRemoveColl.Add_Click({
    $row = $gridCollections.SelectedItem
    if (-not $row) { Add-LogLine 'Remove: pick a collection first.'; return }
    if ($row.IsBuiltIn) {
        Add-LogLine ('Remove: built-in collection {0} cannot be deleted.' -f $row.CollectionID)
        return
    }
    if (-not (Show-ConfirmDialog -Title 'Remove Collection' -Message ("Permanently delete collection '$($row.Name)' ($($row.CollectionID))?") -Owner $window)) {
        return
    }
    try {
        $ok = Invoke-SiteAction -Title 'Remove Collection' -Message ('Deleting collection {0}...' -f $row.Name) -ArgumentList ([string]$row.CollectionID) -ScriptBlock {
            param($State, $CollectionId)
            $State['Result'] = [bool](Remove-ManagedCollection -CollectionId $CollectionId)
        }
        if ($ok) {
            Add-LogLine ('Removed collection "{0}" ({1}).' -f $row.Name, $row.CollectionID)
            Invoke-Refresh
        }
        else { Add-LogLine ('Collection "{0}" ({1}) was not deleted. The log file has the details.' -f $row.Name, $row.CollectionID) }
    } catch [System.OperationCanceledException] {
        $null = $_
    } catch {
        Write-Log ('Remove failed: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'Remove failed. See the log file.'
    }
})

# =============================================================================
# Export buttons.
# =============================================================================
function Get-ActiveExportInfo {
    switch ($script:ActiveView) {
        'Collections' {
            return @{
                Name    = 'Collections'
                Columns = @('Name','CollectionID','MemberCount','LimitingCollection','RefreshType','Comment')
                Rows    = $gridCollections.ItemsSource
            }
        }
        default { return $null }
    }
}

$btnExportCsv.Add_Click({
    $info = Get-ActiveExportInfo
    if (-not $info -or -not $info.Rows -or @($info.Rows).Count -eq 0) {
        Add-LogLine 'Export CSV: nothing to export.'
        return
    }
    $sfd = New-Object Microsoft.Win32.SaveFileDialog
    $sfd.Filter = 'CSV Files (*.csv)|*.csv'
    $sfd.FileName = ('CCM-{0}-{1}.csv' -f $info.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $reportsDir = Resolve-CcmReportsFolder -ToolRoot $PSScriptRoot -Site $script:Site -Create
    $sfd.InitialDirectory = $reportsDir
    if ($sfd.ShowDialog() -eq $true) {
        Export-CollectionCsv -Row $info.Rows -Column $info.Columns -OutputPath $sfd.FileName
        Add-LogLine ('Exported CSV: {0}' -f $sfd.FileName)
    }
})

$btnExportHtml.Add_Click({
    $info = Get-ActiveExportInfo
    if (-not $info -or -not $info.Rows -or @($info.Rows).Count -eq 0) {
        Add-LogLine 'Export HTML: nothing to export.'
        return
    }
    $sfd = New-Object Microsoft.Win32.SaveFileDialog
    $sfd.Filter = 'HTML Files (*.html)|*.html'
    $sfd.FileName = ('CCM-{0}-{1}.html' -f $info.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $reportsDir = Resolve-CcmReportsFolder -ToolRoot $PSScriptRoot -Site $script:Site -Create
    $sfd.InitialDirectory = $reportsDir
    if ($sfd.ShowDialog() -eq $true) {
        Export-CollectionHtml -Row $info.Rows -Column $info.Columns -OutputPath $sfd.FileName
        Add-LogLine ('Exported HTML: {0}' -f $sfd.FileName)
    }
})

# =============================================================================
# Options dialog -- Connection / About. Phase 6.
# =============================================================================
function Show-OptionsDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Modal dialog show / dispose; reads as a single action.')]
    param()
    if (Test-SiteWriteBlock -Action 'Options') { return }

    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Options"
    Width="640" Height="380"
    MinWidth="560" MinHeight="380"
    WindowStartupLocation="CenterOwner"
    TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1"
    ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <Style x:Key="CategoryRowStyle" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Height" Value="36"/>
                <Setter Property="HorizontalContentAlignment" Value="Left"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="FontSize" Value="13"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
                <Setter Property="Margin" Value="0"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
            </Style>
            <!--DIALOG_BUTTON_STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <Grid>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="180"/>
            <ColumnDefinition Width="1"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Border Grid.Column="0" Grid.Row="0" Padding="6,12,0,12">
            <StackPanel>
                <Button x:Name="btnCatConnection" ToolTip="Show the connection settings." Content="Connection" Style="{StaticResource CategoryRowStyle}"/>
                <Button x:Name="btnCatCatalog" ToolTip="Show the catalog settings."    Content="Catalog"    Style="{StaticResource CategoryRowStyle}"/>
                <Button x:Name="btnCatAbout" ToolTip="Show the version and the author of the app."      Content="About"      Style="{StaticResource CategoryRowStyle}"/>
            </StackPanel>
        </Border>

        <Border Grid.Column="1" Grid.Row="0" Background="{DynamicResource MahApps.Brushes.Gray8}"/>

        <Grid Grid.Column="2" Grid.Row="0" Margin="20,16,20,16">
            <StackPanel x:Name="paneConnection" Visibility="Visible">
                <TextBlock Text="Configuration Manager Connection" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <TextBlock x:Name="lblSiteCode" Text="Site Code" FontSize="14" FontWeight="Bold" Margin="0,4,0,2"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
                <TextBox x:Name="txtSiteCode" ToolTip="Enter the site code of the ConfigMgr site." FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="Example: P01" Width="120" HorizontalAlignment="Left"/>
                <TextBlock x:Name="lblSmsProvider" Text="SMS Provider FQDN" FontSize="14" FontWeight="Bold" Margin="0,12,0,2"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
                <TextBox x:Name="txtSmsProvider" ToolTip="Enter the FQDN of the computer that runs the SMS Provider." FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="Example: cm01.contoso.com"/>
                <TextBlock Text="The app reads and changes ConfigMgr objects. The account that runs the app needs the matching ConfigMgr permissions."
                           FontSize="11" TextWrapping="Wrap" Margin="0,16,0,0"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>

            <StackPanel x:Name="paneCatalog" Visibility="Collapsed">
                <TextBlock Text="CI/CB Catalog" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <TextBlock Text="Catalog Path" FontSize="11" FontWeight="Bold" Margin="0,4,0,4"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
                <DockPanel LastChildFill="True">
                    <Button x:Name="btnBrowseCatalog" DockPanel.Dock="Right" Content="Browse..."
                            Style="{StaticResource DialogButton}" Margin="8,0,0,0"
                            ToolTip="Pick the catalog folder."/>
                    <TextBox x:Name="txtCatalogPath" ToolTip="Enter a catalog folder path, or leave empty to use the tool Catalog folder." FontSize="12" Padding="6,4,6,4"
                             Controls:TextBoxHelper.Watermark="Local path to a clone of the CI / CB catalog"/>
                </DockPanel>
                <TextBlock x:Name="lblCatalogInUse" FontSize="11" TextWrapping="Wrap" Margin="0,4,0,0"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
                <TextBlock Text="Set the path to a local clone of the CI/CB catalog. The folder holds the subcategory folders: Compliance, Hardening, Configuration and CVE-Remediation. The app only reads the catalog."
                           FontSize="11" TextWrapping="Wrap" Margin="0,16,0,0"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>

            <StackPanel x:Name="paneAbout" Visibility="Collapsed">
                <TextBlock Text="About" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <TextBlock x:Name="txtAboutVersion" Text="Collection and Compliance Manager v1.0.0"
                           FontSize="13" FontWeight="SemiBold"/>
                <TextBlock Text="Create, copy and remove ConfigMgr device collections. Edit query rules with WQL validation and a result preview. Apply a ready-made query template to a collection."
                           FontSize="12" TextWrapping="Wrap" Margin="0,8,0,0"/>
                <TextBlock Text="238 ready-made operational queries plus 20 parameterized templates ship with the app."
                           FontSize="12" TextWrapping="Wrap" Margin="0,12,0,0"/>
                <TextBlock Text="Author: Jason Ulbright. License: MIT."
                           FontSize="11" Margin="0,16,0,0"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>
        </Grid>

        <Border Grid.Row="1" Grid.ColumnSpan="3" Padding="16,12,16,12">
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="btnOk"     ToolTip="Save the options and close the dialog." Content="OK"     Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
                <Button x:Name="btnCancel" ToolTip="Close the dialog and discard the changes." Content="Cancel" Style="{StaticResource DialogButton}" Margin="0" IsCancel="True"/>
            </StackPanel>
        </Border>
    </Grid>
</Controls:MetroWindow>
'@

    $dlgXaml = $dlgXaml.Replace('<!--DIALOG_BUTTON_STYLES-->', $script:DialogButtonStyleXaml)
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg

    Set-DialogTheme -Dialog $dlg

    $btnCatConnection = $dlg.FindName('btnCatConnection')
    $btnCatCatalog    = $dlg.FindName('btnCatCatalog')
    $btnCatAbout      = $dlg.FindName('btnCatAbout')
    $paneConnection   = $dlg.FindName('paneConnection')
    $paneCatalog      = $dlg.FindName('paneCatalog')
    $paneAbout        = $dlg.FindName('paneAbout')
    $txtAboutVersion  = $dlg.FindName('txtAboutVersion')
    if ($txtAboutVersion) { $txtAboutVersion.Text = ($txtAboutVersion.Text -replace 'v[0-9][0-9\.]*[0-9]\s*$', ('v' + $script:AppVersion)) }
    $txtSiteCode      = $dlg.FindName('txtSiteCode')
    $txtSmsProvider   = $dlg.FindName('txtSmsProvider')
    $txtCatalogPath   = $dlg.FindName('txtCatalogPath')
    $btnBrowseCatalog = $dlg.FindName('btnBrowseCatalog')
    $lblCatalogInUse  = $dlg.FindName('lblCatalogInUse')
    $btnOk            = $dlg.FindName('btnOk')
    $btnCancel        = $dlg.FindName('btnCancel')

    $txtSiteCode.Text    = [string]$global:Prefs.SiteCode
    $txtSmsProvider.Text = [string]$global:Prefs.SMSProvider
    $txtCatalogPath.Text = [string]$global:Prefs.CatalogPath

    # The launcher chooses the site. A tool that is open keeps its site until it restarts.
    if ($script:Site.Active) {
        $txtSiteCode.IsReadOnly = $true
        $txtSiteCode.ToolTip = 'Change the site in the AppPackager Suite launcher, then restart this tool.'
    }
    # An empty box means the Catalog folder of the tool. The line below the box shows the folder in use.
    $toolRoot = $PSScriptRoot
    $updateCatalogHint = {
        $inUse = Resolve-CcmCatalogPath -Pref ([string]$txtCatalogPath.Text) -ToolRoot $toolRoot
        $lblCatalogInUse.Text = if ($inUse) { 'In use: ' + $inUse } else { 'In use: none' }
    }.GetNewClosure()
    & $updateCatalogHint
    # Not on each key: a UNC path that is typed or pasted would query the share for each partial path.
    $txtCatalogPath.Add_LostFocus($updateCatalogHint)

    $btnCatConnection.Add_Click({
        $paneConnection.Visibility = [System.Windows.Visibility]::Visible
        $paneCatalog.Visibility    = [System.Windows.Visibility]::Collapsed
        $paneAbout.Visibility      = [System.Windows.Visibility]::Collapsed
    })
    $btnCatCatalog.Add_Click({
        $paneConnection.Visibility = [System.Windows.Visibility]::Collapsed
        $paneCatalog.Visibility    = [System.Windows.Visibility]::Visible
        $paneAbout.Visibility      = [System.Windows.Visibility]::Collapsed
    })
    $btnCatAbout.Add_Click({
        $paneConnection.Visibility = [System.Windows.Visibility]::Collapsed
        $paneCatalog.Visibility    = [System.Windows.Visibility]::Collapsed
        $paneAbout.Visibility      = [System.Windows.Visibility]::Visible
    })

    $btnBrowseCatalog.Add_Click({
        Add-Type -AssemblyName System.Windows.Forms
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Select the local CI / CB catalog root'
        $cur = [string]$txtCatalogPath.Text
        if ($cur -and (Test-Path -LiteralPath $cur)) { $fb.SelectedPath = $cur }
        if ($fb.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $txtCatalogPath.Text = $fb.SelectedPath
            & $updateCatalogHint
        }
    })

    $btnOk.Add_Click({
        $newSite     = if ($script:Site.Active) { [string]$global:Prefs.SiteCode } else { ([string]$txtSiteCode.Text).Trim() }
        $newProvider = ([string]$txtSmsProvider.Text).Trim()
        $connectionChanged = ($newSite -ne [string]$global:Prefs.SiteCode) -or
                             ($newProvider -ne [string]$global:Prefs.SMSProvider)

        $global:Prefs.SiteCode    = $newSite
        $global:Prefs.SMSProvider = $newProvider
        $global:Prefs.CatalogPath = ConvertTo-CcmCatalogPref -Value ([string]$txtCatalogPath.Text) -ToolRoot $PSScriptRoot
        Save-CmPreferences -Prefs $global:Prefs
        Sync-FooterSite

        if ($connectionChanged) {
            Dispose-BgWork
            if ($script:BgRunspace) {
                Close-SuiteBgRunspace -Runspace $script:BgRunspace
        Close-SuiteBgRunspace -Runspace $script:MemberRunspace
                $script:BgRunspace = $null
            }
            $script:BgState           = $null
            $script:IsConnectedFromBg = $false
            $progressOverlay.Visibility = [System.Windows.Visibility]::Collapsed
            $btnRefresh.IsEnabled       = $true
        }

        $dlg.DialogResult = $true
        $dlg.Close()
    })
    $btnCancel.Add_Click({
        $dlg.DialogResult = $false
        $dlg.Close()
    })

    [void]$dlg.ShowDialog()
    Update-StatusBarSummary
}

$btnOptions.Add_Click({ Show-OptionsDialog })

# =============================================================================
# Window state persistence (WinForms->WPF schema bridge, geometry: SuiteCommon).
# =============================================================================
$global:WindowStatePath = Join-Path $PSScriptRoot 'CCM.windowstate.json'

$window.Add_Closing({
    param($s, $e)
    $null = $s
    # A site change in progress is not cut off: the window stays until the change has reported.
    if (Test-SuiteUiWorkActive) { $e.Cancel = $true; return }
    if (Test-SiteWriteBlock -Action 'Close') { $e.Cancel = $true; return }
    Close-SuiteBgRunspace -Runspace $script:SiteActionRunspace
    Save-WindowState -Window $window -Path $global:WindowStatePath -ExtraState @{ ActiveView = $script:ActiveView }
    Stop-RulesLoad
    Dispose-BgWork
    if ($script:BgRunspace) {
        Close-SuiteBgRunspace -Runspace $script:BgRunspace
        Close-SuiteBgRunspace -Runspace $script:MemberRunspace
    }
})

$window.Add_Loaded({
    # The first start, with no saved window state, opens maximized: the design size is a 1080p work area.
    if (-not (Test-Path -LiteralPath $global:WindowStatePath)) { $window.WindowState = [System.Windows.WindowState]::Maximized }
    Restore-WindowState -Window $window -Path $global:WindowStatePath -OnStateLoaded {
        param($s)
        if ($s.ActiveView -in @('Collections','WQL Editor','Templates','Catalog','Live CI/CB','Editor','Auditing')) {
            Set-ActiveView -View ([string]$s.ActiveView)
        }
    }

    # Apply user theme prefs AFTER the chrome has fully attached.
    $isDark = [bool]$global:Prefs['DarkMode']
    if (-not $isDark) {
        [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Light.Blue')
    }
    Update-TitleBarBrushes

    Update-ActionBarVisibility
    Update-StatusBarSummary
    try { [void](Initialize-SuiteFooter -Window $window -StatusName 'txtStatus' -OnOpenOptions { Show-OptionsDialog }) }
    catch { Write-Log ('Footer: {0}' -f $_.Exception.Message) -Level ERROR -Quiet; Add-LogLine 'The footer failed. The log file has the details.' }
    Sync-FooterSite
    $null = Start-SuiteSiteWatch -Window $window -Site $script:Site
    if ($script:Site.Active) { Add-LogLine ('Site {0}; data in {1}' -f $script:Site.SiteFolder, $script:Site.ToolFolder) }
    Add-LogLine 'Collection and Compliance Manager ready. Configure Site / Provider in Options, then select Refresh.'

    # Auto-load templates so the Templates view is populated on first switch
    # without requiring a ConfigMgr connection.
    Invoke-LoadTemplates
})

# =============================================================================
# Run.
# =============================================================================
# Suite update notice: one shared daily lookup across the suite tools; the launcher installs.
$null = Start-SuiteUpdateNotice -Path $PSScriptRoot -OnResult { param($u) if ($u.Available) { Add-LogLine ('Suite update available: v{0}. Update from the AppPackager Suite Launcher.' -f $u.Latest) } }
[void]$window.ShowDialog()
try { Stop-Transcript | Out-Null } catch { $null = $_ }
