# D-72: the screenshots must not show the protected lab objects, whose names start with CMCO-CANARY. The capture runs this on the
# lab computer against its own copy of the app, never against the repository. It adds functions to the module of the copy that
# take the place of the ConfigMgr cmdlets inside the module and leave those objects out of the results. Nothing on the site changes.
param([Parameter(Mandatory)][string]$AppRoot)
$ErrorActionPreference = 'Stop'
$module = Join-Path $AppRoot 'Module\CCMCommon.psm1'
if (-not (Test-Path -LiteralPath $module)) { throw "The copy of the app has no $module. The canary filter (D-72) is not in place." }
$names = 'Get-CMDevice', 'Get-CMDeviceCollection', 'Get-CMCollection', 'Get-CMCollectionMember', 'Get-CMApplication', 'Get-CMConfigurationItem', 'Get-CMBaseline', 'Get-CMBaselineDeployment', 'Invoke-CMWmiQuery'
$lines = @('', '# Added to the lab copy by the capture (D-72).')
foreach ($name in $names) {
    $lines += 'function {0} {{ ConfigurationManager\{0} @args | Where-Object {{ "$($_.Name)|$($_.LocalizedDisplayName)|$($_.CollectionName)|$($_.SoftwareName)" -notmatch ''(^|\|)CMCO-CANARY'' }} }}' -f $name
}
Add-Content -LiteralPath $module -Value $lines -Encoding ASCII
