#Requires -Modules Pester
# Catalog builder and creator scripts (Q-274, CCM-1 and CCM-2). A script runs only when it stays under the folder of the
# tool and a pinned hash or a valid signature vouches for it. The child process has a time limit and a cap on the output.
# The signature check is a mock. Scripts are small files in $TestDrive.

BeforeAll {
    . "$PSScriptRoot\TestHelpers.ps1"
    Import-AppModule
    # The ConfigMgr cmdlet does not exist on a build runner; a stub lets the mock work there.
    $script:Stubs = New-CmStub -Name Get-CMDeviceCollection
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Pwsh = (Get-Process -Id $PID).Path
    Mock Write-Log {} -ModuleName CCMCommon
    Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null } } -ModuleName CCMCommon

    function script:New-TrustMetadata {
        @{
            Id = 'cve-2026-0001'; Version = '1.0.0'; DisplayName = 'Fix'; Subcategory = 'Hardening'; Mechanism = 'Registry'; Status = 'Active'
            Description = 'd'; Severity = 'High'; Cves = @('CVE-2026-0001'); TenablePlugins = @(12345); KbReferences = @('KB1')
            OsScope = @{ Client = @('Win11'); Server = @('2022') }; RebootRequired = $false
            RegistrySurface = @(@{ Hive = 'HKLM'; KeyPath = 'SOFTWARE\X'; Values = @('A') })
            Builder = @{ ScriptPath = 'New-X.ps1'; Parameters = @(@{ Name = 'SiteCode'; Type = 'String'; Required = $true; Default = $null; Description = 'site' }) }
            DependsOn = @(@{ Type = 'Collection'; Name = 'All Servers'; CreatedBy = $null }); Produces = @{ ConfigurationItems = @('CI'); ConfigurationBaselines = @('CB') }
        }
    }

    function script:New-ToolFolder {
        # A tool folder with Catalog\Group\Entry and one script in the entry. Returns the paths.
        param([string]$Name, [string]$Text = '"hello"')
        $root = Join-Path $TestDrive $Name
        $entry = Join-Path $root 'Catalog\Group\Entry'
        New-Item -ItemType Directory -Path $entry -Force | Out-Null
        $script = Join-Path $entry 'New-X.ps1'
        Set-Content -LiteralPath $script -Value $Text -Encoding Ascii
        [pscustomobject]@{ Root = $root; Entry = $entry; Script = $script; Key = 'Catalog/Group/Entry/New-X.ps1' }
    }
}

AfterAll {
    Remove-CmStub -Name $script:Stubs
    Remove-Variable -Name Fx -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Get-CcmScriptHash' {
    It 'gives the same value for CRLF and for LF' {
        $a = Join-Path $TestDrive 'crlf.ps1'; $b = Join-Path $TestDrive 'lf.ps1'
        [IO.File]::WriteAllBytes($a, [Text.Encoding]::ASCII.GetBytes("one`r`ntwo`r`n"))
        [IO.File]::WriteAllBytes($b, [Text.Encoding]::ASCII.GetBytes("one`ntwo`n"))
        Get-CcmScriptHash -Path $a | Should -Be (Get-CcmScriptHash -Path $b)
    }

    It 'ignores a byte order mark' {
        $a = Join-Path $TestDrive 'bom.ps1'; $b = Join-Path $TestDrive 'nobom.ps1'
        [IO.File]::WriteAllBytes($a, ([byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::ASCII.GetBytes('x')))
        [IO.File]::WriteAllBytes($b, [Text.Encoding]::ASCII.GetBytes('x'))
        Get-CcmScriptHash -Path $a | Should -Be (Get-CcmScriptHash -Path $b)
    }

    It 'changes with one different character' {
        $a = Join-Path $TestDrive 'h1.ps1'; $b = Join-Path $TestDrive 'h2.ps1'
        Set-Content -LiteralPath $a -Value 'abc' -Encoding Ascii
        Set-Content -LiteralPath $b -Value 'abd' -Encoding Ascii
        Get-CcmScriptHash -Path $a | Should -Not -Be (Get-CcmScriptHash -Path $b)
    }

    It 'returns 64 upper-case hex digits' {
        $a = Join-Path $TestDrive 'h3.ps1'
        Set-Content -LiteralPath $a -Value 'abc' -Encoding Ascii
        Get-CcmScriptHash -Path $a | Should -MatchExactly '^[0-9A-F]{64}$'
    }
}

Describe 'Resolve-CatalogScriptPath' {
    BeforeAll { $script:T = New-ToolFolder -Name 'resolve' }

    It 'accepts a script inside the entry folder' {
        $r = Resolve-CatalogScriptPath -BasePath $script:T.Entry -RelativePath 'New-X.ps1' -ToolRoot $script:T.Root
        $r.IsContained | Should -BeTrue
        $r.Path | Should -Be $script:T.Script
    }

    It 'accepts a path that climbs out of the entry but stays in the tool folder' {
        $r = Resolve-CatalogScriptPath -BasePath $script:T.Entry -RelativePath '..\..\..\New-Coll.ps1' -ToolRoot $script:T.Root
        $r.IsContained | Should -BeTrue
        $r.Path | Should -Be (Join-Path $script:T.Root 'New-Coll.ps1')
    }

    It 'refuses a path that leaves the tool folder: <Rel>' -ForEach @(
        @{ Rel = '..\..\..\..\x.ps1' }
        @{ Rel = '..\..\..\..\..\..\..\Windows\x.ps1' }
        @{ Rel = '..\..\..\..\resolve-other\x.ps1' }
    ) {
        $r = Resolve-CatalogScriptPath -BasePath $script:T.Entry -RelativePath $Rel -ToolRoot $script:T.Root
        $r.IsContained | Should -BeFalse
        $r.Path | Should -BeNullOrEmpty
        $r.Reason | Should -Not -BeNullOrEmpty
    }

    It 'refuses a rooted path: <Rel>' -ForEach @(
        @{ Rel = 'C:\Windows\x.ps1' }
        @{ Rel = '\\server\share\x.ps1' }
        @{ Rel = '\x.ps1' }
        @{ Rel = 'C:x.ps1' }
    ) {
        (Resolve-CatalogScriptPath -BasePath $script:T.Entry -RelativePath $Rel -ToolRoot $script:T.Root).IsContained | Should -BeFalse
    }

    It 'refuses an empty path and a path with an invalid character' -ForEach @(@{ Rel = '' }, @{ Rel = '   ' }, @{ Rel = "a`0b.ps1" }) {
        (Resolve-CatalogScriptPath -BasePath $script:T.Entry -RelativePath $Rel -ToolRoot $script:T.Root).IsContained | Should -BeFalse
    }

    It 'refuses a path through a junction that points out of the tool folder' {
        $outside = Join-Path $TestDrive 'resolve-junction-target'
        New-Item -ItemType Directory -Path $outside -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $outside 'x.ps1') -Value '"x"' -Encoding Ascii
        $link = Join-Path $script:T.Root 'Linked'
        New-Item -ItemType Junction -Path $link -Target $outside | Out-Null
        try {
            $r = Resolve-CatalogScriptPath -BasePath $script:T.Root -RelativePath 'Linked\x.ps1' -ToolRoot $script:T.Root
            $r.IsContained | Should -BeFalse
            $r.Reason | Should -BeLike '*link*'
            $pin = @{ 'Linked/x.ps1' = (Get-CcmScriptHash -Path (Join-Path $link 'x.ps1')) }
            (Test-CatalogScriptAllowed -FullPath (Join-Path $link 'x.ps1') -ToolRoot $script:T.Root -PinnedHash $pin).Allowed | Should -BeFalse
        } finally { (Get-Item -LiteralPath $link -Force).Delete() }
    }

    It 'does not accept a folder whose name only starts like the tool folder' {
        $sibling = $script:T.Root + '-evil'
        $r = Resolve-CatalogScriptPath -BasePath $sibling -RelativePath 'x.ps1' -ToolRoot $script:T.Root
        $r.IsContained | Should -BeFalse
    }
}

Describe 'Test-CatalogScriptAllowed' {
    BeforeAll { $script:T = New-ToolFolder -Name 'allowed' }

    It 'allows a script whose hash is pinned' {
        $pin = @{ $script:T.Key = (Get-CcmScriptHash -Path $script:T.Script) }
        $r = Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash $pin
        $r.Allowed | Should -BeTrue
        $r.Method | Should -Be 'Pinned hash'
        $r.Refusal | Should -BeNullOrEmpty
    }

    It 'reads the pinned key without regard to case' {
        $pin = @{ $script:T.Key.ToUpper() = (Get-CcmScriptHash -Path $script:T.Script).ToLower() }
        (Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash $pin).Allowed | Should -BeTrue
    }

    It 'refuses a script that has no pinned hash and no signature' {
        $r = Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash @{}
        $r.Allowed | Should -BeFalse
        $r.Refusal | Should -BeLike '*no pinned hash*NotSigned*'
    }

    It 'refuses a script whose text changed after it was pinned' {
        $pin = @{ $script:T.Key = (Get-CcmScriptHash -Path $script:T.Script) }
        Add-Content -LiteralPath $script:T.Script -Value '# changed'
        try {
            $r = Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash $pin
            $r.Allowed | Should -BeFalse
            $r.Refusal | Should -BeLike '*differs from the pinned hash*'
        } finally { Set-Content -LiteralPath $script:T.Script -Value '"hello"' -Encoding Ascii }
    }

    It 'allows a script with a valid signature and names the signer' {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Test Signer' } } } -ModuleName CCMCommon
        $r = Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash @{}
        $r.Allowed | Should -BeTrue
        $r.Method | Should -Be 'Signature'
        $r.Detail | Should -Be 'CN=Test Signer'
    }

    It 'refuses a signature that is not valid: <Status>' -ForEach @(@{ Status = 'HashMismatch' }, @{ Status = 'NotTrusted' }, @{ Status = 'UnknownError' }) {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = $global:Fx; SignerCertificate = $null } } -ModuleName CCMCommon
        $global:Fx = $Status
        (Test-CatalogScriptAllowed -FullPath $script:T.Script -ToolRoot $script:T.Root -PinnedHash @{}).Allowed | Should -BeFalse
    }

    It 'refuses a script outside the tool folder even when it is signed and pinned' {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Test Signer' } } } -ModuleName CCMCommon
        $outside = Join-Path $TestDrive 'outside.ps1'
        Set-Content -LiteralPath $outside -Value '"x"' -Encoding Ascii
        $r = Test-CatalogScriptAllowed -FullPath $outside -ToolRoot $script:T.Root -PinnedHash @{ 'outside.ps1' = (Get-CcmScriptHash -Path $outside) }
        $r.Allowed | Should -BeFalse
        $r.Refusal | Should -BeLike '*not under the folder of this tool*'
    }

    It 'refuses a script that does not exist' {
        $r = Test-CatalogScriptAllowed -FullPath (Join-Path $script:T.Entry 'missing.ps1') -ToolRoot $script:T.Root -PinnedHash @{}
        $r.Allowed | Should -BeFalse
        $r.Refusal | Should -BeLike '*was not found*'
    }
}

Describe 'The scripts that ship with the tool' {
    BeforeAll {
        $script:Shipped = @(Get-ChildItem -LiteralPath (Join-Path $script:Repo 'Catalog') -Recurse -Filter '*.ps1' -File)
        $script:Pins = Get-CcmPinnedScriptHash -ToolRoot $script:Repo
    }

    It 'finds the shipped scripts and the pinned list' {
        $script:Shipped.Count | Should -BeGreaterThan 0
        $script:Pins.Count | Should -Be $script:Shipped.Count
    }

    It 'pins every shipped script with its current hash (run tools\Update-TrustedScripts.ps1 after a change)' {
        $bad = foreach ($f in $script:Shipped) {
            $r = Test-CatalogScriptAllowed -FullPath $f.FullName -ToolRoot $script:Repo -PinnedHash $script:Pins
            if (-not ($r.Allowed -and $r.Method -eq 'Pinned hash')) { $f.Name }
        }
        @($bad) | Should -BeNullOrEmpty
    }

    It 'lists no script that is not shipped' {
        $stale = foreach ($k in $script:Pins.Keys) { if (-not (Test-Path -LiteralPath (Join-Path $script:Repo ($k -replace '/', '\')))) { $k } }
        @($stale) | Should -BeNullOrEmpty
    }

    It 'has a builder path inside the entry folder for every entry' {
        $index = @(Get-CatalogIndex -CatalogPath (Join-Path $script:Repo 'Catalog') -ToolRoot $script:Repo)
        $index.Count | Should -BeGreaterThan 0
        @($index | Where-Object { -not $_.IsValid }) | Should -BeNullOrEmpty
        foreach ($e in $index) { $e.BuilderPath | Should -BeLike ((Join-Path $script:Repo 'Catalog') + '*') }
    }

    It 'starts every deploy in the detect mode' {
        foreach ($f in Get-ChildItem -LiteralPath (Join-Path $script:Repo 'Catalog') -Recurse -Filter 'metadata.psd1' -File) {
            $m = Import-PowerShellDataFile -LiteralPath $f.FullName
            $p = @($m.Builder.Parameters | Where-Object { $_.Name -eq 'DetectOnly' })
            $p.Count | Should -Be 1 -Because $f.FullName
            $p[0].Default | Should -BeTrue -Because $f.FullName
        }
    }
}

Describe 'Catalog metadata paths' {
    It 'refuses a builder path that is rooted or climbs: <Path>' -ForEach @(
        @{ Path = '..\x.ps1' }, @{ Path = 'sub\..\..\x.ps1' }, @{ Path = 'C:\x.ps1' }, @{ Path = '\\srv\s\x.ps1' }, @{ Path = '../x.ps1' }
    ) {
        $m = New-TrustMetadata; $m.Builder.ScriptPath = $Path
        $r = Test-CatalogMetadata -Metadata $m
        $r.IsValid | Should -BeFalse
        ($r.Errors -join '|') | Should -BeLike '*Builder.ScriptPath must be a relative path inside the entry folder*'
    }

    It 'accepts a plain builder path and a subfolder' -ForEach @(@{ Path = 'New-X.ps1' }, @{ Path = 'sub\New-X.ps1' }, @{ Path = 'a..b.ps1' }) {
        $m = New-TrustMetadata; $m.Builder.ScriptPath = $Path
        (Test-CatalogMetadata -Metadata $m).IsValid | Should -BeTrue
    }

    It 'refuses a rooted creator path and allows a relative one that climbs' {
        $m = New-TrustMetadata; $m.DependsOn = @(@{ Type = 'Collection'; Name = 'C'; CreatedBy = 'C:\x.ps1' })
        (Test-CatalogMetadata -Metadata $m).IsValid | Should -BeFalse
        $m.DependsOn = @(@{ Type = 'Collection'; Name = 'C'; CreatedBy = '../../../Collections/New-C.ps1' })
        (Test-CatalogMetadata -Metadata $m).IsValid | Should -BeTrue
    }
}

Describe 'Get-CatalogIndex and the folder of the tool' {
    BeforeAll {
        function script:Write-Entry {
            param($Root, [string]$ScriptPath)
            $dir = Join-Path $Root 'Catalog\Hardening\Sample'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $m = New-TrustMetadata
            $m.Subcategory = 'Hardening'; $m.Builder.ScriptPath = $ScriptPath
            $text = @"
@{
    Id = '$($m.Id)'; Version = '1.0.0'; DisplayName = 'Fix'; Subcategory = 'Hardening'; Mechanism = 'Registry'; Status = 'Active'
    Description = 'd'; Severity = 'High'; Cves = @('CVE-2026-0001'); TenablePlugins = @(12345); KbReferences = @('KB1')
    OsScope = @{ Client = @('Win11'); Server = @('2022') }; RebootRequired = `$false
    RegistrySurface = @(@{ Hive = 'HKLM'; KeyPath = 'SOFTWARE\X'; Values = @('A') })
    Builder = @{ ScriptPath = '$ScriptPath'; Parameters = @(@{ Name = 'SiteCode'; Type = 'String'; Required = `$true; Default = `$null; Description = 'site' }) }
    DependsOn = @(); Produces = @{ ConfigurationItems = @('CI'); ConfigurationBaselines = @('CB') }
}
"@
            Set-Content -LiteralPath (Join-Path $dir 'metadata.psd1') -Value $text -Encoding Ascii
            Set-Content -LiteralPath (Join-Path $dir 'New-X.ps1') -Value '"x"' -Encoding Ascii
        }
    }

    It 'gives a valid entry a builder path inside the tool folder' {
        $root = Join-Path $TestDrive 'idx1'
        Write-Entry -Root $root -ScriptPath 'New-X.ps1'
        $e = @(Get-CatalogIndex -CatalogPath (Join-Path $root 'Catalog') -ToolRoot $root)
        $e[0].IsValid | Should -BeTrue
        $e[0].BuilderPath | Should -Be (Join-Path $root 'Catalog\Hardening\Sample\New-X.ps1')
    }

    It 'marks an entry invalid when its builder path climbs out of the folder' {
        $root = Join-Path $TestDrive 'idx2'
        Write-Entry -Root $root -ScriptPath '..\..\..\..\evil.ps1'
        $e = @(Get-CatalogIndex -CatalogPath (Join-Path $root 'Catalog') -ToolRoot $root)
        $e[0].IsValid | Should -BeFalse
        $e[0].BuilderPath | Should -BeNullOrEmpty
        ($e[0].ValidationErrors -join '|') | Should -BeLike '*Builder.ScriptPath*'
    }

    It 'marks an entry invalid when the catalog is not under the tool folder' {
        $root = Join-Path $TestDrive 'idx3-catalog-elsewhere'
        Write-Entry -Root $root -ScriptPath 'New-X.ps1'
        $e = @(Get-CatalogIndex -CatalogPath (Join-Path $root 'Catalog') -ToolRoot (Join-Path $TestDrive 'idx3-tool'))
        $e[0].IsValid | Should -BeFalse
        ($e[0].ValidationErrors -join '|') | Should -BeLike '*not under the folder of this tool*'
    }
}

Describe 'Invoke-CatalogBuilder checks' {
    BeforeAll {
        $script:T = New-ToolFolder -Name 'builder' -Text 'Set-Content -LiteralPath (Join-Path $PSScriptRoot "ran.txt") -Value "yes"'
        $script:Entry = [pscustomobject]@{ BuilderPath = $script:T.Script; Builder = [pscustomobject]@{ Parameters = @() } }
        $script:Marker = Join-Path $script:T.Entry 'ran.txt'
    }
    BeforeEach { Remove-Item -LiteralPath $script:Marker -Force -ErrorAction SilentlyContinue }

    It 'does not start a script that no hash or signature vouches for' {
        { Invoke-CatalogBuilder -Entry $script:Entry -ToolRoot $script:T.Root -PinnedHash @{} -PowerShellPath $script:Pwsh } | Should -Throw '*not vouched for*'
        Test-Path -LiteralPath $script:Marker | Should -BeFalse
    }

    It 'does not start a script outside the tool folder' {
        $entry = [pscustomobject]@{ BuilderPath = $script:T.Script; Builder = [pscustomobject]@{ Parameters = @() } }
        $pin = @{ $script:T.Key = (Get-CcmScriptHash -Path $script:T.Script) }
        { Invoke-CatalogBuilder -Entry $entry -ToolRoot (Join-Path $TestDrive 'other-root') -PinnedHash $pin -PowerShellPath $script:Pwsh } | Should -Throw '*not under the folder of this tool*'
        Test-Path -LiteralPath $script:Marker | Should -BeFalse
    }

    It 'starts a pinned script' {
        $pin = @{ $script:T.Key = (Get-CcmScriptHash -Path $script:T.Script) }
        $r = Invoke-CatalogBuilder -Entry $script:Entry -ToolRoot $script:T.Root -PinnedHash $pin -PowerShellPath $script:Pwsh
        $r.Success | Should -BeTrue
        Test-Path -LiteralPath $script:Marker | Should -BeTrue
    }

    It 'starts nothing under -WhatIf' {
        $pin = @{ $script:T.Key = (Get-CcmScriptHash -Path $script:T.Script) }
        Invoke-CatalogBuilder -Entry $script:Entry -ToolRoot $script:T.Root -PinnedHash $pin -PowerShellPath $script:Pwsh -WhatIf | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:Marker | Should -BeFalse
    }
}

Describe 'Invoke-CcmScriptFile' {
    BeforeAll {
        function script:New-Script { param([string]$Name, [string]$Text) $p = Join-Path $TestDrive $Name; Set-Content -LiteralPath $p -Value $Text -Encoding Ascii; $p }
    }

    It 'returns the exit code and the output of both streams' -ForEach @(@{ Code = 0; Ok = $true }, @{ Code = 3; Ok = $false }) {
        $s = New-Script -Name "exit$Code.ps1" -Text ('"out line"' + "`r`n" + '[Console]::Error.WriteLine("err line")' + "`r`n" + "exit $Code")
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh
        $r.ExitCode | Should -Be $Code
        $r.Success | Should -Be $Ok
        $r.Output | Should -Contain 'out line'
        $r.Output | Should -Contain 'err line'
    }

    It 'passes an argument with spaces and quotes as one value: <V>' -ForEach @(
        @{ V = 'a b' }, @{ V = 'a "quoted" b' }, @{ V = 'ends with backslash\' }, @{ V = '$(calc)' }, @{ V = 'a;b' }
    ) {
        $s = New-Script -Name 'echo.ps1' -Text 'param($Value, $Other) "[$Value]"; "[$Other]"'
        $r = Invoke-CcmScriptFile -ScriptPath $s -ArgumentList @('-Value', $V, '-Other', 'x y') -PowerShellPath $script:Pwsh
        $r.Output | Should -Contain ('[' + $V + ']')
        $r.Output | Should -Contain '[x y]'
    }

    It 'stops a script that runs past the time limit' {
        $s = New-Script -Name 'slow.ps1' -Text 'Start-Sleep -Seconds 120'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh -TimeoutSeconds 2
        $r.TimedOut | Should -BeTrue
        $r.Success | Should -BeFalse
        ($r.Output -join '|') | Should -BeLike '*did not end within 2 seconds*'
    }

    It 'stops a script when the cancel flag is set' {
        $s = New-Script -Name 'cancel.ps1' -Text 'Start-Sleep -Seconds 120'
        $cancel = [hashtable]::Synchronized(@{ Requested = $true })
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh -CancelState $cancel
        $r.Canceled | Should -BeTrue
        $r.Success | Should -BeFalse
    }

    It 'keeps at most the capped number of lines and says so' {
        $s = New-Script -Name 'loud.ps1' -Text '1..500 | ForEach-Object { "line $_" }'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh -MaxLines 50
        $r.Truncated | Should -BeTrue
        @($r.Output).Count | Should -Be 51
        $r.Output[0] | Should -Be 'line 1'
        $r.Output[-1] | Should -BeLike 'The output was cut after 50 lines.'
        $r.ExitCode | Should -Be 0
    }

    It 'drops the rest of a very long line and keeps the next line' {
        $s = New-Script -Name 'wide2.ps1' -Text '[Console]::Out.Write(("y" * 20000) + "`n" + "after")'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh
        $r.Output[0].Length | Should -Be 4000
        $r.Output | Should -Contain 'after'
    }

    It 'holds a child that closed its streams and runs on to the time limit' {
        $s = New-Script -Name 'closed.ps1' -Text '[Console]::Out.Close(); [Console]::Error.Close(); Start-Sleep -Seconds 120'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh -TimeoutSeconds 3
        $r.TimedOut | Should -BeTrue
    }

    It 'cuts a very long line' {
        $s = New-Script -Name 'wide.ps1' -Text '"x" * 9000'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh
        $r.Output[0].Length | Should -Be 4000
    }

    It 'does not wait for input' {
        $s = New-Script -Name 'ask.ps1' -Text '$a = Read-Host "name"; "got [$a]"'
        $r = Invoke-CcmScriptFile -ScriptPath $s -PowerShellPath $script:Pwsh -TimeoutSeconds 60
        $r.TimedOut | Should -BeFalse
    }
}

Describe 'ConvertTo-CcmProcessArgument' {
    It 'quotes <Raw> as <Expected>' -ForEach @(
        @{ Raw = 'plain'; Expected = 'plain' }
        @{ Raw = ''; Expected = '""' }
        @{ Raw = 'a b'; Expected = '"a b"' }
        @{ Raw = 'a"b'; Expected = '"a\"b"' }
        @{ Raw = 'a b\'; Expected = '"a b\\"' }
        @{ Raw = 'x\"y'; Expected = '"x\\\"y"' }
    ) {
        $quoted = & (Get-Module CCMCommon) { param($v) ConvertTo-CcmProcessArgument -Value $v } $Raw
        $quoted | Should -BeExactly $Expected
    }
}

Describe 'Creator scripts' {
    BeforeAll {
        $script:T = New-ToolFolder -Name 'creator'
        $script:Creator = Join-Path $script:T.Root 'Collections\New-C.ps1'
        New-Item -ItemType Directory -Path (Split-Path $script:Creator) -Force | Out-Null
        Set-Content -LiteralPath $script:Creator -Value 'param($SiteCode, $SiteServer) "code=$SiteCode server=$SiteServer"' -Encoding Ascii
        $script:Dep = [pscustomobject]@{ Type = 'Collection'; Name = 'C'; CreatedBy = '../../../Collections/New-C.ps1' }
        $script:Pin = @{ 'Collections/New-C.ps1' = (Get-CcmScriptHash -Path $script:Creator) }
    }

    It 'checks a creator that is inside the tool folder and pinned' {
        $c = Get-CatalogCreatorCheck -Dependency $script:Dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash $script:Pin
        $c.Allowed | Should -BeTrue
        $c.Path | Should -Be $script:Creator
    }

    It 'refuses a creator that leaves the tool folder' {
        $dep = [pscustomobject]@{ Type = 'Collection'; Name = 'C'; CreatedBy = '../../../../../x.ps1' }
        $c = Get-CatalogCreatorCheck -Dependency $dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash $script:Pin
        $c.Allowed | Should -BeFalse
        $c.Refusal | Should -BeLike '*creator script path*not allowed*'
    }

    It 'refuses a creator that is not vouched for' {
        (Get-CatalogCreatorCheck -Dependency $script:Dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash @{}).Allowed | Should -BeFalse
    }

    It 'refuses a dependency with no creator' {
        $dep = [pscustomobject]@{ Type = 'Collection'; Name = 'C'; CreatedBy = $null }
        (Get-CatalogCreatorCheck -Dependency $dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash $script:Pin).Refusal | Should -BeLike '*no creator*'
    }

    It 'runs a pinned creator with the site code and the site server' {
        $r = Invoke-CatalogCreator -Dependency $script:Dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash $script:Pin -SiteCode 'MCM' -SiteServer 'cm01.contoso.com' -PowerShellPath $script:Pwsh
        $r.Success | Should -BeTrue
        $r.Output | Should -Contain 'code=MCM server=cm01.contoso.com'
    }

    It 'throws and runs nothing for a creator that is not vouched for' {
        { Invoke-CatalogCreator -Dependency $script:Dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root -PinnedHash @{} -SiteCode 'MCM' -SiteServer 'cm01' -PowerShellPath $script:Pwsh } | Should -Throw '*not vouched for*'
    }

    It 'reports a creator outside the folder as one that cannot be created' {
        Mock Get-CMDeviceCollection { } -ModuleName CCMCommon
        $dep = [pscustomobject]@{ Type = 'Collection'; Name = 'n'; CreatedBy = '..\..\..\..\..\x.ps1' }
        $r = Test-CatalogDependency -Dependency $dep -EntryPath $script:T.Entry -ToolRoot $script:T.Root
        $r.CanCreate | Should -BeFalse
        $r.CreatorRefusal | Should -Not -BeNullOrEmpty
    }
}
