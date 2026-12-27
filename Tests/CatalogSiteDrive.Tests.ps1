#Requires -Modules Pester
# The drive step of the catalog builders. The console can save one site code for two servers, so a drive of the site
# code can name a server other than the one the builder was started with. The function runs here with stand-ins for the
# drive and location commands. No ConfigMgr module is loaded and no site drive is opened.

BeforeDiscovery {
    . "$PSScriptRoot\SourceFiles.ps1"
    $script:Root = Join-Path (Split-Path -Parent $PSScriptRoot) 'Catalog'
    $script:Cases = @(Get-ChildItem -LiteralPath $script:Root -Filter '*.ps1' -File -Recurse | Select-SourceFile -Root $script:Root |
            Where-Object { $_.Name -notlike '*.Tests.ps1' -and (Get-Content -LiteralPath $_.FullName -Raw) -match 'PSProvider CMSite' } |
            ForEach-Object { @{ Path = $_.FullName; Name = $_.Name } })
}

BeforeAll {
    . "$PSScriptRoot\SourceFiles.ps1"
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Root = Join-Path $script:Repo 'Catalog'

    function script:Get-ScriptAst {
        param([string]$Path)
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    }

    function script:Get-DriveStep {
        param([string]$Path, [string]$Name = 'Enter-CMSiteDrive')
        @((Get-ScriptAst -Path $Path).FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true))
    }

    function script:Get-NormalText {
        param([string]$Text)
        (($Text -split '\r?\n') | ForEach-Object { $_.Trim() }) -join "`n"
    }

    $reference = @(Get-ChildItem -LiteralPath $script:Root -Filter 'New-AutorunDisableBaseline.ps1' -File -Recurse | Select-SourceFile -Root $script:Root)[0]
    $script:Reference = (Get-DriveStep -Path $reference.FullName)[0].Extent.Text
    $script:ExitReference = (Get-DriveStep -Path $reference.FullName -Name 'Exit-CMSiteDrive')[0].Extent.Text
    $script:ResolverReference = (Get-DriveStep -Path $reference.FullName -Name 'Resolve-CMSiteHostName')[0].Extent.Text
    $script:ResolverPath = $reference.FullName

    function script:Invoke-ScriptEnd {
        # Runs the finally block of a script after its drive step replaced a drive, with the first location on that drive.
        param([string]$Path, [switch]$RestoreFails)
        $try = (Get-ScriptAst -Path $Path).Find({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $n.Finally -and $n.Finally.Extent.Text -match '(?m)^\s*Exit-CMSiteDrive -Location \$\w+\s*$' }, $true)
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript({
                    param($Functions, $End, $RestoreFails)
                    $global:Calls = New-Object System.Collections.Generic.List[string]
                    $global:Drive = [pscustomobject]@{ Name = 'ZZQ'; Root = 'newcm' }
                    $global:RestoreFails = $RestoreFails
                    function global:Get-PSDrive { [CmdletBinding()] param($Name, $PSProvider) $global:Drive }
                    function global:Remove-PSDrive { [CmdletBinding(SupportsShouldProcess)] param($LiteralName, $PSProvider, [switch]$Force) if ($PSCmdlet.ShouldProcess("$PSProvider $LiteralName")) { $global:Drive = $null } }
                    function global:New-PSDrive {
                        [CmdletBinding(SupportsShouldProcess)] param($Name, $PSProvider, $Root, $Description, $Scope, [System.Management.Automation.PSCredential][System.Management.Automation.Credential()]$Credential)
                        $null = $PSCmdlet.ShouldProcess($Name)
                        if ($global:RestoreFails) { throw "The server $Root does not answer." }
                        $global:Drive = [pscustomobject]@{ Name = $Name; Root = $Root }
                    }
                    function global:Test-Path { [CmdletBinding()] param([Parameter(Position = 0)]$Path, $LiteralPath) -not ("$LiteralPath$Path" -like 'ZZQ:*' -and -not $global:Drive) }
                    function global:Set-Location {
                        [CmdletBinding()] param([Parameter(Position = 0)]$Path, $LiteralPath)
                        $target = "$LiteralPath$Path"
                        if ($target -like 'ZZQ:*' -and -not $global:Drive) { throw "Cannot find drive. A drive with the name 'ZZQ' does not exist." }
                        $global:Calls.Add("go $target")
                    }
                    function global:Get-Location { [pscustomobject]@{ Drive = [pscustomobject]@{ Name = 'ZZQ' }; Path = 'ZZQ:\' } }
                    function global:Write-Host { param([Parameter(Position = 0)]$Object) $global:Calls.Add("say $Object") }
                    function global:Write-Warning { param([Parameter(Position = 0)]$Message) $global:Calls.Add("warn $Message") }
                    . ([scriptblock]::Create($Functions))
                    $script:ReplacedSiteDrive = [pscustomobject]@{ Name = 'ZZQ'; Root = 'oldcm'; Description = ''; Credential = [System.Management.Automation.PSCredential]::Empty; Server = 'newcm' }
                    $originalLocation = [pscustomobject]@{ Drive = [pscustomobject]@{ Name = 'ZZQ' }; Path = 'ZZQ:\DeviceCollection' }
                    $script:CreatedSiteDrive = $null
                    $objOriginalLocation = $originalLocation
                    $AssumeConnected = $false
                    $ErrorActionPreference = 'Stop'
                    $failure = ''
                    try { . ([scriptblock]::Create(". $End")) }
                    catch { $failure = $_.Exception.Message }
                    [pscustomobject]@{ Failure = $failure; Calls = @($global:Calls) }
                }).AddArgument($script:Reference + "`n" + $script:ExitReference).AddArgument($try.Finally.Extent.Text).AddArgument([bool]$RestoreFails)
            return @($shell.Invoke())[0]
        }
        finally { $shell.Dispose() }
    }

    function script:Invoke-DriveStep {
        param([string]$DriveRoot, [string]$Server, [string]$Current = 'C', [string[]]$NewFailsFor = @(), [switch]$NoSite, [switch]$End, [switch]$WithAccount, [switch]$Gone,
            [string]$SiteCode = 'ZZQ', [string]$Connected = 'ZZQ', [string]$Dns = '', [string]$ConnectedTo = '', [switch]$RemoveFailsAtEnd)
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript({
                    param($Functions, $DriveRoot, $Server, $Current, $NewFailsFor, $NoSite, $End, $WithAccount, $Gone, $Case)
                    $global:Calls = New-Object System.Collections.Generic.List[string]
                    $global:Credentials = New-Object System.Collections.Generic.List[string]
                    $global:Gone = $Gone
                    $credential = [System.Management.Automation.PSCredential]::Empty
                    if ($WithAccount) { $credential = New-Object System.Management.Automation.PSCredential('contoso\zz-user', (New-Object System.Security.SecureString)) }
                    $global:Drive = if ($DriveRoot) { [pscustomobject]@{ Name = 'ZZQ'; Root = $DriveRoot; Description = 'the console drive'; Credential = $credential } }
                    if ($global:Drive -and $Case.ConnectedTo) { $global:Drive | Add-Member -NotePropertyName Connection -NotePropertyValue ([pscustomobject]@{ NamedValueDictionary = @{ ProviderMachineName = $Case.ConnectedTo } }) }
                    $global:Case = $Case
                    $global:RemoveFailsFor = ''
                    function global:Resolve-CMSiteHostName { param($Name) if ($global:Case.Dns -and $Name) { $global:Case.Dns } }
                    function global:Invoke-CMWmiQuery { [CmdletBinding(SupportsShouldProcess)] param($Query) if ($PSCmdlet.ShouldProcess($Query)) { [pscustomobject]@{ ThisSiteCode = $global:Case.Connected } } }
                    $global:Current = $Current
                    $global:NewFailsFor = @($NewFailsFor)
                    $global:NoSite = $NoSite
                    function global:Get-PSDrive { [CmdletBinding()] param($Name, $PSProvider) $global:Drive }
                    function global:Remove-PSDrive {
                        [CmdletBinding(SupportsShouldProcess)] param($LiteralName, $PSProvider, [switch]$Force)
                        if ($global:RemoveFailsFor -eq $global:Drive.Root) { throw "The drive of $($global:Drive.Root) is in use." }
                        if (-not $PSCmdlet.ShouldProcess("$LiteralName")) { return }
                        if (-not $LiteralName -or $PSProvider -ne 'CMSite') { $global:Calls.Add('a removal that is not literal or not limited to CMSite') }
                        $global:Calls.Add("remove $($global:Drive.Root)"); $global:Drive = $null
                    }
                    function global:New-PSDrive {
                        [CmdletBinding(SupportsShouldProcess)] param($Name, $PSProvider, $Root, $Description, $Scope, [System.Management.Automation.PSCredential][System.Management.Automation.Credential()]$Credential)
                        $null = $PSCmdlet.ShouldProcess($Name)
                        if ($global:NewFailsFor -contains $Root) { throw "The server $Root does not answer." }
                        $global:Credentials.Add("$Root $(if ($PSBoundParameters.ContainsKey('Credential')) { $Credential.UserName } else { '-' })")
                        $global:Calls.Add("new $Root $Scope"); $global:Drive = [pscustomobject]@{ Name = $Name; Root = $Root; Description = $Description; Credential = $Credential }
                    }
                    function global:Test-Path {
                        [CmdletBinding()] param([Parameter(Position = 0)]$Path, $LiteralPath)
                        $target = "$LiteralPath$Path"
                        -not (($target -like 'ZZQ:*' -and -not $global:Drive) -or ($global:Gone -and $target -like 'C:*'))
                    }
                    function global:Set-Location {
                        [CmdletBinding()] param([Parameter(Position = 0)]$Path, $LiteralPath)
                        $target = if ($PSBoundParameters.ContainsKey('LiteralPath')) { [string]$LiteralPath } else { [string]$Path }
                        $global:Calls.Add($(if ($PSBoundParameters.ContainsKey('LiteralPath')) { "go $target" } else { "wildcard $target" }))
                        $global:Current = $target.Substring(0, $target.IndexOf(':'))
                    }
                    function global:Get-Location { [pscustomobject]@{ Drive = [pscustomobject]@{ Name = $global:Current }; Path = "$($global:Current):\start [1]" } }
                    function global:Get-CMSite { [CmdletBinding()] param($SiteCode) if (-not $global:NoSite) { $SiteCode } }
                    function global:Write-Host { param([Parameter(Position = 0)]$Object) $global:Calls.Add("say $Object") }
                    function global:Write-Warning { param([Parameter(Position = 0)]$Message) $global:Calls.Add("warn $Message") }
                    $ErrorActionPreference = 'Continue'
                    . ([scriptblock]::Create($Functions))
                    $start = Get-Location
                    try { Enter-CMSiteDrive -SiteCode $Case.SiteCode -Server $Server; $failure = '' }
                    catch { $failure = $_.Exception.Message }
                    if ($End -and -not $failure) {
                        if ($Case.RemoveFailsAtEnd) { $global:RemoveFailsFor = $global:Drive.Root }
                        Exit-CMSiteDrive -Location $start
                    }
                    [pscustomobject]@{ Failure = $failure; Calls = @($global:Calls); Root = [string]$global:Drive.Root; Description = [string]$global:Drive.Description; Current = $global:Current; Credentials = @($global:Credentials) }
                }).AddArgument($script:Reference + "`n" + $script:ExitReference).AddArgument($DriveRoot).AddArgument($Server).AddArgument($Current).AddArgument($NewFailsFor).AddArgument([bool]$NoSite).AddArgument([bool]$End).AddArgument([bool]$WithAccount).AddArgument([bool]$Gone).AddArgument(@{ SiteCode = $SiteCode; Connected = $Connected; Dns = $Dns; ConnectedTo = $ConnectedTo; RemoveFailsAtEnd = [bool]$RemoveFailsAtEnd })
            return @($shell.Invoke())[0]
        }
        finally { $shell.Dispose() }
    }
}

Describe 'The drive step' {
    It 'makes the drive for the server when there is none' {
        $r = Invoke-DriveStep -Server 'newcm'
        $r.Failure | Should -BeNullOrEmpty
        $r.Calls | Should -Be @('new newcm Global', 'go ZZQ:\', 'say Site ZZQ on newcm.')
    }

    It 'keeps a drive that names the server, also at the end' {
        $r = Invoke-DriveStep -DriveRoot 'NEWCM.contoso.com' -Server 'newcm.CONTOSO.com.' -End
        $r.Failure | Should -BeNullOrEmpty
        @($r.Calls -match '^(new|remove|warn) ') | Should -BeNullOrEmpty
        $r.Root | Should -Be 'NEWCM.contoso.com'
    }

    It 'replaces the drive <Root> when the builder was started for <Server>, and names both' -ForEach @(
        @{ Root = 'oldcm'; Server = 'newcm' }
        @{ Root = 'newcm'; Server = 'newcm.contoso.com' }
        @{ Root = 'newcm.contoso.com'; Server = 'newcm' }
        @{ Root = 'newcm.fabrikam.com'; Server = 'newcm.contoso.com' }
    ) {
        $r = Invoke-DriveStep -DriveRoot $Root -Server $Server
        $r.Failure | Should -BeNullOrEmpty
        $r.Calls | Should -Be @("remove $Root", "warn The drive ZZQ: names $Root. It names $Server until this script ends.", "new $Server Global", 'go ZZQ:\', "say Site ZZQ on $Server.")
    }

    It 'puts the replaced drive back at the end, with its description' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -End
        @($r.Calls | Select-Object -Last 5) | Should -Be @("go $env:SystemRoot", 'remove newcm', 'new oldcm Global', 'say The drive ZZQ: names oldcm again.', 'go C:\start [1]')
        $r.Root | Should -Be 'oldcm'
        $r.Description | Should -Be 'the console drive'
    }

    It 'warns with both servers when the drive cannot be put back at the end' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -NewFailsFor 'oldcm' -End
        $r.Failure | Should -BeNullOrEmpty
        @($r.Calls -like 'warn*')[-1] | Should -BeLike "warn The drive ZZQ: named oldcm before this script used newcm. It was not restored.*does not answer*To get it back, run this command, not the script: New-PSDrive -Name ZZQ -PSProvider CMSite -Root 'oldcm' -Scope Global*"
        $r.Calls[-1] | Should -Be 'go C:\start [1]'
    }

    It 'does not go back onto the replaced drive when it cannot be put back at the end' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Current 'ZZQ' -NewFailsFor 'oldcm' -End
        @($r.Calls -like 'go ZZQ:\start*') | Should -BeNullOrEmpty
    }

    It 'does not go back onto the replacement drive when it cannot be removed at the end' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Current 'ZZQ' -End -RemoveFailsAtEnd
        $r.Root | Should -Be 'newcm'
        @($r.Calls -like 'go ZZQ:\start*') | Should -BeNullOrEmpty
        $r.Calls[-1] | Should -BeLike 'warn The drive ZZQ: named oldcm before this script used newcm. It was not restored.*is in use*'
    }

    It 'goes back to the location on a drive that it did not replace' {
        $r = Invoke-DriveStep -DriveRoot 'newcm' -Server 'newcm' -Current 'ZZQ' -End
        $r.Calls[-1] | Should -Be 'go ZZQ:\start [1]'
        $r.Root | Should -Be 'newcm'
    }

    It 'removes the drive that it made at the end' {
        $r = Invoke-DriveStep -Server 'newcm' -End
        $r.Calls | Should -Be @('new newcm Global', 'go ZZQ:\', 'say Site ZZQ on newcm.', "go $env:SystemRoot", 'remove newcm', 'go C:\start [1]')
        $r.Root | Should -BeNullOrEmpty
    }

    It 'keeps the drive <Root> for <Server> when DNS and the connection of the drive give that computer' -ForEach @(
        @{ Root = 'newcm'; Server = 'newcm.contoso.com' }
        @{ Root = 'NEWCM.contoso.com'; Server = 'newcm' }
    ) {
        $r = Invoke-DriveStep -DriveRoot $Root -Server $Server -Dns 'newcm.contoso.com' -ConnectedTo 'NEWCM.contoso.com' -End
        $r.Failure | Should -BeNullOrEmpty
        @($r.Calls -match '^(new|remove|warn) ') | Should -BeNullOrEmpty
        $r.Root | Should -Be $Root
    }

    It 'replaces a drive in the other name form when <Case>' -ForEach @(
        @{ Case = 'its connection is to another computer'; Dns = 'newcm.contoso.com'; ConnectedTo = 'newcm.fabrikam.com' }
        @{ Case = 'it does not show its computer'; Dns = 'newcm.contoso.com'; ConnectedTo = '' }
        @{ Case = 'DNS gives another name'; Dns = 'newcm.fabrikam.com'; ConnectedTo = 'newcm.contoso.com' }
    ) {
        $r = Invoke-DriveStep -DriveRoot 'newcm' -Server 'newcm.contoso.com' -Dns $Dns -ConnectedTo $ConnectedTo
        $r.Failure | Should -BeNullOrEmpty
        $r.Calls[0] | Should -Be 'remove newcm'
        $r.Root | Should -Be 'newcm.contoso.com'
    }

    It 'puts the other drive back when the connection is to another site' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Connected 'CAS'
        $r.Failure | Should -Be "Cannot use site ZZQ on newcm. Nothing was changed. The site code asked for is ZZQ, but the connection to newcm is to site 'CAS'."
        $r.Root | Should -Be 'oldcm'
    }

    It 'refuses a drive that was there when its connection is to another site' {
        $r = Invoke-DriveStep -DriveRoot 'newcm' -Server 'newcm' -Connected 'CAS'
        $r.Failure | Should -BeLike "*to site 'CAS'."
        @($r.Calls -match '^(new|remove) ') | Should -BeNullOrEmpty
    }

    It 'refuses the site code <Code> before it looks at a drive' -ForEach @(
        @{ Code = 'ZZ*' }
        @{ Code = 'Z?Q' }
        @{ Code = 'ZZQ1' }
    ) {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -SiteCode $Code
        $r.Failure | Should -BeLike '*SiteCode*'
        $r.Calls | Should -BeNullOrEmpty
        $r.Root | Should -Be 'oldcm'
    }

    It 'asks DNS for the full name and gives nothing for a name that DNS does not know' {
        $text = (Get-ScriptAst -Path $script:ResolverPath).Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Resolve-CMSiteHostName' }, $true).Extent.Text
        . ([scriptblock]::Create($text))
        Resolve-CMSiteHostName -Name 'zzq-no-such-host.invalid' | Should -BeNullOrEmpty
        Resolve-CMSiteHostName -Name 'localhost' | Should -Not -BeNullOrEmpty
    }

    It 'puts the replaced drive back with its credential' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -End -WithAccount
        $r.Credentials | Should -Be @('newcm -', 'oldcm contoso\zz-user')
    }

    It 'passes no credential when the replaced drive has none' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -End
        $r.Credentials | Should -Be @('newcm -', 'oldcm -')
    }

    It 'gives the credential back when the other server cannot be reached' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -NewFailsFor 'newcm' -WithAccount
        $r.Credentials | Should -Be @('oldcm contoso\zz-user')
    }

    It 'keeps its own error when the first location is not there any more' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -NewFailsFor 'newcm' -Gone
        $r.Failure | Should -BeLike 'Cannot use site ZZQ on newcm. Nothing was changed.*'
        @($r.Calls -like 'go C:*') | Should -BeNullOrEmpty
    }

    It 'leaves the drive before it removes it' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Current 'ZZQ'
        $r.Calls[0] | Should -Be "go $env:SystemRoot"
        $r.Calls[1] | Should -Be 'remove oldcm'
    }

    It 'puts the other drive back when the server cannot be reached' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -NewFailsFor 'newcm'
        $r.Failure | Should -BeLike 'Cannot use site ZZQ on newcm. Nothing was changed. The server newcm does not answer.'
        @($r.Calls | Select-Object -Last 3) | Should -Be @('new oldcm Global', 'say The drive ZZQ: names oldcm again.', 'go C:\start [1]')
        $r.Root | Should -Be 'oldcm'
    }

    It 'goes back to the location on the site drive after it put the drive back' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Current 'ZZQ' -NewFailsFor 'newcm'
        $r.Calls[-1] | Should -Be 'go ZZQ:\start [1]'
        $r.Root | Should -Be 'oldcm'
    }

    It 'puts the other drive back when the new server returns no site' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -NoSite
        $r.Failure | Should -BeLike 'Cannot use site ZZQ on newcm. Nothing was changed. The server returns no site ZZQ.'
        $r.Root | Should -Be 'oldcm'
        $r.Current | Should -Be 'C'
    }

    It 'says that the drive is not restored when both servers fail' {
        $r = Invoke-DriveStep -DriveRoot 'oldcm' -Server 'newcm' -Current 'ZZQ' -NewFailsFor 'newcm', 'oldcm'
        $r.Failure | Should -BeLike 'Cannot use site ZZQ on newcm. Nothing was changed in the site. The drive ZZQ: for oldcm is not restored in this PowerShell session.*'
        $r.Calls[-1] | Should -BeLike 'warn The drive ZZQ: named oldcm before this script used newcm.*'
        $r.Root | Should -BeNullOrEmpty
    }

    It 'removes the drive that it made when the server returns no site' {
        $r = Invoke-DriveStep -Server 'newcm' -NoSite
        $r.Failure | Should -BeLike 'Cannot use site ZZQ on newcm. Nothing was changed.*'
        $r.Calls | Should -Be @('new newcm Global', 'go ZZQ:\', "go $env:SystemRoot", 'remove newcm', 'go C:\start [1]')
    }

    It 'keeps the drive that was there when its own server returns no site' {
        $r = Invoke-DriveStep -DriveRoot 'newcm' -Server 'newcm' -NoSite
        @($r.Calls -match '^(new|remove) ') | Should -BeNullOrEmpty
        $r.Root | Should -Be 'newcm'
    }
}

Describe 'The builders that open a site drive' {
    It 'finds all of them' {
        @(Get-ChildItem -LiteralPath $script:Root -Filter '*.ps1' -File -Recurse | Select-SourceFile -Root $script:Root | Where-Object { $_.Name -notlike '*.Tests.ps1' -and (Get-Content -LiteralPath $_.FullName -Raw) -match 'PSProvider CMSite' }).Count | Should -Be 16
    }

    It '<Name> has the same drive step and calls it with its server' -ForEach $script:Cases {
        $steps = @(Get-DriveStep -Path $Path)
        $steps.Count | Should -Be 1
        Get-NormalText -Text $steps[0].Extent.Text | Should -BeExactly (Get-NormalText -Text $script:Reference)
        $ast = Get-ScriptAst -Path $Path
        $calls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Enter-CMSiteDrive' }, $true))
        $calls.Count | Should -Be 1
        $calls[0].Extent.Text | Should -Match '-Server \$(SiteServer|SMSProvider|Server)$'
        $ends = @(Get-DriveStep -Path $Path -Name 'Exit-CMSiteDrive')
        $ends.Count | Should -Be 1
        Get-NormalText -Text $ends[0].Extent.Text | Should -BeExactly (Get-NormalText -Text $script:ExitReference)
        Get-NormalText -Text (Get-DriveStep -Path $Path -Name 'Resolve-CMSiteHostName')[0].Extent.Text | Should -BeExactly (Get-NormalText -Text $script:ResolverReference)
        $step = $steps[0].Extent
        $end = $ends[0].Extent
        $outside = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'New-PSDrive', 'Remove-PSDrive' }, $true) |
                Where-Object { -not (($_.Extent.StartOffset -ge $step.StartOffset -and $_.Extent.EndOffset -le $step.EndOffset) -or ($_.Extent.StartOffset -ge $end.StartOffset -and $_.Extent.EndOffset -le $end.EndOffset)) })
        $outside | Should -BeNullOrEmpty
    }

    It '<Name> runs the end of the drive step in a finally block and restores the location literally' -ForEach $script:Cases {
        $ast = Get-ScriptAst -Path $Path
        $finals = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $n.Finally -and $n.Finally.Extent.Text -match '(?m)^\s*Exit-CMSiteDrive -Location \$\w+\s*$' }, $true))
        $finals.Count | Should -Be 1
        $finals[0].Finally.Extent.Text | Should -Match 'Exit-CMSiteDrive -Location \$\w*[Oo]riginalLocation'
        # The end of the drive step decides the return to the first location: no other command does it.
        $finals[0].Finally.Extent.Text | Should -Not -Match 'Set-Location'
    }

    It '<Name> takes only a site code of three letters or digits' -ForEach $script:Cases {
        $parameter = (Get-ScriptAst -Path $Path).ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'SiteCode' }
        $pattern = ($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidatePattern' }).PositionalArguments[0].Value
        'MCM' -match $pattern | Should -BeTrue
        'MC*', 'MC?', 'MCMX', 'M' | ForEach-Object { $_ -match $pattern | Should -BeFalse }
    }

    It '<Name> goes back to the first location after it put the drive back' -ForEach $script:Cases {
        $r = Invoke-ScriptEnd -Path $Path
        $r.Failure | Should -BeNullOrEmpty
        $r.Calls[-1] | Should -Be 'go ZZQ:\DeviceCollection'
    }

    It '<Name> ends without a second error when the drive cannot be put back' -ForEach $script:Cases {
        $r = Invoke-ScriptEnd -Path $Path -RestoreFails
        $r.Failure | Should -BeNullOrEmpty
        $r.Calls[-1] | Should -BeLike 'warn The drive ZZQ: named oldcm before this script used newcm. It was not restored.*'
        @($r.Calls -like 'go ZZQ:*') | Should -BeNullOrEmpty
    }

    It '<Name> runs no site command before the drive step' -ForEach $script:Cases {
        $ast = Get-ScriptAst -Path $Path
        $call = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Enter-CMSiteDrive' }, $true))[0]
        $early = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -match '^[A-Za-z]+-CM[A-Z]' }, $true) | Where-Object {
                $parent = $_.Parent
                while ($parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $parent = $parent.Parent }
                -not $parent -and $_.Extent.StartOffset -lt $call.Extent.StartOffset
            })
        $early | Should -BeNullOrEmpty
    }
}

Describe 'The question before a catalog deploy' {
    It 'names the site and the SMS Provider' {
        $ast = Get-ScriptAst -Path (Join-Path $script:Repo 'start-ccm.ps1')
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-CatalogDeployMessage' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        $entry = [pscustomobject]@{ DisplayName = 'Sample'; Produces = @{ ConfigurationItems = @('Item'); ConfigurationBaselines = @('Baseline') } }
        $message = Get-CatalogDeployMessage -Entry $entry -Values @{ SiteCode = 'ZZQ'; SiteServer = 'newcm.contoso.com'; CollectionName = 'Pilot' }
        $message | Should -BeLike "Deploy 'Sample' to site ZZQ on newcm.contoso.com?*Target collection(s): Pilot"
    }
}

Describe 'The target of a catalog deploy' {
    BeforeAll {
        $script:Shell = Get-ScriptAst -Path (Join-Path $script:Repo 'start-ccm.ps1')
        $fn = $script:Shell.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-CatalogDeployRefusal' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
    }

    It 'allows the site and the SMS Provider of Options' {
        Get-CatalogDeployRefusal -Values @{ SiteCode = 'ZZQ'; SiteServer = ' NEWCM.contoso.com ' } -SiteCode 'zzq' -SMSProvider 'newcm.contoso.com' | Should -BeNullOrEmpty
    }

    It 'refuses <Name> <Value>' -ForEach @(
        @{ Name = 'SiteServer'; Value = 'oldcm' }
        @{ Name = 'SiteServer'; Value = 'newcm.contoso.com' }
        @{ Name = 'SiteServer'; Value = '' }
        @{ Name = 'SiteCode'; Value = 'OTH' }
    ) {
        $values = @{ SiteCode = 'ZZQ'; SiteServer = 'newcm' }
        $values[$Name] = $Value
        Get-CatalogDeployRefusal -Values $values -SiteCode 'ZZQ' -SMSProvider 'newcm' | Should -BeLike "Deploy refused: $Name is '$Value' and Options has *Nothing was changed."
    }

    It 'checks the target before the builder is posted' {
        $deploy = $script:Shell.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-CatalogDeploy' }, $true).Extent.Text
        $deploy.IndexOf('Get-CatalogDeployRefusal') | Should -BeGreaterThan 0
        $deploy.IndexOf('Get-CatalogDeployRefusal') | Should -BeLessThan $deploy.IndexOf('Invoke-CatalogBuilder')
        $deploy | Should -Match '(?s)if \(\$refusal\) \{[^}]*return'
    }
}

