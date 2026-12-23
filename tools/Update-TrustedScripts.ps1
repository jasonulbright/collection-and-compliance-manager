#Requires -Version 5.1
<#
.SYNOPSIS
    Rewrites Module\TrustedScripts.psd1 from the catalog scripts in the folder of the tool.

.DESCRIPTION
    A catalog builder or creator script runs only when its hash is in Module\TrustedScripts.psd1 or when it has a valid
    signature. Run this script after a change to a script under Catalog\. It lists every .ps1 file under Catalog\ with the
    hash that Get-CcmScriptHash returns. Review the change to the list before you commit it.

.EXAMPLE
    .\tools\Update-TrustedScripts.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Module\CCMCommon.psd1') -Force -DisableNameChecking

$catalog = Join-Path $root 'Catalog'
$lines = foreach ($file in (Get-ChildItem -LiteralPath $catalog -Recurse -Filter '*.ps1' -File | Sort-Object FullName)) {
    $key = $file.FullName.Substring($root.Length + 1).Replace('\', '/')
    "    '{0}' = '{1}'" -f $key, (Get-CcmScriptHash -Path $file.FullName)
}
$header = @(
    '# Pinned SHA-256 values of the catalog scripts that ship with this tool.'
    '# A catalog builder or creator script runs only when its text matches the value here or when it has a valid'
    '# Authenticode signature. The key is the path from the folder of the tool, with forward slashes. The value is the hash'
    '# that Get-CcmScriptHash returns (CRLF counts as LF). After a change to a script, run tools\Update-TrustedScripts.ps1.'
    '# This file is read from the tool folder only, never from the catalog folder.'
    '@{'
)
$text = (($header + $lines + '}') -join "`r`n") + "`r`n"
$target = Join-Path $root 'Module\TrustedScripts.psd1'
if ($PSCmdlet.ShouldProcess($target, 'Write the pinned script hashes')) {
    [IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output ('Wrote {0} hashes to {1}' -f @($lines).Count, $target)
}
