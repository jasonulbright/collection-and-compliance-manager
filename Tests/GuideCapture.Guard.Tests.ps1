#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Parse-only tests of the capture tool: the lab lock (D-16). Nothing runs and no window opens.
# One capture runs at a time on a lab computer. C:\guide\capture.lock is the shared lock.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:CapturePath = Join-Path $script:Root 'tools\guide-capture\Invoke-GuideCapture.ps1'
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:CapturePath, [ref]$null, [ref]$null)
    $script:Code = [regex]::Replace((Get-Content -LiteralPath $script:CapturePath -Raw), '(?s)<#.*?#>', '')
    $script:Try = $script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $false) | Select-Object -First 1
}

Describe 'The capture tool takes the lab lock' {
    It 'parses without an error' {
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($script:CapturePath, [ref]$null, [ref]$errors)
        @($errors) | Should -BeNullOrEmpty
    }

    It 'uses C:\guide\capture.lock and the text owner|pid|start' {
        $script:Code | Should -Match "\`$lockPath = 'C:\\guide\\capture\.lock'"
        $script:Code | Should -Match "\`$lockText = '\{0\}\|\{1\}\|\{2\}' -f \`$app, \`$PID"
    }

    It 'creates the lock with New-Item and treats an IOException as busy' {
        $script:Code | Should -Match 'New-Item -ItemType File -Path \$path -Value \$text -ErrorAction Stop'
        $script:Code | Should -Match 'catch \[System\.IO\.IOException\]'
        $script:Code | Should -Match "'held: \{0\}\|\{1\}'"
    }

    It 'never removes the lock of another owner and reports the holder (D-16)' {
        $script:Code | Should -Not -Match 'The stale lab lock|\$age -gt'
        $script:Code | Should -Match 'Waiting; the lock is not changed\.'
        ([regex]::Matches($script:Code, 'Remove-Item -LiteralPath \$path')).Count | Should -Be 1
        $script:Code | Should -Match '\(Get-Date\)\.AddMinutes\(\$LockWaitMinutes\)'
    }

    It 'refreshes the lock in the poll loop' {
        $script:Code | Should -Match 'LastWriteTime = Get-Date'
    }

    It 'takes the lock before it registers the scheduled task' {
        $body = $script:Try.Body.Extent.Text
        $lock = $body.IndexOf('$haveLock = $true')
        $register = $body.IndexOf('Register-ScheduledTask')
        $lock | Should -BeGreaterThan -1
        $register | Should -BeGreaterThan $lock
    }

    It 'releases the lock in the finally, only when this capture took it and the text is still its own' {
        $finally = $script:Try.Finally.Extent.Text
        $finally | Should -Match 'if \(\$haveLock\)'
        $finally | Should -Match '-eq \$text\)'
        $finally.IndexOf('Remove-Item -LiteralPath $path -Force') | Should -BeGreaterThan $finally.IndexOf('Unregister-ScheduledTask')
    }

    It 'stops no task, stops no process and deletes no folder when it never got the lock' {
        $guard = @($script:Try.Finally.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$haveLock' }, $true))
        $guarded = ($guard | ForEach-Object { $_.Extent.Text }) -join "`n"
        foreach ($text in 'Stop-ScheduledTask', 'stopRecorded', 'Unregister-ScheduledTask', 'Remove-Item $') {
            $all = ([regex]::Matches($script:Try.Finally.Extent.Text, [regex]::Escape($text))).Count
            $all | Should -BeGreaterThan 0 -Because $text
            ([regex]::Matches($guarded, [regex]::Escape($text))).Count | Should -BeGreaterOrEqual 1 -Because $text
        }
        $outside = $script:Try.Finally.Extent.Text
        foreach ($g in $guard) { $outside = $outside.Replace($g.Extent.Text, '') }
        $outside | Should -Not -Match 'Stop-ScheduledTask|stopRecorded|Unregister-ScheduledTask|Remove-Item \$(r|b)\b'
    }

    It 'touches only its own lock and stops the run when the lock is lost' {
        $script:Code | Should -Match '\.Trim\(\) -ne \$token\) \{ throw ''The capture lock is lost\.'' \}'
        $script:Code | Should -Match '-match ''The capture lock is lost''\) \{ \$haveLock = \$false; \$lockLost = \$true \}'
        ([regex]::Matches($script:Code, 'LastWriteTime = Get-Date')).Count | Should -Be 1
        $script:Code | Should -Match '-ArgumentList (\$base, )?\$lockPath, \$lockText'
    }

    It 'waits for the lock longer than a run of two steps at the time limit' {
        $default = @{}
        foreach ($p in $script:Ast.ParamBlock.Parameters) { if ($p.DefaultValue) { $default[$p.Name.VariablePath.UserPath] = $p.DefaultValue.Extent.Text } }
        [int]$default['LockWaitMinutes'] | Should -BeGreaterThan (2 * [int]$default['Minutes'])
    }

    It 'stops only its own processes after a lost lock, and no task when the new holder is this app' {
        $ast = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$stopOwnRun' }, $true)
        $stop = $ast.Right.Expression.ScriptBlock.GetScriptBlock()
        Mock Stop-ScheduledTask { }
        $own = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60' -WindowStyle Hidden -PassThru
        $other = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60' -WindowStyle Hidden -PassThru
        try {
            $lock = Join-Path $TestDrive 'capture.lock'
            $ledger = Join-Path $TestDrive 'run.pids'
            # The ledger holds the process of the new holder. The run knows its own id.
            Set-Content -LiteralPath $ledger -Value ('{0}|{1}' -f $other.Id, $other.StartTime.Ticks)
            Set-Content -LiteralPath $lock -Value 'this-app|1|2026-01-01T00:00:00'
            & $stop @(('{0}|{1}' -f $own.Id, $own.StartTime.Ticks)) $ledger 'GuideShots-this-app' $lock 'this-app'
            $own.WaitForExit(10000) | Should -BeTrue
            $other.HasExited | Should -BeFalse
            Should -Invoke Stop-ScheduledTask -Times 0 -Exactly
            Set-Content -LiteralPath $lock -Value 'another-app|1|2026-01-01T00:00:00'
            & $stop @() (Join-Path $TestDrive 'none.pids') 'GuideShots-this-app' $lock 'this-app'
            Should -Invoke Stop-ScheduledTask -Times 1 -Exactly
            $other.HasExited | Should -BeFalse
        }
        finally { foreach ($p in $own, $other) { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } }
    }

    It 'collects the process ids in the run and checks the lock before the cleanup and before it deletes the folder' {
        $script:Code | Should -Match '\[void\]\$ownIds\.Add\('
        $finally = $script:Try.Finally.Extent.Text
        $finally | Should -Match 'if \(\$held -ne \$lock(Text|Token)\) \{ \$haveLock = \$false; \$lockLost = \$true \}'
        $finally | Should -Match 'Invoke-Command \$session \$stopOwnRun'
        ([regex]::Matches($script:Code, "throw 'The capture lock is lost\.'")).Count | Should -Be 2
    }

    It 'never deletes the C:\guide folder' {
        $script:Code | Should -Not -Match 'Remove-Item\s+[''"]?C:\\guide[''"]?(\s|$)'
    }
}
