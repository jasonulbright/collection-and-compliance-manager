$win = Start-App 'start-ccm.ps1' 'Collection and Compliance Manager'
Maximize-Win $win
$win = Find-Top 'Collection and Compliance Manager' 10
function Idle([string]$id = 'btnRefresh', [int]$sec = 300) { Start-Sleep -Seconds 2; $null = Wait-Until { $b = Get-El $win $id -Quiet; $b -and $b.Current.IsEnabled } $sec; Start-Sleep -Seconds 2 }
function Rows($grid) { @((Get-El $win $grid).FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)))) }
function Find-Row($grid, [string]$name) { @(Rows $grid) | Where-Object { $_.Current.Name -match ('Name=' + [regex]::Escape($name) + ';') } | Select-Object -First 1 }
function Select-Row($grid, [string]$name) { $r = Find-Row $grid $name; if (-not $r) { Log ('ERROR: no row ' + $name + ' in ' + $grid); return $false }; Select-El $r; Start-Sleep -Milliseconds 600; return $true }
function Pick($combo, [string]$item) { Expand-El (Get-El $win $combo); Start-Sleep -Milliseconds 500; Click-El (Find-Role $win 'ListItem' $item); Start-Sleep -Milliseconds 700 }
function Tab([string]$name) { Select-El (Find-Role $win 'TabItem' $name); Start-Sleep -Milliseconds 900 }
function WinNames { $c = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window); (@($root.FindAll('Descendants', $c)) | ForEach-Object { $_.Current.Name }) -join ' ; ' }
function Dlg([string]$btn, [string]$shot) {
  Invoke-El (Get-El $win $btn); Start-Sleep -Seconds 2
  Log ('after ' + $btn + ' windows: ' + (WinNames))
  $c = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
  $d = @($root.FindAll('Descendants', $c)) | Where-Object { $_.Current.Name -notin 'Collection and Compliance Manager', 'Program Manager' -and $_.Current.Name -ne '' -and $_.Current.Name -notlike 'Administrator*' -and $_.Current.Name -notlike 'GlowWindow*' } | Select-Object -First 1
  if ($d) { Shot $d $shot; Dump-Tree $d $shot; Focus-Win $d } else { Log ('ERROR: no dialog after ' + $btn); Shot $win $shot }
  Send-Keys '{ESC}'; Start-Sleep -Seconds 1
}
Section 'first run' {
  Shot $win 'start-first-run'
  Invoke-El (Get-El $win 'btnRefresh'); Start-Sleep -Seconds 2; Shot $win 'refresh-without-connection'
  Invoke-El (Get-El $win 'btnOptions'); $d = Find-Last 'Options' 10; Shot $d 'options-empty'; Focus-Win $d; Send-Keys '{ESC}'; Start-Sleep -Seconds 1
}
Section 'options' {
  Invoke-El (Get-El $win 'btnOptions'); $d = Find-Last 'Options' 10
  Set-Text (Get-El $d 'txtSiteCode') $Capture.SiteCode; Set-Text (Get-El $d 'txtSmsProvider') $Capture.SMSProvider; Shot $d 'options-connection'
  Invoke-El (Get-El $d 'btnCatCatalog'); Start-Sleep -Milliseconds 600; Set-Text (Get-El $d 'txtCatalogPath') (Join-Path $appDir 'Catalog'); Shot $d 'options-catalog'
  Invoke-El (Get-El $d 'btnCatAbout'); Start-Sleep -Milliseconds 600; Shot $d 'options-about'
  Invoke-El (Get-El $d 'btnCatConnection'); Invoke-El (Get-El $d 'btnOk'); Start-Sleep -Seconds 1
}
Section 'refresh' {
  Invoke-El (Get-El $win 'btnRefresh'); Start-Sleep -Seconds 3; Shot $win 'refresh-running'; Idle; Shot $win 'collections'
}
Section 'collection detail' {
  if (-not (Select-Row 'gridCollections' 'All Systems')) { return }
  Shot $win 'collection-properties'
  foreach ($t in @(@('Direct Members', 'collection-direct-members'), @('Query Rules', 'collection-query-rules'), @('Include Rules', 'collection-include-rules'), @('Exclude Rules', 'collection-exclude-rules'))) { Tab $t[0]; Shot $win $t[1] }
  Tab 'Properties'
}
Section 'exports' {
  Invoke-El (Get-El $win 'btnExportCsv'); File-Dialog $null $null; Shot $win 'collections-exported'
  Invoke-El (Get-El $win 'btnExportHtml'); File-Dialog $null $null; Start-Sleep -Seconds 1
}
Section 'dialogs' {
  Dlg 'btnNewCollection' 'dialog-new-collection'
  if (Select-Row 'gridCollections' 'All Servers') { Shot $win 'collection-custom-selected' }
  Dlg 'btnCopyCollection' 'dialog-copy-collection'
  Dlg 'btnEditMembership' 'dialog-edit-membership'
}
Section 'blocked on built-in' {
  if (-not (Select-Row 'gridCollections' 'All Systems')) { return }
  Invoke-El (Get-El $win 'btnEditMembership'); Start-Sleep -Seconds 1; Invoke-El (Get-El $win 'btnRemoveColl'); Start-Sleep -Seconds 1; Shot $win 'builtin-blocked'
}
Section 'remove confirm' {
  # The confirmation is captured and answered No. Nothing is removed.
  # The step stops when the intended row is not selected or the confirmation does not show.
  if (-not (Select-Row 'gridCollections' 'All Servers')) { return }
  Invoke-El (Get-El $win 'btnRemoveColl'); Start-Sleep -Seconds 2
  $no = Get-El $win 'No' -Quiet
  if (-not $no) { Log 'ERROR: the Remove confirmation did not show. Nothing was answered.'; return }
  Log ('windows: ' + (WinNames)); Shot $win 'dialog-remove-collection'
  Invoke-El $no; Start-Sleep -Seconds 2
  if (Get-El $win 'No' -Quiet) { Log 'ERROR: the Remove confirmation is still open after No.'; return }
  Shot $win 'after-remove-cancel'
}
Section 'filters' {
  Set-Text (Get-El $win 'txtFilter') 'All'; Start-Sleep -Seconds 1; Shot $win 'collections-filter-text'; Set-Text (Get-El $win 'txtFilter') ''
  Expand-El (Get-El $win 'cboCollectionFilter'); Start-Sleep -Milliseconds 500; Shot $win 'collections-filter-list' -Hover; Collapse-El (Get-El $win 'cboCollectionFilter')
}
Section 'wql' {
  Invoke-El (Get-El $win 'btnViewWqlEditor'); Start-Sleep -Seconds 2; Shot $win 'wql-editor'
  $c = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TreeItem)
  $it = @((Get-El $win 'treeWqlCollections').FindAll('Descendants', $c)) | Where-Object { $_.Current.Name -like 'All Workstations*' } | Select-Object -First 1
  if (-not $it) { $c2 = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem); $it = @((Get-El $win 'treeWqlCollections').FindAll('Descendants', $c2)) | Where-Object { $_.Current.Name -like 'All Workstations*' } | Select-Object -First 1 }
  Log ('tree item: ' + $it.Current.Name); Select-El $it; Start-Sleep -Seconds 2; Shot $win 'wql-collection-picked'
  $l = (Get-El $win 'lstWqlRules').FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
  if ($l) { Select-El $l; Start-Sleep -Seconds 1; Shot $win 'wql-rule-selected' }
  Invoke-El (Get-El $win 'btnValidateWql'); Start-Sleep -Seconds 4; Shot $win 'wql-validated'
  # The preview opens a window. A real click starts it: the window is modal, so an Invoke call would wait until it closes.
  Click-El (Get-El $win 'btnPreviewWql')
  $pv = Find-Last 'Preview Results' 20
  [void](Wait-Until { (Get-ElText (Get-El $pv 'txtSummary' -Quiet)) -match 'Showing|no rows|failed' } 60); Start-Sleep -Seconds 1
  Shot $pv 'wql-previewed'
  $pc = Find-Role $pv 'Button' 'Close'; if ($pc) { Click-El $pc } else { Focus-Win $pv; Send-Keys '{ESC}' }; Start-Sleep -Seconds 1
}
Section 'templates' {
  Invoke-El (Get-El $win 'btnViewTemplates'); Start-Sleep -Seconds 2; Shot $win 'templates-operational'
  $r = Rows 'gridOperationalTemplates'; Select-El $r[0]; Start-Sleep -Seconds 1; Shot $win 'template-selected'
  Tab 'Parameterized'; Shot $win 'templates-parameterized'
  $r = Rows 'gridParameterizedTemplates'; Select-El $r[0]; Start-Sleep -Seconds 1; Shot $win 'template-parameterized-selected'
  $e = @($win.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)))) | Where-Object { $_.Current.AutomationId -eq '' -and $_.Current.BoundingRectangle.Width -gt 200 -and $_.Current.BoundingRectangle.Y -gt 250 } | Select-Object -First 1
  if ($e) { Set-Text $e '7-Zip'; Start-Sleep -Seconds 1; Shot $win 'template-parameter-filled' } else { Log 'ERROR: no parameter edit' }
  Dlg 'btnApplyTemplate' 'dialog-apply-template'
}
Section 'catalog' {
  Invoke-El (Get-El $win 'btnViewCatalog'); Start-Sleep -Seconds 2; Invoke-El (Get-El $win 'Reload Catalog'); Start-Sleep -Seconds 4; Shot $win 'catalog'
  $r = Rows 'gridCatalog'; Log ('catalog rows: ' + $r.Count)
  if ($r.Count) { Select-El $r[0]; Start-Sleep -Seconds 1; Shot $win 'catalog-selected'; Dlg 'btnCatDeploy' 'dialog-catalog-deploy' }
  Set-Text (Get-El $win 'txtCatCve') 'CVE-2018-3639'; Start-Sleep -Seconds 1; Shot $win 'catalog-filter-cve'; Invoke-El (Get-El $win 'btnCatClearFilters')
}
Section 'live' {
  Invoke-El (Get-El $win 'btnViewLive'); Start-Sleep -Seconds 3; Shot $win 'live-before'
  Invoke-El (Get-El $win 'btnRefresh'); Idle; Shot $win 'live-cis'
  Tab 'Configuration Baselines'; Shot $win 'live-baselines'
  $r = Rows 'gridLiveCBs'; Log ('baselines: ' + $r.Count); if ($r.Count) { Select-El $r[0]; Start-Sleep -Seconds 2; Shot $win 'live-baseline-selected' }
}
Section 'editor' {
  Invoke-El (Get-El $win 'btnViewEditor'); Start-Sleep -Seconds 2; Shot $win 'editor'
  Invoke-El (Get-El $win 'Reload CIs'); Start-Sleep -Seconds 5
  Expand-El (Get-El $win 'cboEditorCI'); Start-Sleep -Milliseconds 600; Shot $win 'editor-ci-list' -Hover
  $items = @((Get-El $win 'cboEditorCI').FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem))))
  $li = $items | Where-Object { $_.Current.Name -like '*SMB Signing*' } | Select-Object -First 1
  if (-not $li) { $li = $items | Select-Object -First 1 }
  if ($li) { Select-El $li; Start-Sleep -Seconds 8; Shot $win 'editor-ci-picked' }
  Dlg 'btnEditorAddSetting' 'dialog-editor-add-setting'
}
Section 'auditing' {
  Invoke-El (Get-El $win 'btnViewAuditing'); Start-Sleep -Seconds 2; Shot $win 'auditing-before'; Invoke-El (Get-El $win 'btnRefresh'); Idle; Shot $win 'auditing-drift'
  Tab 'Compliance'; Start-Sleep -Seconds 2; Shot $win 'auditing-compliance'
}
Section 'tab order' { Invoke-El (Get-El $win 'btnViewCollections'); Focus-Win $win; Click-El (Get-El $win 'btnViewCollections'); 1..14 | ForEach-Object { Send-Keys '{TAB}'; $f = [System.Windows.Automation.AutomationElement]::FocusedElement; Log ('tab -> ' + $f.Current.AutomationId + ' / ' + $f.Current.Name) } }
Section 'light' {
  Toggle-El (Get-El $win 'toggleTheme'); Start-Sleep -Seconds 1
  foreach ($v in @(@('Collections', 'light-collections'), @('Templates', 'light-templates'), @('Catalog', 'light-catalog'), @('Live', 'light-live'))) { Invoke-El (Get-El $win ('btnView' + $v[0])); Start-Sleep -Seconds 2; Shot $win $v[1] }
  Invoke-El (Get-El $win 'btnOptions'); $d = Find-Last 'Options' 10; Shot $d 'light-options'; Focus-Win $d; Send-Keys '{ESC}'; Start-Sleep -Seconds 1
  # The Editor dialog in the light theme: the body follows the theme (owner report: it came up dark).
  Invoke-El (Get-El $win 'btnViewEditor'); Start-Sleep -Seconds 2; Dlg 'btnEditorAddSetting' 'light-dialog-editor-add-setting'
}
# Evidence for the light theme: every blue background must carry white text, also when the pointer is over a
# control, when the button is down and when the control is disabled. A step that fails logs WARN and goes on.
function OpenDlg([string]$Button, [string]$Title) { Invoke-El (Get-El $win $Button); Start-Sleep -Seconds 2; Find-Last $Title 10 }
function CloseDlg($d) { Focus-Win $d; Send-Keys '{ESC}'; Start-Sleep -Seconds 1 }
function Sample-States($El, [string]$Name, $Scope) {
  Sample-El $El ($Name + ' normal')
  # The app shows no tooltip while the two state shots are taken: a tooltip hides the state (Q-237).
  Tips-Off
  try {
    Move-To $El; Start-Sleep -Milliseconds 700; Sample-El $El ($Name + ' hover'); Shot $Scope ('light-state-' + $Name + '-hover') -Hover
    Hold-Press $El; Sample-El $El ($Name + ' pressed'); Shot $Scope ('light-state-' + $Name + '-pressed') -Hover; Release-Press
  } finally { Tips-On }
}
Section 'light states' {
  Extra 'collections' {
    Invoke-El (Get-El $win 'btnViewCollections'); Start-Sleep -Seconds 1
    if (Select-Row 'gridCollections' 'All Servers') {
      Shot $win 'light-collection-selected'; Sample-El (Find-Row 'gridCollections' 'All Servers') 'grid selected row'
    }
    Sample-States (Get-El $win 'btnExportCsv') 'inline-button' $win
    Sample-El (Get-El $win 'btnViewCollections') 'sidebar active'
    Sample-El (Get-El $win 'btnOptions') 'sidebar options'
    Sample-States (Get-El $win 'btnViewTemplates') 'sidebar-button' $win
    Sample-El (Find-Role $win 'TabItem' 'Properties') 'selected tab'
    Expand-El (Get-El $win 'cboCollectionFilter'); Start-Sleep -Milliseconds 500
    $item = Find-Role $win 'ListItem' 'All'; if ($item) { Sample-El $item 'combo selected item' }
    Shot $win 'light-collections-filter-list' -Hover; Collapse-El (Get-El $win 'cboCollectionFilter')
  }
  Extra 'new dialog' {
    $d = OpenDlg 'btnNewCollection' 'New Collection'; Shot $d 'light-dialog-new-collection'
    Sample-States (Get-El $d 'btnCancel') 'dialog-button' $d
    Sample-States (Get-El $d 'btnOk') 'dialog-accent-button' $d
    CloseDlg $d
  }
  Extra 'copy dialog' { Select-Row 'gridCollections' 'All Servers' | Out-Null; $d = OpenDlg 'btnCopyCollection' 'Copy Collection'; Shot $d 'light-dialog-copy-collection'; CloseDlg $d }
  Extra 'membership dialog' {
    Select-Row 'gridCollections' 'All Servers' | Out-Null
    $d = OpenDlg 'btnEditMembership' 'Edit Membership'; Start-Sleep -Seconds 2
    $row = @((Get-El $d 'gridMembers').FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)))) | Select-Object -First 1
    if ($row) { Select-El $row; Start-Sleep -Milliseconds 600; Sample-El $row 'members grid selected row' } else { Log 'WARN extra membership dialog: no member row' }
    Shot $d 'light-dialog-edit-membership'; CloseDlg $d
  }
  Extra 'remove confirmation' {
    Select-Row 'gridCollections' 'All Servers' | Out-Null
    Invoke-El (Get-El $win 'btnRemoveColl'); Start-Sleep -Seconds 2
    $no = Get-El $win 'No' -Quiet
    if ($no) { Shot $win 'light-dialog-remove-collection'; Invoke-El $no; Start-Sleep -Seconds 2 } else { Log 'WARN extra remove confirmation: the confirmation did not show'; Send-Keys '{ESC}'; Start-Sleep -Seconds 1 }
  }
  Extra 'wql' {
    Invoke-El (Get-El $win 'btnViewWqlEditor'); Start-Sleep -Seconds 2
    $tree = Get-El $win 'treeWqlCollections' -Quiet
    $it = $null
    if ($tree) { $it = @($tree.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TreeItem)))) | Where-Object { $_.Current.Name -like 'All Workstations*' } | Select-Object -First 1 }
    if ($it) { Select-El $it; Start-Sleep -Seconds 2; Sample-El $it 'collection tree selected item' } else { Log 'WARN extra wql: no tree item' }
    $lst = Get-El $win 'lstWqlRules' -Quiet
    $l = $null
    if ($lst) { $l = $lst.FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem))) }
    if ($l) { Select-El $l; Start-Sleep -Seconds 1; Sample-El $l 'rule list selected item' } else { Log 'WARN extra wql: no rule item' }
    Shot $win 'light-wql-selected'
  }
  Extra 'templates' {
    Invoke-El (Get-El $win 'btnViewTemplates'); Start-Sleep -Seconds 2; Tab 'Operational'
    $b = Get-El $win 'btnCopyToWqlEditor' -Quiet
    if ($b -and -not $b.Current.IsEnabled) { Sample-El $b 'inline-button disabled'; Shot $win 'light-state-inline-button-disabled' }
    $r = @(Rows 'gridOperationalTemplates'); if ($r.Count) { Select-El $r[0]; Start-Sleep -Seconds 1; Sample-El $r[0] 'template selected row'; Shot $win 'light-template-selected' } else { Log 'WARN extra templates: no template row' }
  }
  Extra 'catalog' {
    Invoke-El (Get-El $win 'btnViewCatalog'); Start-Sleep -Seconds 2; Invoke-El (Get-El $win 'Reload Catalog'); Start-Sleep -Seconds 4
    $r = @(Rows 'gridCatalog')
    if ($r.Count) {
      Select-El $r[0]; Start-Sleep -Seconds 1; Sample-El $r[0] 'catalog selected row'; Sample-States (Get-El $win 'btnCatDeploy') 'accent-inline-button' $win
      $d = OpenDlg 'btnCatDeploy' 'Deploy'; Shot $d 'light-dialog-catalog-deploy'; Sample-El (Get-El $d 'btnDeploy') 'deploy dialog accent button'; CloseDlg $d
    } else { Log 'WARN extra catalog: no catalog row' }
  }
  Extra 'options' {
    Invoke-El (Get-El $win 'btnOptions'); $d = Find-Last 'Options' 10
    Set-Text (Get-El $d 'txtSiteCode') $Capture.SiteCode; Set-Text (Get-El $d 'txtSmsProvider') $Capture.SMSProvider; Shot $d 'light-options-connection'
    Sample-El (Get-El $d 'btnOk') 'options accent button'; CloseDlg $d
  }
}
Section 'dark again' { Toggle-El (Get-El $win 'toggleTheme') }
Section 'persist' { Invoke-El (Get-El $win 'btnViewTemplates'); Start-Sleep -Milliseconds 600; Invoke-El (Get-El $win 'Close'); Start-Sleep -Seconds 8; $win = Start-App 'start-ccm.ps1' 'Collection and Compliance Manager'; Shot $win 'start-reopen' }
Section 'site' {
  # The launcher chooses the site. Start again with a chosen site (own data root below the guide root, set in main.ps1), show the
  # read-only Site Code box with its tooltip, then let the launcher choose another site and show the footer note.
  Stop-App 'start-ccm.ps1'; Start-Sleep -Seconds 3
  $env:APP_PACKAGER_SITE = $Capture.SiteCode
  $win = Start-App 'start-ccm.ps1' 'Collection and Compliance Manager'
  Maximize-Win $win
  $win = Find-Top 'Collection and Compliance Manager' 10
  Invoke-El (Get-El $win 'btnOptions'); $d = Find-Last 'Options' 10
  $box = Get-El $d 'txtSiteCode'
  $r = $box.Current.BoundingRectangle; [void][NativeUi]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)); Start-Sleep -Milliseconds 300
  [NativeUi]::mouse_event(1, 2, 2, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 300; [NativeUi]::mouse_event(1, -2, -2, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 2500
  Shot $d 'options-site' -Hover
  Invoke-El (Get-El $d 'btnCancel'); Start-Sleep -Seconds 1
  Import-Module (Join-Path $appDir 'Lib\SuiteCommon\SuiteCommon.psd1') -DisableNameChecking
  [void](Set-SuiteActiveSite -SiteCode 'CD2' -DataRoot (Get-SuiteDataRoot))
  Start-Sleep -Seconds 8
  Shot-Strip $win 'footer-site-note' 40
  Stop-App 'start-ccm.ps1'; Start-Sleep -Seconds 2
  Remove-Item -LiteralPath Env:APP_PACKAGER_SITE -ErrorAction SilentlyContinue
}
Section 'files' {
  New-Item -ItemType Directory "$OutDir\files" -Force | Out-Null
  Get-ChildItem $appDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\ui\*' -and $_.FullName -notlike '*\Lib\*' -and $_.FullName -notlike '*\Module\*' -and $_.FullName -notlike '*\Catalog\*' -and $_.FullName -notlike '*\Templates\*' -and $_.Extension -in '.json', '.log', '.csv', '.html', '.txt' } | ForEach-Object { Log ('file: ' + $_.FullName.Substring($appDir.Length) + ' ' + $_.Length); Copy-Item $_.FullName ("$OutDir\files\" + $_.Name) -Force }
}
Stop-App 'start-ccm.ps1'
