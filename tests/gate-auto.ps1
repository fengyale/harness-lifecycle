param([string]$TestRoot = '', [switch]$Profile)
$ErrorActionPreference = 'Stop'
if (-not $TestRoot) {
    $TestRoot = Join-Path $env:TEMP ('hb-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '\gate-auto')
}
$pkg  = Split-Path -Parent $PSScriptRoot
$proj = Join-Path $TestRoot 'proj3'
$fail = 0
. (Join-Path $PSScriptRoot 'test-lib.ps1')

# -Profile records how long each Step took. The suite spends most of its time
# in child powershell.exe + git hook processes, so step timings say whether a
# hook or a direct script call dominates.
$script:stepTimer = [System.Diagnostics.Stopwatch]::StartNew()
$script:stepName = 'start'
$script:stepTimes = New-Object System.Collections.Generic.List[object]
function Step([string]$Name) {
    if ($Profile -and $script:stepName) {
        $script:stepTimes.Add([pscustomobject]@{ Step = $script:stepName; Seconds = [math]::Round($script:stepTimer.Elapsed.TotalSeconds, 2) })
    }
    $script:stepTimer.Restart()
    $script:stepName = $Name
    Write-Host ""
    Write-Host "=== $Name ===" -ForegroundColor Cyan
}
function Expect([string]$Label, [int]$Code, [int]$Want) {
    if ($Code -eq $Want) { Write-Host ("ok: {0} (exit {1})" -f $Label, $Code) }
    else { Write-Host ("BAD: {0} exit={1} want={2}" -f $Label, $Code, $Want) -ForegroundColor Red; $script:fail++ }
}

if (Test-Path -LiteralPath $TestRoot) { Remove-Item -LiteralPath $TestRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $TestRoot | Out-Null
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\demo" | Out-Null
New-Item -ItemType Directory -Force -Path "$proj\.harness\rules" | Out-Null
Copy-Item "$pkg\assets\scripts" "$proj\scripts" -Recurse

# The task-start gate is opt-in. This suite commits dozens of times without ever
# running harness-start, so switch it off in every fixture that copies scripts;
# the dedicated step at the end turns it back on and asserts the block.
function Disable-TaskStartGate {
    param([string]$ProjPath)
    $cfg = Join-Path $ProjPath 'scripts\harness-required.json'
    if (-not (Test-Path -LiteralPath $cfg)) { return }
    $t = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8
    $t = $t -replace '"requireTaskStart"\s*:\s*true', '"requireTaskStart": false'
    Set-Content -LiteralPath $cfg -Value $t -Encoding UTF8
}
Disable-TaskStartGate $proj
# The template harness-required.json ships sqlGate=true. The hook is fail-closed
# when the rule is missing, so the fixture must carry a rule for the normal
# summary commits below to pass.
Set-Content -LiteralPath "$proj\.harness\rules\SQL-review.md" -Value @(
    '# SQL review',
    '',
    '- evaluate tables',
    '- estimate rows',
    '- check the access path'
) -Encoding UTF8

Step 'flow value with a trailing note'
$tpl = Get-Content "$pkg\assets\.harness\changes\_template\summary.md" -Raw -Encoding UTF8
$tpl = $tpl -replace 'YYYY-MM-DD', (Get-Date -Format 'yyyy-MM-dd')
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])impl_corrections:[^\r\n]*', 'impl_corrections: 0'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])corrections:[^\r\n]*', 'corrections: 0'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: request-analysis'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])load_skip_reason:[^\r\n]*', 'load_skip_reason: n/a'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: demo'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])lesson_id:[^\r\n]*', 'lesson_id: -'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])sql_review:[^\r\n]*', 'sql_review: no SQL change'
$tpl = $tpl -replace '(?m)^- 本次暴露的短板：[^\r\n]*', '- 本次暴露的短板：无'
$tpl = $tpl -replace '(?m)^- 已补的能力：[^\r\n]*', '- 已补的能力：无'
# The review table is strict on a fresh install: fill the reviewer, the six
# dimensions and one closed P1 row so stage 6 and -Stage final can pass.
$tpl = $tpl -replace '(?m)^- 评审人：[^\r\n]*', '- 评审人：expert-reviewer'
$tpl = $tpl -replace '(?m)^- 六维结论：[^\r\n]*', '- 六维结论：结构 通过 / 红线 通过 / 性能 通过 / 安全 通过 / 一致性 通过 / 可测性 通过'
$tpl = $tpl -replace '(?m)^\| `<P0/P1/P2>` \|.*$', '| P1 | 本次 | 已修 | demo-review | demo issue | demo.java:1 | fixed |'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])flow:[^\r\n]*', 'flow: L2 (standard)'
# initial now checks content, not just field names: fill the three sections the
# same way a real analysis would, otherwise every fixture below is a placeholder.
$tpl = $tpl -replace '(?m)^\| F1 \|.*$', '| F1 | demo feature | returns 200 on POST | no retries |'
$tpl = $tpl -replace '(?m)^- 模块：.*$', '- 模块：demo'
$tpl = $tpl -replace '(?m)^- 用户：.*$', '- 用户：none'
$tpl = $tpl -replace '(?m)^- 数据：.*$', '- 数据：无'
$tpl = $tpl -replace '(?m)^- 接口：.*$', '- 接口：无'
$tpl = $tpl -replace '(?m)^\| 1 \|.*$', '| 1 | write the code | - | 1h |'
# The assumption section and the integration / smoke evidence are gate-checked
# now; fill them the way a real analysis would.
$tpl = $tpl -replace '(?m)^- 需求假设：.*$', '- 需求假设：无'
$tpl = $tpl -replace '(?m)^- 待确认：.*$', '- 待确认：无'
$tpl = $tpl -replace '(?m)^- 集成验证：.*$', '- 集成验证：`integration: demo path verified -> 200`'
$tpl = $tpl -replace '(?m)^- 冒烟验证：.*$', '- 冒烟验证：`smoke: 不适用: demo 未部署`'
# Terminal state and cross-repo pointer are close-out fields; committed but not
# deployed keeps the deployment table empty (the point of the new field).
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])delivery_status:[^\r\n]*', 'delivery_status: 已提交未部署'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])linked_records:[^\r\n]*', 'linked_records: -'
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $tpl -Encoding UTF8

# CLI parity: this first check stays a real -File call, and the same input
# through the in-process path must return the same code.
& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\check-summary.ps1" -Root $proj -Feature demo -Stage initial -Quiet
$cliInitialCode = $LASTEXITCODE
Expect 'flow "L2 (standard)"' $cliInitialCode 0
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'initial'; Quiet = $true } | Out-Null
Expect 'in-process check-summary agrees with -File' $LASTEXITCODE $cliInitialCode

# The H1 must name the feature, not keep the template placeholder. Fields being
# filled does not excuse a placeholder title.
$sumPathTitle = "$proj\.harness\changes\demo\summary.md"
$sumGoodTitle = [System.IO.File]::ReadAllText($sumPathTitle, [System.Text.Encoding]::UTF8)
$sumBadTitle = $sumGoodTitle -replace '(?m)\A#.*$', '# <feature> change record'
[System.IO.File]::WriteAllText($sumPathTitle, $sumBadTitle, (New-Object System.Text.UTF8Encoding($false)))
& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\check-summary.ps1" -Root $proj -Feature demo -Stage initial 2>&1 | Out-Null
Expect 'a placeholder title is rejected' $LASTEXITCODE 1
[System.IO.File]::WriteAllText($sumPathTitle, $sumGoodTitle, (New-Object System.Text.UTF8Encoding($false)))

# The assumption section is new: a template slot fails, while an older record
# that has no such section is only warned about (upgrade must not go red).
Step 'assumption section is checked at initial'
$assumeBad = $tpl -replace '(?m)^- 需求假设：.*$', '- 需求假设：`<未填>`'
$assumePath = "$proj\assume-check.md"
[System.IO.File]::WriteAllText($assumePath, $assumeBad, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $assumePath; Stage = 'initial'; Quiet = $true } | Out-Null
Expect 'a placeholder assumption fails initial' $LASTEXITCODE 1
$assumeMiss = (($tpl -split "`r?`n") | Where-Object { $_ -notmatch '^## 假设与待确认' -and $_ -notmatch '^- 需求假设：' -and $_ -notmatch '^- 待确认：' }) -join "`r`n"
[System.IO.File]::WriteAllText($assumePath, $assumeMiss, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $assumePath; Stage = 'initial' } | Out-String
Expect 'a missing assumption section only warns' $LASTEXITCODE 0
if ($out -match 'assumptions section missing') { Write-Host 'ok: a legacy record without assumptions is a WARN' }
else { Write-Host 'BAD: missing assumption section was not reported' -ForegroundColor Red; $fail++ }
Remove-Item -LiteralPath $assumePath -Force -ErrorAction SilentlyContinue

# full-width parens are built from a code point so this .ps1 can stay readable
$fw = 'flow: L2' + [char]0xFF08 + 'standard' + [char]0xFF09
$t2 = (Get-Content "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8) -replace 'flow: L2 \(standard\)', $fw
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $t2 -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final'; Quiet = $true } | Out-Null
Expect 'flow with full-width parens' $LASTEXITCODE 0

Step 'compiles / tests-green are machine checked'
$agents = @'
# demo project

## 技术栈

| 层级 | 技术 |
| --- | --- |
| 语言 | demo |
| 数据库 | demo |
| 前端 | demo |

## 必跑命令

| 用途 | 命令 |
| --- | --- |
| 编译 / 类型检查 | `exit 1` |
| 跑全部测试 | `exit 0` |
'@
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $agents, (New-Object System.Text.UTF8Encoding($true)))
New-Item -ItemType Directory -Force -Path "$proj\.harness\metrics" | Out-Null
$ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
Add-Content -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Value ('{"event":"scan","ts":"' + $ts + '","blocked":0,"files":1,"hunks":1}') -Encoding UTF8

Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'stage 3 with failing compile' $LASTEXITCODE 1

# stage 5 depends on the same compile row, so fix it before testing the test row
$fixed = $agents.Replace('`exit 1`', '`exit 0`').Replace('| 跑全部测试 | `exit 0` |', '| 跑全部测试 | `exit 1` |')
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $fixed, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'stage 5 with failing tests' $LASTEXITCODE 1

$fixed2 = $fixed.Replace('| 跑全部测试 | `exit 1` |', '| 跑全部测试 | `exit 0` |')
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $fixed2, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'stage 5 with passing tests' $LASTEXITCODE 0

# integration / smoke are evidence fields, not MANUAL rows that always pass.
# A template slot blocks; a legacy record without the field only warns.
Step 'integration / smoke evidence are gated'
$demoSum = "$proj\.harness\changes\demo\summary.md"
$sumKeep = [System.IO.File]::ReadAllText($demoSum, [System.Text.Encoding]::UTF8)
$sumBad = $sumKeep -replace '(?m)^- 集成验证：.*$', '- 集成验证：`integration: <未填>`'
[System.IO.File]::WriteAllText($demoSum, $sumBad, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 with a placeholder integration fails' $LASTEXITCODE 1
if ($out -match '\[FAIL\].*integration-evidence') { Write-Host 'ok: a placeholder integration fails stage 5' }
else { Write-Host 'BAD: placeholder integration was not a FAIL' -ForegroundColor Red; $fail++ }
$sumNoInt = (($sumKeep -split "`r?`n") | Where-Object { $_ -notmatch '^- 集成验证：' }) -join "`r`n"
[System.IO.File]::WriteAllText($demoSum, $sumNoInt, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 without an integration field warns' $LASTEXITCODE 0
if (($out -match '\[WARN\].*integration-evidence') -and ($out -notmatch '\[PASS\].*integration-evidence')) {
    Write-Host 'ok: a missing integration field is a WARN, not a silent pass'
} else { Write-Host 'BAD: missing integration field was not reported as WARN' -ForegroundColor Red; $fail++ }
$sumBadSmoke = $sumKeep -replace '(?m)^- 冒烟验证：.*$', '- 冒烟验证：`smoke: <未填>`'
[System.IO.File]::WriteAllText($demoSum, $sumBadSmoke, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '9'; Feature = 'demo' } | Out-String
Expect 'stage 9 with a placeholder smoke fails' $LASTEXITCODE 1
if ($out -match '\[FAIL\].*smoke-evidence') { Write-Host 'ok: a placeholder smoke fails stage 9' }
else { Write-Host 'BAD: placeholder smoke was not a FAIL' -ForegroundColor Red; $fail++ }
$sumNoSmoke = (($sumKeep -split "`r?`n") | Where-Object { $_ -notmatch '^- 冒烟验证：' }) -join "`r`n"
[System.IO.File]::WriteAllText($demoSum, $sumNoSmoke, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '9'; Feature = 'demo' } | Out-String
Expect 'stage 9 without a smoke field warns' $LASTEXITCODE 0
if (($out -match '\[WARN\].*smoke-evidence') -and ($out -notmatch '\[PASS\].*smoke-evidence')) {
    Write-Host 'ok: a missing smoke field is a WARN, not a silent pass'
} else { Write-Host 'BAD: missing smoke field was not reported as WARN' -ForegroundColor Red; $fail++ }
[System.IO.File]::WriteAllText($demoSum, $sumKeep, (New-Object System.Text.UTF8Encoding($false)))

# exit 0 alone is not proof that tests ran. An explicit zero-test line must show
# as WARN, never as PASS, and must not change the exit code.
Step 'a zero-test command is a WARN, not a PASS'
$zeroTest = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output 'Tests run: 0'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $zeroTest, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 with a zero-test command stays open' $LASTEXITCODE 0
if (($out -match '\[WARN\].*tests-green') -and ($out -notmatch '\[PASS\].*tests-green') -and ($out -match 'no test ran')) {
    Write-Host 'ok: a zero-test command is a WARN, not a PASS'
} else {
    Write-Host 'BAD: a zero-test command was not reported as WARN' -ForegroundColor Red; $fail++
}

# Non-JVM runners phrase "zero tests" differently. A green exit with Go's
# "[no test files]" (or Mocha's "0 passing") must also be a WARN, not a PASS.
Step 'a zero-test line from a non-JVM runner is a WARN'
$goTest = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '?   demo/pkg [no test files]'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $goTest, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 with a Go no-test line stays open' $LASTEXITCODE 0
if (($out -match '\[WARN\].*tests-green') -and ($out -notmatch '\[PASS\].*tests-green') -and ($out -match 'no test ran')) {
    Write-Host 'ok: a non-JVM zero-test line is a WARN, not a PASS'
} else {
    Write-Host 'BAD: a non-JVM zero-test line was not reported as WARN' -ForegroundColor Red; $fail++
}

# The marker must not over-trigger: a real count, or a mixed Go run where one
# package has no tests but another ran, is not a zero-test run.
Step 'a non-JVM zero-test marker does not over-trigger'
$mochaZero = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '0 passing (3ms)'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $mochaZero, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
if (($out -match '\[WARN\].*tests-green') -and ($out -match 'no test ran')) {
    Write-Host 'ok: Mocha 0 passing is a WARN'
} else { Write-Host 'BAD: Mocha 0 passing was not a WARN' -ForegroundColor Red; $fail++ }
$mochaReal = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '10 passing (3ms)'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $mochaReal, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
if (($out -match '\[PASS\].*tests-green') -and ($out -notmatch 'no test ran')) {
    Write-Host 'ok: a real test count is not flagged as zero'
} else { Write-Host 'BAD: a real test count was flagged as zero' -ForegroundColor Red; $fail++ }
$goMixed = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '?   demo/cmd [no test files]'; Write-Output 'ok  demo/pkg  0.5s'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $goMixed, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
if (($out -match '\[PASS\].*tests-green') -and ($out -notmatch 'no test ran')) {
    Write-Host 'ok: a mixed Go run with one test-bearing package is not zero'
} else { Write-Host 'BAD: a mixed Go run was flagged as zero' -ForegroundColor Red; $fail++ }
$specZero = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '0 specs, 0 failures'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $specZero, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
if (($out -match '\[WARN\].*tests-green') -and ($out -match 'no test ran')) {
    Write-Host 'ok: 0 specs is a WARN'
} else { Write-Host 'BAD: 0 specs was not a WARN' -ForegroundColor Red; $fail++ }
$specReal = $fixed2.Replace('| 跑全部测试 | `exit 0` |', "| 跑全部测试 | ``Write-Output '10 specs, 0 failures'`` |")
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $specReal, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
if (($out -match '\[PASS\].*tests-green') -and ($out -notmatch 'no test ran')) {
    Write-Host 'ok: 10 specs is not flagged as zero'
} else { Write-Host 'BAD: 10 specs was flagged as zero' -ForegroundColor Red; $fail++ }

# A JVM test command prints no count under -q. With no report written by this
# run, the gate must still say the tests were not proven to run.
Step 'a JVM test command without a fresh report is a WARN'
Set-Content -LiteralPath "$proj\gradlew.bat" -Value '@exit /b 0' -Encoding ASCII
$jvmTest = $fixed2.Replace('| 跑全部测试 | `exit 0` |', '| 跑全部测试 | `.\gradlew test` |')
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $jvmTest, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 with a report-free JVM test stays open' $LASTEXITCODE 0
if (($out -match '\[WARN\].*tests-green') -and ($out -match 'no fresh test report')) {
    Write-Host 'ok: a JVM test run without a fresh report is a WARN'
} else {
    Write-Host 'BAD: a JVM test run without a fresh report was not reported as WARN' -ForegroundColor Red; $fail++
}
Remove-Item -LiteralPath "$proj\gradlew.bat" -Force -ErrorAction SilentlyContinue
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $fixed2, (New-Object System.Text.UTF8Encoding($true)))

# A missing test row is a gap: without a recorded reason it blocks, with one it
# is a visible WARN (not a silent SKIP and not a PASS).
$noTest = ($fixed2 -split "`r?`n" | Where-Object { $_ -notmatch '跑全部测试' }) -join "`r`n"
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $noTest, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 without a test row fails' $LASTEXITCODE 1
if ($out -match '\[FAIL\].*tests-green') { Write-Host 'ok: missing test row is reported as FAIL' }
else { Write-Host 'BAD: missing test row was not reported as FAIL' -ForegroundColor Red; $fail++ }

$sumPath = "$proj\.harness\changes\demo\summary.md"
$sumText = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8
$sumText = $sumText -replace '(?m)^.*test_skip_reason:[^\r\n]*', '- 测试跳过原因：`test_skip_reason: no test runner in this fixture`'
Set-Content -LiteralPath $sumPath -Value $sumText -Encoding UTF8
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 with a skip reason warns' $LASTEXITCODE 0
if (($out -match '\[WARN\].*tests-green') -and ($out -notmatch '\[PASS\].*tests-green')) {
    Write-Host 'ok: documented test skip is a WARN, not a PASS'
} else {
    Write-Host 'BAD: documented test skip was not reported as WARN' -ForegroundColor Red; $fail++
}
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $fixed2, (New-Object System.Text.UTF8Encoding($true)))

Step 'unrelated module failure exemption'

# With a module column, another module's failing test command is not this
# feature's fault - but only when the summary names that module in
# test_skip_reason. No reason still blocks (fail-closed).
$modTable = @'
# demo project

## 技术栈

| 层级 | 技术 |
| --- | --- |
| 语言 | demo |
| 数据库 | demo |
| 前端 | demo |

## 必跑命令

| 用途 | 模块 | 命令 |
| --- | --- | --- |
| 编译 / 类型检查 | * | `exit 0` |
| 跑全部测试 | demo | `exit 0` |
| 跑全部测试 | other | `exit 1` |
'@
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $modTable, (New-Object System.Text.UTF8Encoding($true)))
$sumPath = "$proj\.harness\changes\demo\summary.md"
$sumText = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8
$sumText = $sumText -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: demo, other'
$sumText = ($sumText -split "`r?`n" | Where-Object { $_ -notmatch 'test_skip_reason:' }) -join "`r`n"
[System.IO.File]::WriteAllText($sumPath, $sumText, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'stage 5 unrelated failure without a reason fails' $LASTEXITCODE 1

$sumText = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8
$sumText = $sumText -replace '(?m)^## 第二阶段：收尾（阶段 5–10 再填）', ("- 测试跳过原因：``test_skip_reason: other module infra broke, not this feature```r`n`r`n## 第二阶段：收尾（阶段 5–10 再填）")
[System.IO.File]::WriteAllText($sumPath, $sumText, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'stage 5 unrelated failure with a named reason passes' $LASTEXITCODE 0
if ($out -match '\[WARN\].*tests-green') { Write-Host 'ok: named unrelated-module skip is a WARN' }
else { Write-Host 'BAD: named unrelated-module skip not reported as WARN' -ForegroundColor Red; $fail++ }

# a reason that does not name the failing module must not excuse it
$sumText = $sumText.Replace('other module infra broke, not this feature', 'unrelated infra elsewhere')
[System.IO.File]::WriteAllText($sumPath, $sumText, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'stage 5 vague skip reason still fails' $LASTEXITCODE 1

# restore the single-module state for the later steps
$sumText = $sumText -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: demo'
$sumText = ($sumText -split "`r?`n" | Where-Object { $_ -notmatch 'test_skip_reason:' }) -join "`r`n"
[System.IO.File]::WriteAllText($sumPath, $sumText, (New-Object System.Text.UTF8Encoding($true)))

Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'stage 3 with passing compile' $LASTEXITCODE 0

# no compile row at all -> FAIL/BLOCKED (declared-but-empty is SKIP; absent is a gap)
$noCmd = ($fixed2 -split "`r?`n" | Where-Object { $_ -notmatch '编译 / 类型检查' }) -join "`r`n"
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $noCmd, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'stage 3 without a compile row' $LASTEXITCODE 1
if ($out -match '\[FAIL\].*compiles') { Write-Host 'ok: missing command row is reported as FAIL' }
else { Write-Host 'BAD: missing row not reported as FAIL' -ForegroundColor Red; $fail++ }

# a declared but unfilled row -> SKIP, exit 0, never counted as PASS
$ph = ($fixed2 -split "`r?`n" | ForEach-Object {
    if ($_ -match '编译 / 类型检查') { '| 编译 / 类型检查 | `<待实测>` |' } else { $_ }
}) -join "`r`n"
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $ph, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'stage 3 with a placeholder compile row' $LASTEXITCODE 0
if ($out -match '\[SKIP\].*compiles') { Write-Host 'ok: placeholder row is reported as SKIP' }
else { Write-Host 'BAD: placehold row not reported as SKIP' -ForegroundColor Red; $fail++ }

Step 'pre-commit checks basic fields only'
git -C $proj init -q
git -C $proj config user.email t@t.t
git -C $proj config user.name t
& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\install-git-hooks.ps1" -Root $proj | Out-Null

# Harness scaffolding lands first, without any feature summary: the summary-order
# guard refuses a commit that adds a summary together with changes outside
# .harness/, so setup and the record must be separate commits.
git -C $proj add scripts AGENTS.md .harness/rules
git -C $proj commit -q -m scaffold
Expect 'commit of harness scaffolding' $LASTEXITCODE 0

# an initial-stage summary has no lesson_id / sql_review yet: it must commit
$s = Get-Content "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8
$s = ($s -split "`r?`n" | Where-Object { $_ -notmatch 'lesson_id:' -and $_ -notmatch 'sql_review:' }) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $s -Encoding UTF8
git -C $proj add .harness/changes/demo/summary.md
git -C $proj commit -q -m 'docs: initial summary'
Expect 'commit of an initial summary (record only)' $LASTEXITCODE 0

# Regression: the hook must resolve the task from the record tree, not the
# branch. On the default branch with exactly one record the association check
# has to RUN; it used to be skipped because the branch was called main.
Set-Content -LiteralPath "$proj\MainCode.java" -Value 'public class MainCode {}' -Encoding UTF8
git -C $proj add MainCode.java
git -C $proj commit -q -m 'code on the default branch'
Expect 'default branch + single record passes' $LASTEXITCODE 0
$gateLog = Join-Path $proj '.harness\metrics\gate.jsonl'
$skipHits = @(Select-String -LiteralPath $gateLog -Pattern 'assoc_skip' -SimpleMatch -ErrorAction SilentlyContinue).Count
Expect 'single record on the default branch is not skipped' $skipHits 0

Step 'a new summary cannot be committed together with code'
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\demo2" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\demo2\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\Late.java" -Value 'public class Late {}' -Encoding UTF8
git -C $proj add .harness/changes/demo2/summary.md Late.java
# Redirecting native stderr turns each line into an ErrorRecord; EAP=Stop would
# abort the suite before the assertion, so relax it for this capture only.
$savedEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$lateOut = (& git -C $proj commit -m late-summary 2>&1 | Out-String)
$lateCode = $LASTEXITCODE
$ErrorActionPreference = $savedEap
Expect 'commit that adds a summary together with code' $lateCode 1
if ($lateOut -match 'committed together with changes outside') { Write-Host 'ok: blocked by the summary-order guard' }
else { Write-Host 'BAD: late summary not reported by the order guard' -ForegroundColor Red; $fail++ }

# Keep the summary staged, unstage the code: the record alone is accepted, and
# the code commit after it is accepted too. (git reset --hard would delete the
# staged-but-uncommitted summary, so only the path is reset.)
git -C $proj reset -q HEAD -- Late.java
git -C $proj commit -q -m summary-first
Expect 'commit of a new summary alone' $LASTEXITCODE 0
git -C $proj add Late.java
git -C $proj commit -q -m code-after-summary
Expect 'commit of code after its summary' $LASTEXITCODE 0
git -C $proj reset --hard HEAD -q

Step 'order guard: allowed and exempt shapes'
# an EXISTING summary may be edited together with code; only a NEW summary is constrained
Add-Content -LiteralPath "$proj\.harness\changes\demo2\summary.md" -Value '- 评审备注：existing summary updated with code' -Encoding UTF8
Set-Content -LiteralPath "$proj\Late.java" -Value 'public class Late { int n; }' -Encoding UTF8
git -C $proj add .harness/changes/demo2/summary.md Late.java
git -C $proj commit -q -m 'final fields with code'
Expect 'existing summary edited together with code' $LASTEXITCODE 0

# the shipped template is excluded from the guard
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\_template" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\_template\summary.md" -Value '# template' -Encoding UTF8
Set-Content -LiteralPath "$proj\TemplateCode.java" -Value 'public class TemplateCode {}' -Encoding UTF8
git -C $proj add .harness/changes/_template/summary.md TemplateCode.java
git -C $proj commit -q -m 'template plus code'
Expect '_template summary plus code' $LASTEXITCODE 0

# git mv into a new feature dir shows up as an add because the hook uses --no-renames
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\demo3" | Out-Null
git -C $proj mv .harness/changes/demo2/summary.md .harness/changes/demo3/summary.md
Set-Content -LiteralPath "$proj\Renamed.java" -Value 'public class Renamed {}' -Encoding UTF8
git -C $proj add .harness/changes/demo3/summary.md Renamed.java
git -C $proj commit -q -m renamed-summary-with-code
Expect 'renamed summary together with code' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\.harness\changes\demo3" -Recurse -Force -ErrorAction SilentlyContinue

Step 'record association: source commits need a summary or _small.md'
$mainBranch = (& git -C $proj rev-parse --abbrev-ref HEAD).Trim()
git -C $proj checkout -q -b feature/assoc
# The hook no longer reads the branch name, so declare the task the way a real
# multi-record project must: HARNESS_TASK.
$env:HARNESS_TASK = 'assoc'
Set-Content -LiteralPath "$proj\AssocCode.java" -Value 'public class AssocCode {}' -Encoding UTF8
git -C $proj add AssocCode.java
git -C $proj commit -q -m 'code without a record'
Expect 'code without any record' $LASTEXITCODE 1

# keep the code out of the record commit, otherwise the order guard blocks it
git -C $proj reset -q HEAD -- AssocCode.java
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\assoc" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\assoc\summary.md" -Value $s -Encoding UTF8
git -C $proj add .harness/changes/assoc/summary.md
git -C $proj commit -q -m 'docs: assoc summary'
Expect 'record committed before the code' $LASTEXITCODE 0
git -C $proj add AssocCode.java
git -C $proj commit -q -m 'code after record'
Expect 'code after its record passes' $LASTEXITCODE 0

# L1 path: a _small.md row in the same commit replaces the summary
Set-Content -LiteralPath "$proj\AssocL1.java" -Value 'public class AssocL1 {}' -Encoding UTF8
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value '- 2026-11-09 | assoc-l1 | AssocL1.java | test | lesson: none' -Encoding UTF8
git -C $proj add AssocL1.java .harness/changes/_small.md
git -C $proj commit -q -m 'L1 record with code'
Expect '_small.md row allows code without a summary' $LASTEXITCODE 0

# explicit exception for L0 / one-off imports
Set-Content -LiteralPath "$proj\AssocL0.java" -Value 'public class AssocL0 {}' -Encoding UTF8
git -C $proj add AssocL0.java
$env:HARNESS_ALLOW_NO_RECORD = '1'
git -C $proj commit -q -m 'L0 exception'
$assocEscape = $LASTEXITCODE
Remove-Item Env:HARNESS_ALLOW_NO_RECORD -ErrorAction SilentlyContinue
Expect 'HARNESS_ALLOW_NO_RECORD escape' $assocEscape 0

Remove-Item Env:HARNESS_TASK -ErrorAction SilentlyContinue
git -C $proj checkout -q $mainBranch

Step 'order guard: merge and squash are exempt'
$mainBranch = (& git -C $proj rev-parse --abbrev-ref HEAD).Trim()
git -C $proj checkout -q -b feat-merge
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\feat-merge" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\feat-merge\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\MergeCode.java" -Value 'public class MergeCode {}' -Encoding UTF8
# stage only the feature files: tracking .harness/metrics/gate.jsonl would make
# every later hook append a local change and block the checkout below
git -C $proj add .harness/changes/feat-merge/summary.md MergeCode.java
# --no-verify stands in for a branch created before the gate was installed.
# post-commit still runs, so count only from here: that commit is audited (it
# really is a late summary) and must not be attributed to the merge below.
git -C $proj commit -q --no-verify -m 'branch work'
git -C $proj checkout -q $mainBranch
$beforeMerge = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
git -C $proj merge --no-ff -q -m 'merge feature branch' feat-merge
Expect 'merge --no-ff that brings a summary and code' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$proj\MergeCode.java") { Write-Host 'ok: the merge really landed on the main branch' }
else { Write-Host 'BAD: merge did not land (stale branch state)' -ForegroundColor Red; $fail++ }
$afterMerge = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
if ($afterMerge -eq $beforeMerge) { Write-Host 'ok: merge produced no summary_order audit event' }
else { Write-Host 'BAD: merge was flagged by the post-commit audit' -ForegroundColor Red; $fail++ }

git -C $proj checkout -q -b feat-squash
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\feat-squash" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\feat-squash\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\SquashCode.java" -Value 'public class SquashCode {}' -Encoding UTF8
git -C $proj add .harness/changes/feat-squash/summary.md SquashCode.java
git -C $proj commit -q --no-verify -m 'branch work'
git -C $proj checkout -q $mainBranch
$beforeSquash = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
git -C $proj merge --squash -q feat-squash
git -C $proj commit -q -m 'squash feature branch'
Expect 'squash commit that brings a summary and code' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$proj\SquashCode.java") { Write-Host 'ok: the squash really landed on the main branch' }
else { Write-Host 'BAD: squash did not land (stale branch state)' -ForegroundColor Red; $fail++ }
$afterSquash = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
if ($afterSquash -eq $beforeSquash) { Write-Host 'ok: squash produced no summary_order audit event' }
else { Write-Host 'BAD: squash was flagged by the post-commit audit' -ForegroundColor Red; $fail++ }

Step 'order guard: --amend is audited after the commit'
$beforeAmend = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
Set-Content -LiteralPath "$proj\AmendCode.java" -Value 'public class AmendCode {}' -Encoding UTF8
git -C $proj add AmendCode.java
git -C $proj commit -q -m 'code only'
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\amend" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\amend\summary.md" -Value $s -Encoding UTF8
git -C $proj add .harness/changes/amend/summary.md
git -C $proj commit -q --amend --no-edit
Expect 'amend that adds a late summary' $LASTEXITCODE 0
$afterAmend = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
$headShort = (& git -C $proj rev-parse --short HEAD).Trim()
$lastEvent = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue) | Select-Object -Last 1
if (($afterAmend -eq ($beforeAmend + 1)) -and ($lastEvent.Line -match [regex]::Escape($headShort))) {
    Write-Host 'ok: the amended commit is the one recorded by post-commit'
}
else { Write-Host 'BAD: amend audit event missing or not tied to HEAD' -ForegroundColor Red; $fail++ }

Step 'order guard: cherry-pick replay is not flagged'
git -C $proj checkout -q -b cp-feat
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\cp-feat" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\cp-feat\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\CpCode.java" -Value 'public class CpCode {}' -Encoding UTF8
git -C $proj add .harness/changes/cp-feat/summary.md CpCode.java
git -C $proj commit -q --no-verify -m 'branch work for cherry-pick'
$cpSha = (& git -C $proj rev-parse HEAD).Trim()
git -C $proj checkout -q $mainBranch
# count after the --no-verify branch commit: post-commit runs even with --no-verify
$beforeCp = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
git -C $proj cherry-pick $cpSha
Expect 'non-conflict cherry-pick replay' $LASTEXITCODE 0
$afterCp = @(Select-String -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Pattern '"event":"summary_order"' -ErrorAction SilentlyContinue).Count
if ($afterCp -eq $beforeCp) { Write-Host 'ok: cherry-pick produced no summary_order audit event' }
else { Write-Host 'BAD: cherry-pick was flagged by the post-commit audit' -ForegroundColor Red; $fail++ }

Step 'order guard: stale replay state does not exempt an unrelated commit'
# cherry-pick --no-commit leaves CHERRY_PICK_HEAD; a path-level reset keeps it.
# An unrelated new summary must still be blocked by the order guard.
git -C $proj checkout -q -b cp-stale
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\cp-stale" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\cp-stale\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\StaleCode.java" -Value 'public class StaleCode {}' -Encoding UTF8
git -C $proj add .harness/changes/cp-stale/summary.md StaleCode.java
git -C $proj commit -q --no-verify -m 'branch work for stale state'
$staleSha = (& git -C $proj rev-parse HEAD).Trim()
git -C $proj checkout -q $mainBranch
git -C $proj cherry-pick --no-commit $staleSha | Out-Null
git -C $proj reset -q HEAD -- .
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\unrelated" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\unrelated\summary.md" -Value $s -Encoding UTF8
Set-Content -LiteralPath "$proj\Unrelated.java" -Value 'public class Unrelated {}' -Encoding UTF8
git -C $proj add .harness/changes/unrelated/summary.md Unrelated.java
git -C $proj commit -q -m 'unrelated late summary'
Expect 'stale CHERRY_PICK_HEAD must not exempt another feature' $LASTEXITCODE 1
git -C $proj reset -q --hard HEAD
git -C $proj cherry-pick --quit 2>$null
# reset --hard keeps untracked files; drop them or a later `git add -A` would
# stage a new summary plus code and trip the guard in an unrelated test.
Remove-Item -LiteralPath "$proj\.harness\changes\cp-stale" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$proj\.harness\changes\unrelated" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$proj\StaleCode.java" -Force -ErrorAction SilentlyContinue

Step 'worktree check-summary replacement is rejected'
Set-Content -LiteralPath "$proj\scripts\check-summary.ps1" -Value '' -Encoding ASCII
$toolSum = Get-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8
$toolSum = ($toolSum -split "`r?`n" | Where-Object { $_ -notmatch '(?<![A-Za-z0-9_\-])corrections:' }) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $toolSum -Encoding UTF8
git -C $proj add .harness/changes/demo/summary.md
git -C $proj commit -q -m local-empty-check-summary
Expect 'commit with worktree check-summary replaced' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q

Step 'worktree red-line scanner replacement is rejected'
Set-Content -LiteralPath "$proj\scripts\red-line-scan.ps1" -Value '' -Encoding ASCII
Set-Content -LiteralPath "$proj\A.java" -Value 'public class A { void f() { throw new RuntimeException(); } }' -Encoding UTF8
git -C $proj add A.java
git -C $proj commit -q -m local-empty-redline
Expect 'commit with worktree red-line scanner replaced' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\A.java" -Force -ErrorAction SilentlyContinue

Step 'worktree SQL gate replacement is rejected'
Set-Content -LiteralPath "$proj\scripts\sql-review-gate.ps1" -Value '' -Encoding ASCII
$toolSum = Get-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8
$toolSum = ($toolSum -split "`r?`n" | Where-Object { $_ -notmatch 'sql_review:' }) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $toolSum -Encoding UTF8
Set-Content -LiteralPath "$proj\SqlDemo.sql" -Value 'select * from t' -Encoding UTF8
git -C $proj add .harness/changes/demo/summary.md SqlDemo.sql
git -C $proj commit -q -m local-empty-sql-gate
Expect 'commit with worktree SQL gate replaced' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\SqlDemo.sql" -Force -ErrorAction SilentlyContinue

Step 'worktree red-line-rules replacement is rejected'
Set-Content -LiteralPath "$proj\scripts\red-line-rules.json" -Value '{"rules":[{"id":"R1","name":"x","pattern":"__never__","include":["*.java"]}]}' -Encoding UTF8
Set-Content -LiteralPath "$proj\A.java" -Value 'public class A { void f() { throw new RuntimeException(); } }' -Encoding UTF8
git -C $proj add A.java
git -C $proj commit -q -m local-weakened-rules
Expect 'commit with worktree red-line rules replaced' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\A.java" -Force -ErrorAction SilentlyContinue

Step 'deleting red-line-rules.json alone is blocked'
git -C $proj reset --hard HEAD -q
git -C $proj rm -q scripts/red-line-rules.json
git -C $proj commit -q -m rm-rules-json
Expect 'commit with only red-line-rules.json deleted' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q

# removing a field the initial stage still owns must be blocked by the hook.
# (corrections moved to the final stage on purpose: it is only knowable at
# close-out, so the initial gate must not demand it.)
$s2 = ($s -split "`r?`n" | Where-Object { $_ -notmatch '(?<![A-Za-z0-9_\-])loaded_skills:' }) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $s2 -Encoding UTF8
git -C $proj add -A
git -C $proj commit -q -m missing-field
Expect 'commit without loaded_skills field' $LASTEXITCODE 1

Step 'sqlGate=true: an unstaged sqlGate=false must not bypass the gate'
# Reset the failed staged summary so the fixture is clean before the next probe.
git -C $proj reset --hard HEAD -q
$req = Get-Content -LiteralPath "$proj\scripts\harness-required.json" -Raw -Encoding UTF8
$req = $req -replace '"sqlGate"\s*:\s*true', '"sqlGate": false'
Set-Content -LiteralPath "$proj\scripts\harness-required.json" -Value $req -Encoding UTF8
# The summary is staged without sql_review; the config edit stays unstaged.
$sum = Get-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8
$sum = ($sum -split "`r?`n" | Where-Object { $_ -notmatch 'sql_review:' }) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $sum -Encoding UTF8
Set-Content -LiteralPath "$proj\SqlDemo.sql" -Value 'select * from t' -Encoding UTF8
git -C $proj add .harness/changes/demo/summary.md SqlDemo.sql
git -C $proj commit -q -m workspace-config-bypass
Expect 'commit with unstaged sqlGate=false and SQL change' $LASTEXITCODE 1

Step 'SQL gate binds a review the same way the hook attributes code'
# The old "newest summary on disk" fallback bound ANY recent review to this
# commit: a new hospital's SQL passed with another hospital's note. The binding
# is now the attribution order (commit -> HARNESS_TASK -> pointer -> only
# record) and multiple records with no pointer are a refusal, not a lookup.
# Placed BEFORE the sqlGate=false opt-out step, which deletes the gate script.
$gateScript = "$proj\scripts\sql-review-gate.ps1"
$diffPath = "$proj\.git\harness-sqlbind-diff.tmp"
$sqlSummaryA = "$proj\.harness\changes\demo\summary.md"
# The previous probe staged a copy of this summary WITHOUT the sql_review line
# (its commit was refused); the worktree file may or may not still carry the
# field, so build the note from a fixed line instead of a replace.
$sumAOrig = [System.IO.File]::ReadAllText($sqlSummaryA, [System.Text.Encoding]::UTF8)
$noteLine = '- sql_review: demo.t | syntax OK | binding #{} | verdict pending DBA'
# commit summary carrying a real note -> passes, and the label names the feature.
# The fixture already holds several records, so the note must travel WITH the
# commit (unbound+multi-record is exactly the refusal this step asserts later).
[System.IO.File]::WriteAllText($diffPath, (@('diff --git a/Bill.sql b/Bill.sql', '--- a/Bill.sql', '+++ b/Bill.sql', '@@ -0,0 +1 @@', '+select * from t_order', 'diff --git a/.harness/changes/demo/summary.md b/.harness/changes/demo/summary.md', '--- a/.harness/changes/demo/summary.md', '+++ b/.harness/changes/demo/summary.md', '@@ -0,0 +1,2 @@', '+# demo', '+' + $noteLine) -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
$sumNoNote = ($sumAOrig -split "`r?`n" | Where-Object { $_ -notmatch '(?<![A-Za-z0-9_\-])sql_review:' }) -join "`r`n"
[System.IO.File]::WriteAllText($sqlSummaryA, ($sumNoNote + "`r`n" + $noteLine + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
$bindOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$bindCode = $LASTEXITCODE
Expect 'a commit-carried summary passes the SQL gate' $bindCode 0
if ($bindCode -ne 0) { Write-Host $bindOut.TrimEnd() }
if ($bindOut -match 'in this commit') { Write-Host 'ok: the note came from this commit' }
else { Write-Host 'BAD: the commit-carried note was not reported as in-commit' -ForegroundColor Red; $fail++ }
Remove-Item -LiteralPath $diffPath -Force -ErrorAction SilentlyContinue
[System.IO.File]::WriteAllText($sqlSummaryA, $sumAOrig, (New-Object System.Text.UTF8Encoding($false)))

# two records, no pointer, no HARNESS_TASK -> must refuse instead of guessing
[System.IO.File]::WriteAllText($diffPath, (@('diff --git a/Hospital3104.sql b/Hospital3104.sql', '--- a/Hospital3104.sql', '+++ b/Hospital3104.sql', '@@ -0,0 +1 @@', '+select * from HIS4320.V_XX_SQTX_3104') -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\other-task" | Out-Null
[System.IO.File]::WriteAllText("$proj\.harness\changes\other-task\summary.md", $sumAOrig, (New-Object System.Text.UTF8Encoding($false)))
$ptrFile = Join-Path $proj '.git\harness-current-task'
$ptrOrig = $null
if (Test-Path -LiteralPath $ptrFile) { $ptrOrig = [System.IO.File]::ReadAllText($ptrFile, [System.Text.Encoding]::UTF8) }
if (Test-Path -LiteralPath $ptrFile) { Remove-Item -LiteralPath $ptrFile -Force }
Remove-Item Env:HARNESS_TASK -ErrorAction SilentlyContinue
# The right record (demo) keeps a real note; the other one does not. A correct
# binding then passes, and a random fallback would bind the EMPTY note and fail.
$sumWithNote = ($sumAOrig -split "`r?`n" | Where-Object { $_ -notmatch '(?<![A-Za-z0-9_\-])sql_review:' }) -join "`r`n"
$sumWithNote = $sumWithNote + "`r`n" + $noteLine + "`r`n"
[System.IO.File]::WriteAllText("$proj\.harness\changes\demo\summary.md", $sumWithNote, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$proj\.harness\changes\other-task\summary.md", ($sumAOrig -replace '(?m)(?<![A-Za-z0-9_\-])sql_review:[^\r\n]*', 'sql_review: TODO(not this task)'), (New-Object System.Text.UTF8Encoding($false)))
$ambOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$ambCode = $LASTEXITCODE
Expect 'two records with no pointer refuse the SQL commit' $ambCode 1
if ($ambOut -match 'multiple change records exist and none is bound') {
    Write-Host 'ok: the refusal names the unbound-records reason'
} else { Write-Host 'BAD: the ambiguous case did not name the binding failure' -ForegroundColor Red; $fail++ }
# HARNESS_TASK binds the right record even with several on disk
$env:HARNESS_TASK = 'demo'
$bindOut2 = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$bindCode2 = $LASTEXITCODE
Remove-Item Env:HARNESS_TASK -ErrorAction SilentlyContinue
Expect 'HARNESS_TASK binds the right record' $bindCode2 0
if ($bindCode2 -ne 0) { Write-Host $bindOut2.TrimEnd() }
# the task pointer binds too
[System.IO.File]::WriteAllText($ptrFile, "demo`n", (New-Object System.Text.UTF8Encoding($false)))
$bindOut3 = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$bindCode3 = $LASTEXITCODE
Expect 'the task pointer binds the right record' $bindCode3 0
if ($bindCode3 -ne 0) { Write-Host $bindOut3.TrimEnd() }
if ($ptrOrig) { [System.IO.File]::WriteAllText($ptrFile, $ptrOrig, (New-Object System.Text.UTF8Encoding($false))) } else { Remove-Item -LiteralPath $ptrFile -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $diffPath -Force -ErrorAction SilentlyContinue
[System.IO.File]::WriteAllText($sqlSummaryA, $sumAOrig, (New-Object System.Text.UTF8Encoding($false)))

# recordsTracked=true must refuse an on-disk-only review: a summary under a new
# feature directory that is neither in HEAD nor in the index cannot answer for
# this SQL change.
$cfgPathA = "$proj\scripts\harness-required.json"
$cfgOrigA = [System.IO.File]::ReadAllText($cfgPathA, [System.Text.Encoding]::UTF8)
$untrackedDir = "$proj\.harness\changes\untracked-task"
New-Item -ItemType Directory -Force -Path $untrackedDir | Out-Null
[System.IO.File]::WriteAllText("$untrackedDir\summary.md", ("# untracked`r`n" + $noteLine + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText($diffPath, (@('diff --git a/Untracked.sql b/Untracked.sql', '--- a/Untracked.sql', '+++ b/Untracked.sql', '@@ -0,0 +1 @@', '+select * from t_untracked') -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText($ptrFile, "untracked-task`n", (New-Object System.Text.UTF8Encoding($false)))
Remove-Item Env:HARNESS_TASK -ErrorAction SilentlyContinue
$untrOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$untrCode = $LASTEXITCODE
Expect 'an on-disk, untracked review is refused when recordsTracked=true' $untrCode 1
if ($untrOut -match 'not tracked by git') { Write-Host 'ok: the refusal names the untracked summary' }
else { Write-Host 'BAD: untracked review was not named' -ForegroundColor Red; $fail++ }
$cfgFalseA = $cfgOrigA -replace '("recordsTracked"\s*:\s*)true', '${1}false'
[System.IO.File]::WriteAllText($cfgPathA, $cfgFalseA, (New-Object System.Text.UTF8Encoding($false)))
$untrOut2 = & powershell -NoProfile -ExecutionPolicy Bypass -File $gateScript -Root $proj -DiffFile $diffPath 2>&1 | Out-String
$untrCode2 = $LASTEXITCODE
Expect 'recordsTracked=false allows a local-only review' $untrCode2 0
if ($untrOut2 -match 'recordsTracked=false') { Write-Host 'ok: local-only binding is a WARN under recordsTracked=false' }
else { Write-Host 'BAD: recordsTracked=false warning missing' -ForegroundColor Red; $fail++ }
[System.IO.File]::WriteAllText($cfgPathA, $cfgOrigA, (New-Object System.Text.UTF8Encoding($false)))
Remove-Item -LiteralPath $untrackedDir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $diffPath -Force -ErrorAction SilentlyContinue
if ($ptrOrig) { [System.IO.File]::WriteAllText($ptrFile, $ptrOrig, (New-Object System.Text.UTF8Encoding($false))) } else { Remove-Item -LiteralPath $ptrFile -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath "$proj\.harness\changes\other-task" -Recurse -Force -ErrorAction SilentlyContinue

# The .py mirror must agree with the .ps1 on the same scenarios. CI is
# windows-latest, so python covers the py side without a Linux runner.
if (Get-Command python -ErrorAction SilentlyContinue) {
    # rebuild the two-record state: demo carries the note, other-task is TODO
    [System.IO.File]::WriteAllText($diffPath, (@('diff --git a/Hospital3104.sql b/Hospital3104.sql', '--- a/Hospital3104.sql', '+++ b/Hospital3104.sql', '@@ -0,0 +1 @@', '+select * from HIS4320.V_XX_SQTX_3104') -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
    New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\other-task" | Out-Null
    [System.IO.File]::WriteAllText("$proj\.harness\changes\other-task\summary.md", ($sumAOrig -replace '(?m)(?<![A-Za-z0-9_\-])sql_review:[^\r\n]*', 'sql_review: TODO(not this task)'), (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText("$proj\.harness\changes\demo\summary.md", $sumWithNote, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $ptrFile) { Remove-Item -LiteralPath $ptrFile -Force }
    $pyOut = & python "$proj\scripts\sql-review-gate.py" --root $proj --diff-file $diffPath 2>&1 | Out-String
    $pyCode = $LASTEXITCODE
    Expect 'py: two records with no pointer refuse' $pyCode 1
    if ($pyOut -match 'multiple change records exist and none is bound') { Write-Host 'ok: py names the unbound-records reason' }
    else { Write-Host 'BAD: py refusal did not name the binding failure' -ForegroundColor Red; $fail++ }
    $env:HARNESS_TASK = 'demo'
    $pyOut2 = & python "$proj\scripts\sql-review-gate.py" --root $proj --diff-file $diffPath 2>&1 | Out-String
    $pyCode2 = $LASTEXITCODE
    Remove-Item Env:HARNESS_TASK -ErrorAction SilentlyContinue
    Expect 'py: HARNESS_TASK binds the right record' $pyCode2 0
    [System.IO.File]::WriteAllText($ptrFile, "demo`n", (New-Object System.Text.UTF8Encoding($false)))
    $pyOut3 = & python "$proj\scripts\sql-review-gate.py" --root $proj --diff-file $diffPath 2>&1 | Out-String
    $pyCode3 = $LASTEXITCODE
    Expect 'py: the task pointer binds the right record' $pyCode3 0
    if ($pyCode3 -ne 0) { Write-Host $pyOut3.TrimEnd() }
    # py parity: an untracked review is refused when recordsTracked=true
    $pyUntrackedDir = "$proj\.harness\changes\untracked-task"
    New-Item -ItemType Directory -Force -Path $pyUntrackedDir | Out-Null
    [System.IO.File]::WriteAllText("$pyUntrackedDir\summary.md", ("# untracked`r`n" + $noteLine + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($ptrFile, "untracked-task`n", (New-Object System.Text.UTF8Encoding($false)))
    $pyUntr = & python "$proj\scripts\sql-review-gate.py" --root $proj --diff-file $diffPath 2>&1 | Out-String
    $pyUntrCode = $LASTEXITCODE
    Expect 'py: an on-disk, untracked review is refused' $pyUntrCode 1
    if ($pyUntr -match 'not tracked by git') { Write-Host 'ok: py refusal names the untracked summary' }
    else { Write-Host 'BAD: py refusal did not name the untracked summary' -ForegroundColor Red; $fail++ }
    Remove-Item -LiteralPath $pyUntrackedDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $ptrFile -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $ptrFile -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $diffPath -Force -ErrorAction SilentlyContinue
    [System.IO.File]::WriteAllText($sqlSummaryA, $sumAOrig, (New-Object System.Text.UTF8Encoding($false)))
    Remove-Item -LiteralPath "$proj\.harness\changes\other-task" -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Write-Host '[SKIP] python not available: the .py mirror scenarios were not exercised'
}

Step 'sqlGate=true: deleting only the rule blocks the empty-diff path'
git -C $proj reset --hard HEAD -q
git -C $proj rm -q .harness/rules/SQL-review.md
git -C $proj commit -q -m rm-rule-only
Expect 'commit with only the SQL rule deleted' $LASTEXITCODE 1

Step 'sqlGate=true: deleting the rule and adding source blocks the commit'
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\.harness\rules\SQL-review.md" -Force
Set-Content -LiteralPath "$proj\Demo.java" -Value 'public class Demo {}' -Encoding UTF8
git -C $proj add -A
git -C $proj commit -q -m no-sql-rule
Expect 'commit with sqlGate=true and no rule' $LASTEXITCODE 1

Step 'sqlGate=false: explicit opt-out is respected'
$reqPath = "$proj\scripts\harness-required.json"
$req = Get-Content -LiteralPath $reqPath -Raw -Encoding UTF8
$req = $req -replace '"sqlGate"\s*:\s*true', '"sqlGate": false'
Set-Content -LiteralPath $reqPath -Value $req -Encoding UTF8
Remove-Item -LiteralPath "$proj\scripts\sql-review-gate.ps1" -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$proj\scripts\sql-review-gate.py" -Force -ErrorAction SilentlyContinue
git -C $proj add -A
git -C $proj commit -q -m sql-off
Expect 'commit with sqlGate=false' $LASTEXITCODE 0

Step 'sqlGate=false with leftover SQL artifacts is rejected'
git -C $proj reset --hard HEAD -q
Set-Content -LiteralPath "$proj\.harness\rules\SQL-review.md" -Value '# SQL review' -Encoding UTF8
Set-Content -LiteralPath "$proj\scripts\sql-review-gate.ps1" -Value '# leftover gate' -Encoding ASCII
git -C $proj add -A
git -C $proj commit -q -m false-with-artifacts
Expect 'commit with sqlGate=false and leftover artifacts' $LASTEXITCODE 1

Step 'legacy gate-only state is rejected'
git -C $proj reset --hard HEAD -q
$req = Get-Content -LiteralPath "$proj\scripts\harness-required.json" -Raw -Encoding UTF8
$req = $req -replace '(?m)^\s*"sqlGate"\s*:\s*false,\s*\r?\n', ''
Set-Content -LiteralPath "$proj\scripts\harness-required.json" -Value $req -Encoding UTF8
Set-Content -LiteralPath "$proj\scripts\sql-review-gate.ps1" -Value '# leftover gate' -Encoding ASCII
git -C $proj add -A
git -C $proj commit -q -m legacy-gate-only
Expect 'commit with legacy gate-only state' $LASTEXITCODE 1

Step 'deleting check-summary.ps1 alone is blocked even with an empty diff'
git -C $proj reset --hard HEAD -q
git -C $proj rm -q scripts/check-summary.ps1
git -C $proj commit -q -m rm-summary-check
Expect 'commit with only check-summary.ps1 deleted' $LASTEXITCODE 1

Step 'deleting the last tracked scanner is blocked'
git -C $proj reset --hard HEAD -q
# --cached leaves the worktree copies, so the hook reaches the tracked-scanner
# check instead of failing earlier on "no scanner in the worktree".
git -C $proj rm --cached -q scripts/red-line-scan.ps1 scripts/red-line-scan.py
git -C $proj commit -q -m rm-last-scanner
Expect 'commit that removes the last tracked scanner' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q

Step 'L1 claim is checked against the real diff'
git -C $proj reset --hard HEAD -q
# two source files labelled L1 is not L1
Set-Content -LiteralPath "$proj\L1a.java" -Value 'public class L1a {}' -Encoding UTF8
Set-Content -LiteralPath "$proj\L1b.java" -Value 'public class L1b {}' -Encoding UTF8
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value '- 2026-11-19 | l1-two-files | L1a.java, L1b.java | test | -' -Encoding UTF8
git -C $proj add L1a.java L1b.java .harness/changes/_small.md
git -C $proj commit -q -m l1-two-files
Expect 'L1 declaration with two source files' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\L1a.java", "$proj\L1b.java" -Force -ErrorAction SilentlyContinue

# one file but more than 30 changed lines is not L1 either
$bigLines = @('public class L1big {')
for ($i = 1; $i -le 40; $i++) { $bigLines += "    // filler $i" }
$bigLines += '}'
[System.IO.File]::WriteAllLines("$proj\L1big.java", $bigLines, (New-Object System.Text.UTF8Encoding($false)))
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value '- 2026-11-19 | l1-too-big | L1big.java | test | -' -Encoding UTF8
git -C $proj add L1big.java .harness/changes/_small.md
git -C $proj commit -q -m l1-too-big
Expect 'L1 declaration with more than 30 lines' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q
Remove-Item -LiteralPath "$proj\L1big.java" -Force -ErrorAction SilentlyContinue

Step 'stage-gate prints a paste-ready declaration and names the missing skill'
[System.IO.File]::WriteAllText("$proj\AGENTS.md", $fixed2, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '1'; Feature = 'demo' } | Out-String
Expect 'stage 1 with an existing record' $LASTEXITCODE 0
if ($out -match 'DECLARE: record=\.harness/changes/demo/summary\.md \| flow=L2') {
    Write-Host 'ok: stage 1 prints DECLARE with the flow value'
} else { Write-Host 'BAD: stage 1 did not print a DECLARE line' -ForegroundColor Red; $fail++ }

$out = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '3'; Feature = 'nosuch' } | Out-String
Expect 'stage 3 without any record' $LASTEXITCODE 1
if ($out -match '\[HINT\].*request-analysis') {
    Write-Host 'ok: a missing record names request-analysis'
} else { Write-Host 'BAD: a missing record did not name the skill' -ForegroundColor Red; $fail++ }

Step 'pre-commit reports an ignored .harness instead of passing silently'
$ig = Join-Path $TestRoot 'proj-ignore'
New-Item -ItemType Directory -Force -Path "$ig\.harness\changes\demo", "$ig\.harness\metrics", "$ig\.harness\rules" | Out-Null
[System.IO.File]::WriteAllText("$ig\.harness\rules\SQL-review.md", "# SQL review`n`nRequired before a SQL change is committed.`n", (New-Object System.Text.UTF8Encoding($false)))
Copy-Item "$pkg\assets\scripts" "$ig\scripts" -Recurse
Disable-TaskStartGate $ig
[System.IO.File]::WriteAllText("$ig\.gitignore", ".harness/`n", (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$ig\AGENTS.md", "# demo`n", (New-Object System.Text.UTF8Encoding($false)))
git -C $ig init -q
git -C $ig config user.email t@t.t
git -C $ig config user.name t
& powershell -NoProfile -ExecutionPolicy Bypass -File "$ig\scripts\install-git-hooks.ps1" -Root $ig | Out-Null
[System.IO.File]::WriteAllText("$ig\Ignored.java", "public class Ignored {}`n", (New-Object System.Text.UTF8Encoding($false)))
git -C $ig add -A
$savedEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$igOut = git -C $ig commit -m ignored-tree 2>&1 | Out-String
$ErrorActionPreference = $savedEap
if ($igOut -match 'ignored by \.gitignore') {
    Write-Host 'ok: an ignored .harness is reported by pre-commit'
} else { Write-Host 'BAD: an ignored .harness passed silently' -ForegroundColor Red; $fail++ }
$igEvents = @(Select-String -LiteralPath "$ig\.harness\metrics\gate.jsonl" -Pattern '"event":"assoc_skip","ts":"[^"]*","reason":"ignored"' -ErrorAction SilentlyContinue)
if ($igEvents.Count -ge 1) {
    Write-Host 'ok: assoc_skip records the ignored tree'
} else { Write-Host 'BAD: no assoc_skip metric for the ignored tree' -ForegroundColor Red; $fail++ }

Step 'a weaker rule table cannot ride along with violating code'
# One `git add` used to lower a rule and land the violation together: the scan
# read the weakened table from the worktree and passed. The table must be
# committed on its own, so the previous table stays in force for the code.
$ruleProj = Join-Path $TestRoot 'proj-rule'
New-Item -ItemType Directory -Force -Path "$ruleProj\.harness\changes", "$ruleProj\.harness\metrics", "$ruleProj\.harness\rules" | Out-Null
[System.IO.File]::WriteAllText("$ruleProj\.harness\rules\SQL-review.md", "# SQL review`n`nRequired before a SQL change.`n", (New-Object System.Text.UTF8Encoding($false)))
Copy-Item "$pkg\assets\scripts" "$ruleProj\scripts" -Recurse
Disable-TaskStartGate $ruleProj
[System.IO.File]::WriteAllText("$ruleProj\AGENTS.md", "# demo`n", (New-Object System.Text.UTF8Encoding($false)))
git -C $ruleProj init -q
git -C $ruleProj config user.email t@t.t
git -C $ruleProj config user.name t
& powershell -NoProfile -ExecutionPolicy Bypass -File "$ruleProj\scripts\install-git-hooks.ps1" -Root $ruleProj | Out-Null
[System.IO.File]::WriteAllText("$ruleProj\Bootstrap.java", "public class Bootstrap { }`n", (New-Object System.Text.UTF8Encoding($false)))
git -C $ruleProj add -A
git -C $ruleProj commit -q -m bootstrap
# Weaken the table and add a violating file in the same commit.
[System.IO.File]::WriteAllText("$ruleProj\scripts\red-line-rules.json", '{"rules":[{"id":"R1","pattern":"__never_matches__"}]}', (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$ruleProj\Bad.java", "public class Bad { double price = 1.5; }`n", (New-Object System.Text.UTF8Encoding($false)))
git -C $ruleProj add -A
$savedEap2 = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$ruleOut = git -C $ruleProj commit -m 'feat: weaken rules and add code' 2>&1 | Out-String
$ErrorActionPreference = $savedEap2
if ($ruleOut -match 'changes together with source code') {
    Write-Host 'ok: rule table + source in one commit is blocked'
} else { Write-Host 'BAD: a weakened rule table rode along with code' -ForegroundColor Red; $fail++ }
# The rule change alone is allowed.
$ErrorActionPreference = 'Continue'
git -C $ruleProj reset -q Bad.java 2>&1 | Out-Null
git -C $ruleProj commit -q -m 'chore: rule table' -- scripts/red-line-rules.json 2>&1 | Out-Null
$ruleAloneCode = $LASTEXITCODE
$ErrorActionPreference = $savedEap2
if ($ruleAloneCode -eq 0) {
    Write-Host 'ok: the rule change alone is allowed'
} else { Write-Host 'BAD: a standalone rule change was blocked' -ForegroundColor Red; $fail++ }

# A summary copied from the template writes "- <label>:`corrections: 2`".
# The old anchored regex only matched a bare "corrections: 2", so the
# corrections-attributed row passed while check-summary failed the same rule
# under summary-fields-final. Assert the row itself, not just the exit code.
Step 'stage 10: template-shaped corrections are attributed'
$sumPath = "$proj\.harness\changes\demo\summary.md"
$sumOrig = [System.IO.File]::ReadAllText($sumPath, [System.Text.Encoding]::UTF8)
$sumMut = $sumOrig -replace '(?m)(?<![A-Za-z0-9_\-])corrections:\s*0(?=`|\r?$)', 'corrections: 2'
$sumMut = ($sumMut -split "`r?`n" | Where-Object { $_ -notmatch '(?<![A-Za-z0-9_\-])lesson_id:' }) -join "`r`n"
[System.IO.File]::WriteAllText($sumPath, $sumMut, (New-Object System.Text.UTF8Encoding($false)))
$savedEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$s10 = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ErrorActionPreference = $savedEap
if ($s10 -match 'corrections-attributed') {
    if ($s10 -match '(?m)^\s*\[FAIL\].*corrections-attributed|corrections-attributed.*FAIL') {
        Write-Host 'ok: template-shaped corrections without a lesson_id fail the row'
    } else {
        Write-Host 'BAD: corrections-attributed passed on the template shape' -ForegroundColor Red
        $fail++
    }
} else {
    Write-Host 'BAD: stage 10 did not report the corrections-attributed row' -ForegroundColor Red
    $fail++
}
# No record-skill log exists in this fixture: stage 10 must say so, without
# blocking (the harness cannot observe Skill calls itself).
if ($s10 -match '\[WARN\].*skill-log') { Write-Host 'ok: a missing record-skill log is a WARN at stage 10' }
else { Write-Host 'BAD: a missing record-skill log was not reported' -ForegroundColor Red; $fail++ }
# A log that exists but lacks a declared skill must name the gap: checking only
# that the file exists let "declared but never recorded" pass silently.
$skillLogDir = "$proj\.harness\metrics"
New-Item -ItemType Directory -Force -Path $skillLogDir | Out-Null
[System.IO.File]::WriteAllText("$skillLogDir\skill-calls.jsonl", ('{"ts":"2026-01-01T00:00:00Z","skill":"coding-skill","feature":"demo"}' + "`n"), (New-Object System.Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
$s10c = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ErrorActionPreference = $savedEap
if ($s10c -match 'skill-log.*no record-skill call record for: request-analysis') {
    Write-Host 'ok: a declared skill without a call record is named'
} else { Write-Host 'BAD: an unrecorded declared skill was not named' -ForegroundColor Red; $fail++ }
[System.IO.File]::AppendAllText("$skillLogDir\skill-calls.jsonl", ('{"ts":"2026-01-01T00:00:01Z","skill":"request-analysis","feature":"demo"}' + "`n"), (New-Object System.Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
$s10d = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ErrorActionPreference = $savedEap
if (($s10d -match '\[PASS\].*skill-log') -and ($s10d -notmatch '\[WARN\].*skill-log')) {
    Write-Host 'ok: a fully recorded skill set passes skill-log'
} else { Write-Host 'BAD: a fully recorded skill set did not pass skill-log' -ForegroundColor Red; $fail++ }
# "none" may carry an inline reason (check-summary accepts it); it must not be
# parsed into skills named none/because.
$noneSum = $sumMut -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: none, because no skill applies'
[System.IO.File]::WriteAllText($sumPath, $noneSum, (New-Object System.Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
$s10e = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ErrorActionPreference = $savedEap
if (($s10e -match '\[PASS\].*skill-log') -and ($s10e -notmatch 'no record-skill call record for: none')) {
    Write-Host 'ok: loaded_skills none with an inline reason is not parsed as skills'
} else { Write-Host 'BAD: loaded_skills none with a reason was parsed as skills' -ForegroundColor Red; $fail++ }
[System.IO.File]::WriteAllText($sumPath, $sumMut, (New-Object System.Text.UTF8Encoding($false)))
$sumFixed = $sumMut + "`r`n- lesson_id: demo-lesson`r`n"
[System.IO.File]::WriteAllText($sumPath, $sumFixed, (New-Object System.Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
$s10b = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ErrorActionPreference = $savedEap
if ($s10b -match '(?m)^\s*\[PASS\].*corrections-attributed|corrections-attributed.*PASS') {
    Write-Host 'ok: a real lesson_id clears the row'
} else {
    Write-Host 'BAD: corrections-attributed did not pass with a lesson_id' -ForegroundColor Red
    $fail++
}
[System.IO.File]::WriteAllText($sumPath, $sumOrig, (New-Object System.Text.UTF8Encoding($false)))

Step 'multi-module compile/test coverage'
# A multi-module project declares one row per module. stage-gate must run only
# the rows for touched_modules; running module-a for a module-b change hides the
# missing compile/test. The gate script is the package copy, run with -Root.
$gate = "$pkg\assets\scripts\stage-gate.ps1"
$mm = Join-Path $TestRoot 'proj-mm'
New-Item -ItemType Directory -Force -Path "$mm\.harness\changes\demo" | Out-Null
$mmAgents = @'
# mm project

## 必跑命令

| 用途 | 模块 | 命令 |
| --- | --- | --- |
| 编译 / 类型检查 | module-a | cmd /c echo a>module-a.compiled |
| 编译 / 类型检查 | module-b | cmd /c echo b>module-b.compiled |
| 跑全部测试 | module-a | cmd /c echo a>module-a.tested |
| 跑全部测试 | module-b | cmd /c echo b>module-b.tested |
'@
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $mmAgents, (New-Object System.Text.UTF8Encoding($true)))
$mmSum = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: module-b'
[System.IO.File]::WriteAllText("$mm\.harness\changes\demo\summary.md", $mmSum, (New-Object System.Text.UTF8Encoding($false)))

# Stage 1 reads the table but never runs a command and never blocks: harness-start
# creates the record at stage 1, so a hard FAIL here would make adoption impossible.
$outS1 = Invoke-Harness $gate @{ Root = $mm; Stage = '1'; Feature = 'demo' } | Out-String
if (($outS1 -match '\[PASS\]\s+module-commands') -and -not ($outS1 -match '\[FAIL\]\s+module-commands')) {
    Write-Host 'ok: stage 1 passes when every touched module has a row'
} else { Write-Host 'BAD: stage 1 did not pass an existing module row' -ForegroundColor Red; $fail++ }

Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'multi-module stage 3 compiles only the touched module' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm\module-b.compiled") -and -not (Test-Path -LiteralPath "$mm\module-a.compiled")) {
    Write-Host 'ok: stage 3 ran module-b compile, not module-a'
} else { Write-Host 'BAD: stage 3 did not target module-b compile' -ForegroundColor Red; $fail++ }

Invoke-Harness $gate @{ Root = $mm; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'multi-module stage 5 tests only the touched module' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm\module-b.tested") -and -not (Test-Path -LiteralPath "$mm\module-a.tested")) {
    Write-Host 'ok: stage 5 ran module-b tests, not module-a'
} else { Write-Host 'BAD: stage 5 did not target module-b tests' -ForegroundColor Red; $fail++ }

# Dropping the module-b compile row must BLOCK: a touched module without a row
# is a configuration gap, not a free pass.
$noB = ($mmAgents -split "`r?`n" | Where-Object { $_ -notmatch 'module-b' }) -join "`r`n"
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $noB, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'multi-module stage 3 blocks a touched module with no row' $LASTEXITCODE 1
if ($out -match 'no compile/test command for module module-b') {
    Write-Host 'ok: the missing-module failure names module-b'
} else { Write-Host 'BAD: missing module-b row not reported' -ForegroundColor Red; $fail++ }

# The same gap is a WARN at stage 1, so the record can be created and the row
# added afterwards; the hard stop stays at stage 3/5/7/8.
$outS1b = Invoke-Harness $gate @{ Root = $mm; Stage = '1'; Feature = 'demo' } | Out-String
if (($outS1b -match '\[WARN\]\s+module-commands') -and ($outS1b -match 'module-b') -and -not ($outS1b -match '\[FAIL\]\s+module-commands')) {
    Write-Host 'ok: stage 1 warns (never fails) about a missing module row'
} else { Write-Host 'BAD: stage 1 did not warn about the missing module row' -ForegroundColor Red; $fail++ }

# A module list prefilled from the plan is a keyword guess, not a confirmed
# decision: a missing row is a WARN so stage 3/5/7 do not turn a guess into a
# red gate. A command that really ran and failed still blocks (tested above).
$planSum = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: module-b'
$planSum = $planSum -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules_source:[^\r\n]*', 'touched_modules_source: plan'
[System.IO.File]::WriteAllText("$mm\.harness\changes\demo\summary.md", $planSum, (New-Object System.Text.UTF8Encoding($false)))
$outPlan = Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'plan-suggested missing module row is a WARN' $LASTEXITCODE 0
if ($outPlan -match 'plan-suggested modules') {
    Write-Host 'ok: plan-sourced touched_modules downgrades a missing row to WARN'
} else { Write-Host 'BAD: plan-sourced module gap was not named' -ForegroundColor Red; $fail++ }

# A * row is the default for every module when it has no exact row.
$starAgents = @'
# mm project

## 必跑命令

| 用途 | 模块 | 命令 |
| --- | --- | --- |
| 编译 / 类型检查 | * | cmd /c echo star>module-star.compiled |
| 跑全部测试 | * | cmd /c echo star>module-star.tested |
'@
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $starAgents, (New-Object System.Text.UTF8Encoding($true)))
# A * row also satisfies the stage 1 read-only probe.
$outS1c = Invoke-Harness $gate @{ Root = $mm; Stage = '1'; Feature = 'demo' } | Out-String
if (($outS1c -match '\[PASS\]\s+module-commands') -and -not ($outS1c -match '\[FAIL\]\s+module-commands')) {
    Write-Host 'ok: stage 1 accepts a * default row'
} else { Write-Host 'BAD: stage 1 did not accept the * row' -ForegroundColor Red; $fail++ }
Remove-Item -LiteralPath "$mm\module-star.compiled" -Force -ErrorAction SilentlyContinue
Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'multi-module stage 3 falls back to the * row' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$mm\module-star.compiled") {
    Write-Host 'ok: module-b used the * compile row'
} else { Write-Host 'BAD: the * row did not run for module-b' -ForegroundColor Red; $fail++ }

# A placeholder command is not coverage: stage 5 treats "<...>" as SKIP/FAIL, so
# stage 1 must warn instead of claiming the module is covered.
$phAgents = @'
# mm project

## 必跑命令

| 用途 | 模块 | 命令 |
| --- | --- | --- |
| 编译 / 类型检查 | module-b | <compile module-b> |
| 跑全部测试 | module-b | <test module-b> |
'@
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $phAgents, (New-Object System.Text.UTF8Encoding($true)))
$outS1d = Invoke-Harness $gate @{ Root = $mm; Stage = '1'; Feature = 'demo' } | Out-String
if (($outS1d -match '\[WARN\]\s+module-commands') -and -not ($outS1d -match '\[PASS\]\s+module-commands')) {
    Write-Host 'ok: stage 1 does not count a placeholder row as coverage'
} else { Write-Host 'BAD: stage 1 accepted a placeholder module row' -ForegroundColor Red; $fail++ }

# A two-column table still runs its single command, but the detail warns that a
# module column is needed. That warning must not block (upgrade compatibility).
$mm2 = Join-Path $TestRoot 'proj-mm2'
New-Item -ItemType Directory -Force -Path "$mm2\.harness\changes\demo" | Out-Null
$mm2Agents = @'
# mm project

## 必跑命令

| 用途 | 命令 |
| --- | --- |
| 编译 / 类型检查 | cmd /c echo single>single.compiled |
| 跑全部测试 | cmd /c echo single>single.tested |
'@
[System.IO.File]::WriteAllText("$mm2\AGENTS.md", $mm2Agents, (New-Object System.Text.UTF8Encoding($true)))
[System.IO.File]::WriteAllText("$mm2\.harness\changes\demo\summary.md", $mmSum, (New-Object System.Text.UTF8Encoding($false)))
$out2 = Invoke-Harness $gate @{ Root = $mm2; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'two-column table still opens stage 3' $LASTEXITCODE 0
if (($out2 -match 'single command; add a') -and (Test-Path -LiteralPath "$mm2\single.compiled")) {
    Write-Host 'ok: single-command table runs and warns about modules'
} else { Write-Host 'BAD: single-command compatibility warning missing' -ForegroundColor Red; $fail++ }

# An empty declaration on a table WITH a module column must not run the first
# module row: module-a would compile while a module-b change was called PASS.
$emptySum = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: none'
[System.IO.File]::WriteAllText("$mm\.harness\changes\demo\summary.md", $emptySum, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $mmAgents, (New-Object System.Text.UTF8Encoding($true)))
$out = Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'empty touched_modules without a * row blocks stage 3' $LASTEXITCODE 1
if (($out -replace '\s+', '') -match 'empty/none') {
    Write-Host 'ok: empty declaration is reported as a gap'
} else { Write-Host 'BAD: empty declaration not reported' -ForegroundColor Red; $fail++ }

# With a * row the same declaration runs the default row.
[System.IO.File]::WriteAllText("$mm\AGENTS.md", ($mmAgents + "`r`n" + '| 编译 / 类型检查 | * | cmd /c echo s>empty-star.compiled |'), (New-Object System.Text.UTF8Encoding($true)))
Remove-Item -LiteralPath "$mm\module-a.compiled","$mm\empty-star.compiled" -Force -ErrorAction SilentlyContinue
Invoke-Harness $gate @{ Root = $mm; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'empty touched_modules with a * row opens stage 3' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm\empty-star.compiled") -and -not (Test-Path -LiteralPath "$mm\module-a.compiled")) {
    Write-Host 'ok: an empty declaration used the * row, not module-a'
} else { Write-Host 'BAD: empty declaration did not use the * row' -ForegroundColor Red; $fail++ }

# A docs-only change cannot run any module command. The empty declaration used to
# be a hard FAIL that test_skip_reason could not excuse, so the documented reason
# (the escape hatch every other missing row has) was ignored here.
$reasonSum = $emptySum -replace '(?m)(?<![A-Za-z0-9_\-])test_skip_reason:[^\r\n]*', 'test_skip_reason: docs-only change, no module command to run'
[System.IO.File]::WriteAllText("$mm\.harness\changes\demo\summary.md", $reasonSum, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$mm\AGENTS.md", $mmAgents, (New-Object System.Text.UTF8Encoding($true)))
$outR = Invoke-Harness $gate @{ Root = $mm; Stage = '5'; Feature = 'demo' } | Out-String
Expect 'empty touched_modules with a documented reason opens stage 5' $LASTEXITCODE 0
if (($outR -match 'compile skipped') -and ($outR -match 'tests skipped')) {
    Write-Host 'ok: documented empty declaration is a WARN for compile and tests'
} else { Write-Host 'BAD: documented empty declaration not reported as WARN' -ForegroundColor Red; $fail++ }

# The template tells projects to write "-" when a test command exists. That token
# is not a reason, and accepting it let a copied template excuse the gap.
$dashSum = $emptySum -replace '(?m)(?<![A-Za-z0-9_\-])test_skip_reason:[^\r\n]*', 'test_skip_reason: -'
[System.IO.File]::WriteAllText("$mm\.harness\changes\demo\summary.md", $dashSum, (New-Object System.Text.UTF8Encoding($false)))
Invoke-Harness $gate @{ Root = $mm; Stage = '5'; Feature = 'demo' } | Out-Null
Expect 'a dash is not a skip reason (template default stays blocked)' $LASTEXITCODE 1

# The purpose cell decides which row is a compile row. Matching the whole line
# made a test row whose parenthetical mentions compile satisfy the compile gate,
# and a lint row was treated as a compile row.
$mm3 = Join-Path $TestRoot 'proj-mm3'
New-Item -ItemType Directory -Force -Path "$mm3\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm3\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 模块 | 命令 |',
    '| --- | --- | --- |',
    '| 跑全部测试（含编译） | module-b | cmd /c echo t>purpose-test.tested |',
    '| 编译前 Lint | module-b | cmd /c echo l>purpose-lint.ran |'
)
[System.IO.File]::WriteAllText("$mm3\.harness\changes\demo\summary.md", $mmSum, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness $gate @{ Root = $mm3; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'test/lint purposes do not satisfy the compile gate' $LASTEXITCODE 1
if (-not (Test-Path -LiteralPath "$mm3\purpose-lint.ran")) {
    Write-Host 'ok: a mislabeled row did not run as a compile command'
} else { Write-Host 'BAD: the lint row was executed as compile' -ForegroundColor Red; $fail++ }

# A placeholder exact row is not a PASS and must not hide a real * row.
$mm4 = Join-Path $TestRoot 'proj-mm4'
New-Item -ItemType Directory -Force -Path "$mm4\.harness\changes\demo" | Out-Null
$phAgents = @'
# mm project

## 必跑命令

| 用途 | 模块 | 命令 |
| --- | --- | --- |
| 编译 / 类型检查 | module-a | cmd /c echo a>ph-a.compiled |
| 编译 / 类型检查 | module-b | - |
'@
[System.IO.File]::WriteAllText("$mm4\AGENTS.md", $phAgents, (New-Object System.Text.UTF8Encoding($true)))
[System.IO.File]::WriteAllText("$mm4\.harness\changes\demo\summary.md", $mmSum, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness $gate @{ Root = $mm4; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'placeholder module row is a SKIP, not a PASS' $LASTEXITCODE 0
if (($out -match '\[SKIP\].*compiles') -and ($out -notmatch '\[PASS\].*compiles')) {
    Write-Host 'ok: a placeholder module row is reported as SKIP'
} else { Write-Host 'BAD: placeholder module row was counted as PASS' -ForegroundColor Red; $fail++ }

[System.IO.File]::WriteAllText("$mm4\AGENTS.md", ($phAgents + "`r`n" + '| 编译 / 类型检查 | * | cmd /c echo s>ph-star.compiled |'), (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness $gate @{ Root = $mm4; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'placeholder exact row falls back to the * row' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$mm4\ph-star.compiled") {
    Write-Host 'ok: the * row ran instead of the placeholder'
} else { Write-Host 'BAD: the placeholder shadowed the * row' -ForegroundColor Red; $fail++ }

# An older rules file without moduleCommands must still recognise a 3-column
# table; silently disabling module coverage would run nothing and pass.
$mm5 = Join-Path $TestRoot 'proj-mm5'
New-Item -ItemType Directory -Force -Path "$mm5\.harness\changes\demo" | Out-Null
Copy-Item "$pkg\assets\scripts" "$mm5\scripts" -Recurse
$mm5Rules = Join-Path $mm5 'scripts\stage-gate-rules.json'
$rulesObj = Get-Content -LiteralPath $mm5Rules -Raw -Encoding UTF8 | ConvertFrom-Json
$rulesObj.PSObject.Properties.Remove('moduleCommands')
[System.IO.File]::WriteAllText($mm5Rules, ($rulesObj | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText("$mm5\AGENTS.md", $mmAgents, (New-Object System.Text.UTF8Encoding($true)))
[System.IO.File]::WriteAllText("$mm5\.harness\changes\demo\summary.md", $mmSum, (New-Object System.Text.UTF8Encoding($false)))
$out = Invoke-Harness "$mm5\scripts\stage-gate.ps1" @{ Root = $mm5; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'rules without moduleCommands still cover the module column' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm5\module-b.compiled") -and (($out -replace '\s+', '') -match 'moduleCommandsconfigmissing')) {
    Write-Host 'ok: built-in headers ran module-b and the fallback is named'
} else { Write-Host 'BAD: moduleCommands fallback missing' -ForegroundColor Red; $fail++ }

# Header recognition: a table without a command header puts the command in the
# second column, not in the last one.
$mm6 = Join-Path $TestRoot 'proj-mm6'
New-Item -ItemType Directory -Force -Path "$mm6\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm6\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 执行方式 | 说明 |',
    '| --- | --- | --- |',
    '| 编译 / 类型检查 | cmd /c echo x>second.compiled | cmd /c echo bad>last.ran |'
)
Set-Content -LiteralPath "$mm6\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- touched_modules: module-b')
$out = Invoke-Harness $gate @{ Root = $mm6; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'headerless command falls back to the second column' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm6\second.compiled") -and -not (Test-Path -LiteralPath "$mm6\last.ran")) {
    Write-Host 'ok: second column ran, the note column did not'
} else { Write-Host 'BAD: command column fallback ran the wrong cell' -ForegroundColor Red; $fail++ }

# A header cell that merely contains the command word must not win over the
# exact command header.
Set-Content -LiteralPath "$mm6\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 编译/测试命令 | 模块 | 命令 |',
    '| --- | --- | --- |',
    '| 编译 / 类型检查 | module-b | cmd /c echo t>third.compiled |'
)
$out = Invoke-Harness $gate @{ Root = $mm6; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'exact command header wins over a containing header' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$mm6\third.compiled") {
    Write-Host 'ok: the exact command column ran'
} else { Write-Host 'BAD: the containing header was chosen as the command' -ForegroundColor Red; $fail++ }

# Two modules sharing one command must run once with both names in the label.
$mm7 = Join-Path $TestRoot 'proj-mm7'
New-Item -ItemType Directory -Force -Path "$mm7\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm7\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 模块 | 命令 |',
    '| --- | --- | --- |',
    '| 编译 / 类型检查 | module-a | cmd /c echo sh>shared.compiled |',
    '| 编译 / 类型检查 | module-b | cmd /c echo sh>shared.compiled |'
)
Set-Content -LiteralPath "$mm7\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- touched_modules: module-a, module-b')
$out = Invoke-Harness $gate @{ Root = $mm7; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'shared command covers both modules' $LASTEXITCODE 0
if (($out -replace '\s+', '') -match 'module-a\+module-b') {
    Write-Host 'ok: the deduplicated command names both modules'
} else { Write-Host 'BAD: the deduplicated command names only one module' -ForegroundColor Red; $fail++ }

# touched_modules recognises only a field line. An annotated name or a trailing
# dot still resolves; a prose line that merely mentions the word does not.
$mm8 = Join-Path $TestRoot 'proj-mm8'
New-Item -ItemType Directory -Force -Path "$mm8\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm8\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 模块 | 命令 |',
    '| --- | --- | --- |',
    '| 编译 / 类型检查 | module-a | cmd /c echo a>parse-a.compiled |',
    '| 编译 / 类型检查 | module-b | cmd /c echo b>parse-b.compiled |'
)
Set-Content -LiteralPath "$mm8\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- 触及模块：module-b（新增）')
Invoke-Harness $gate @{ Root = $mm8; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'annotated touched_modules resolves the module' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm8\parse-b.compiled") -and -not (Test-Path -LiteralPath "$mm8\parse-a.compiled")) {
    Write-Host 'ok: a parenthetical note is stripped from the module name'
} else { Write-Host 'BAD: annotated module name not resolved' -ForegroundColor Red; $fail++ }

Remove-Item -LiteralPath "$mm8\parse-b.compiled" -Force -ErrorAction SilentlyContinue
Set-Content -LiteralPath "$mm8\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- `touched_modules`: module-b.')
Invoke-Harness $gate @{ Root = $mm8; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'backticked touched_modules with a trailing dot resolves' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$mm8\parse-b.compiled") {
    Write-Host 'ok: the trailing dot is stripped from the module name'
} else { Write-Host 'BAD: trailing dot not stripped' -ForegroundColor Red; $fail++ }

Remove-Item -LiteralPath "$mm8\parse-b.compiled" -Force -ErrorAction SilentlyContinue
Set-Content -LiteralPath "$mm8\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '', 'note: touched_modules: module-b')
$out = Invoke-Harness $gate @{ Root = $mm8; Stage = '3'; Feature = 'demo' } | Out-String
Expect 'a prose mention of touched_modules is not a declaration' $LASTEXITCODE 1
if (-not (Test-Path -LiteralPath "$mm8\parse-b.compiled")) {
    Write-Host 'ok: the prose mention did not run a module command'
} else { Write-Host 'BAD: prose was parsed as the declaration' -ForegroundColor Red; $fail++ }

# A blank line ends the table; a second table in the same section is not merged.
$mm9 = Join-Path $TestRoot 'proj-mm9'
New-Item -ItemType Directory -Force -Path "$mm9\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm9\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 命令 |',
    '| --- | --- |',
    '| 编译 / 类型检查 | cmd /c echo one>first-table.compiled |',
    '',
    '| 用途 | 命令 |',
    '| --- | --- |',
    '| 编译 / 类型检查 | cmd /c echo two>second-table.ran |'
)
Set-Content -LiteralPath "$mm9\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- touched_modules: none')
Invoke-Harness $gate @{ Root = $mm9; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'a blank line ends the run-commands table' $LASTEXITCODE 0
if ((Test-Path -LiteralPath "$mm9\first-table.compiled") -and -not (Test-Path -LiteralPath "$mm9\second-table.ran")) {
    Write-Host 'ok: the second table was not merged into the first'
} else { Write-Host 'BAD: two tables were merged' -ForegroundColor Red; $fail++ }

# An escaped pipe belongs to the command, not to the table.
$mm10 = Join-Path $TestRoot 'proj-mm10'
New-Item -ItemType Directory -Force -Path "$mm10\.harness\changes\demo" | Out-Null
Set-Content -LiteralPath "$mm10\AGENTS.md" -Encoding UTF8 -Value @(
    '# mm project',
    '',
    '## 必跑命令',
    '',
    '| 用途 | 模块 | 命令 |',
    '| --- | --- | --- |',
    "| 编译 / 类型检查 | module-b | Set-Content pipe.compiled 'a\|b' |"
)
Set-Content -LiteralPath "$mm10\.harness\changes\demo\summary.md" -Encoding UTF8 -Value @('# demo', '', '- touched_modules: module-b')
Invoke-Harness $gate @{ Root = $mm10; Stage = '3'; Feature = 'demo' } | Out-Null
Expect 'an escaped pipe stays inside the command' $LASTEXITCODE 0
if (Test-Path -LiteralPath "$mm10\pipe.compiled") {
    Write-Host 'ok: the escaped pipe did not split the row'
} else { Write-Host 'BAD: the escaped pipe truncated the command' -ForegroundColor Red; $fail++ }

Step 'task-start gate: requireTaskStart checks a summary commit'
# The gate is opt-in and defaults to false, so every earlier commit in this
# fixture is already unaffected. Turn it on and commit the switch with no
# summary staged: harness-only commits stay exempt.
$reqPath = "$proj\scripts\harness-required.json"
$reqText = Get-Content -LiteralPath $reqPath -Raw -Encoding UTF8
$reqText = $reqText -replace '"requireTaskStart"\s*:\s*false', '"requireTaskStart": true'
Set-Content -LiteralPath $reqPath -Value $reqText -Encoding UTF8
git -C $proj add scripts/harness-required.json
git -C $proj commit -q -m 'chore: turn on the task-start gate'
Expect 'a harness-only commit passes with the switch on' $LASTEXITCODE 0

# harness-start guards: path traversal, L0, and the multi-module warning
$hsScript = "$proj\scripts\harness-start.ps1"
$savedEap4 = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$hsTrav = & powershell -NoProfile -ExecutionPolicy Bypass -File $hsScript -Root $proj -Feature '..\..\evil' -SkipPlan 2>&1 | Out-String
$travCode = $LASTEXITCODE
$hsL0 = & powershell -NoProfile -ExecutionPolicy Bypass -File $hsScript -Root $proj -Feature demo -Flow L0 -SkipPlan 2>&1 | Out-String
$l0Code = $LASTEXITCODE
New-Item -ItemType Directory -Force -Path "$proj\.harness\modules" | Out-Null
Set-Content -LiteralPath "$proj\.harness\modules\core.md" -Value '# core' -Encoding UTF8
$hsMod = & powershell -NoProfile -ExecutionPolicy Bypass -File $hsScript -Root $proj -Feature warn-case -SkipPlan 2>&1 | Out-String
$ErrorActionPreference = $savedEap4
Expect 'harness-start refuses a path-traversal feature' $travCode 1
Expect 'harness-start refuses -Flow L0' $l0Code 1
if ($hsMod -match 'touched_modules=none') { Write-Host 'ok: an empty -Modules warns when modules are declared' }
else { Write-Host 'BAD: the multi-module warning is missing' -ForegroundColor Red; $fail++ }
Remove-Item -LiteralPath "$proj\.harness\modules" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$proj\.harness\changes\warn-case" -Recurse -Force -ErrorAction SilentlyContinue

# A plan-prefilled module list records its provenance, so stage-gate can tell a
# keyword guess from a confirmed list. The summary is created before stage 1, so
# it is readable even when stage 1 still fails on the template placeholders.
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\_template" | Out-Null
Copy-Item "$pkg\assets\.harness\changes\_template\summary.md" "$proj\.harness\changes\_template\summary.md" -Force
New-Item -ItemType Directory -Force -Path "$proj\.harness\modules" | Out-Null
Set-Content -LiteralPath "$proj\.harness\modules\democard.md" -Value @('# demo module', '', 'order export gateway') -Encoding UTF8
$savedEap6 = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$null = & powershell -NoProfile -ExecutionPolicy Bypass -File $hsScript -Root $proj -Feature source-case -Requirement 'order export' 2>&1
$ErrorActionPreference = $savedEap6
$srcSummary = Get-Content -LiteralPath "$proj\.harness\changes\source-case\summary.md" -Raw -Encoding UTF8
if (($srcSummary -match 'touched_modules_source:\s*plan') -and ($srcSummary -match 'touched_modules:\s*democard')) {
    Write-Host 'ok: plan-prefilled touched_modules records its source'
} else { Write-Host 'BAD: touched_modules_source was not set to plan' -ForegroundColor Red; $fail++ }
Remove-Item -LiteralPath "$proj\.harness\modules" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$proj\.harness\changes\source-case" -Recurse -Force -ErrorAction SilentlyContinue

Step 'stage 4 self-scans a staged violation even when gate.jsonl says pass'
$rlGate = Join-Path $TestRoot 'rl-gate'
New-Item -ItemType Directory -Force -Path $rlGate | Out-Null
Copy-Item "$pkg\assets\scripts" "$rlGate\scripts" -Recurse
git -C $rlGate init -q
git -C $rlGate config user.email t@t.t
git -C $rlGate config user.name t
Set-Content -LiteralPath "$rlGate\AGENTS.md" -Value '# demo' -Encoding UTF8
& powershell -NoProfile -ExecutionPolicy Bypass -File "$rlGate\scripts\install-git-hooks.ps1" -Root $rlGate | Out-Null
# sqlGate is on by default; without a SQL rule the hook refuses the base commit,
# leaving every script staged and hiding the "clean tree" branch under test.
New-Item -ItemType Directory -Force -Path "$rlGate\.harness\rules" | Out-Null
Set-Content -LiteralPath "$rlGate\.harness\rules\SQL-review.md" -Value @('# SQL review', '- tables', '- indexes') -Encoding UTF8
New-Item -ItemType Directory -Force -Path "$rlGate\.harness\metrics" | Out-Null
Add-Content -LiteralPath "$rlGate\.harness\metrics\gate.jsonl" -Value '{"event":"scan","ts":"2026-01-01T00:00:00Z","blocked":0,"files":1,"hunks":1}' -Encoding UTF8
git -C $rlGate add AGENTS.md scripts .harness/rules/SQL-review.md .harness/metrics/gate.jsonl
git -C $rlGate commit -q -m base
Expect 'stage 4 fixture base commit' $LASTEXITCODE 0
Set-Content -LiteralPath "$rlGate\StagedViolation.java" -Value 'public class StagedViolation { void f() { throw new RuntimeException("x"); } }' -Encoding UTF8
git -C $rlGate add StagedViolation.java
$s4 = Invoke-Harness "$rlGate\scripts\stage-gate.ps1" @{ Root = $rlGate; Stage = '4' } | Out-String
Expect 'stage 4 blocks a staged violation despite a passing record' $LASTEXITCODE 1
if (($s4 -match 'incremental scan failed') -and ($s4 -match 'rerun:')) {
    Write-Host 'ok: stage 4 judged the staged diff and kept the rerun task book'
} else { Write-Host 'BAD: staged violation was not self-scanned with a rerun command' -ForegroundColor Red; $fail++ }
git -C $rlGate reset -q HEAD -- StagedViolation.java
Remove-Item -LiteralPath "$rlGate\StagedViolation.java" -Force -ErrorAction SilentlyContinue

# Staged clean + unstaged change: scanning the staged half alone and printing
# PASS hid the unscanned worktree half. The gate must name it as a WARN.
# The unstaged file must be TRACKED: `git diff --name-only` ignores untracked
# files, so an untracked fixture would make the assertion pass for the wrong
# reason.
Step 'stage 4 warns when an unstaged change sits next to a staged increment'
Set-Content -LiteralPath "$rlGate\Clean.java" -Value 'public class Clean { }' -Encoding ASCII
git -C $rlGate add Clean.java
Add-Content -LiteralPath "$rlGate\AGENTS.md" -Value '<!-- unstaged worktree edit -->' -Encoding ASCII
$s4c = Invoke-Harness "$rlGate\scripts\stage-gate.ps1" @{ Root = $rlGate; Stage = '4' } | Out-String
Expect 'stage 4 stays open when only the worktree is dirty' $LASTEXITCODE 0
if (($s4c -match '\[WARN\]\s+red-lines') -and ($s4c -match 'unstaged') -and ($s4c -notmatch '\[PASS\]\s+red-lines')) {
    Write-Host 'ok: an unstaged half is named as WARN, not silently passed'
} else {
    Write-Host 'BAD: mixed staged/unstaged state was reported as a PASS' -ForegroundColor Red; $fail++
}
# The same state must block when the caller asks for a strict worktree (CI /
# release close-out). Default stays WARN: an unstaged edit is normal mid-task.
# The unstaged half must be a BUSINESS file: harness-owned AGENTS.md is ignored
# by strict mode by design.
Step 'stage 4 fails on unstaged changes with -StrictWorktree'
Set-Content -LiteralPath "$rlGate\Business.java" -Value 'public class Business { }' -Encoding ASCII
git -C $rlGate add Business.java
Add-Content -LiteralPath "$rlGate\Business.java" -Value '// unstaged edit' -Encoding ASCII
$s4s = Invoke-Harness "$rlGate\scripts\stage-gate.ps1" @{ Root = $rlGate; Stage = '4'; StrictWorktree = $true } | Out-String -Width 4096
Expect 'stage 4 blocks on unstaged changes under -StrictWorktree' $LASTEXITCODE 1
if (($s4s -match '\[FAIL\]\s+red-lines') -and ($s4s -match 'Business\.java') -and ($s4s -match 'rerun:')) {
    Write-Host 'ok: -StrictWorktree turns the unstaged WARN into a task-book FAIL'
} else {
    Write-Host 'BAD: -StrictWorktree did not block on unstaged changes' -ForegroundColor Red; $fail++
}
git -C $rlGate checkout -- AGENTS.md
git -C $rlGate checkout -- .harness/metrics/gate.jsonl
git -C $rlGate reset -q HEAD -- Clean.java
git -C $rlGate reset -q HEAD -- Business.java
Remove-Item -LiteralPath "$rlGate\Clean.java" -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath "$rlGate\Business.java" -Force -ErrorAction SilentlyContinue
# Only untracked, nothing staged: git diff omits untracked files, so strict mode
# must collect them itself or the "whole worktree" promise is empty.
Step 'stage 4 -StrictWorktree blocks on an untracked file'
Set-Content -LiteralPath "$rlGate\OnlyUntracked.java" -Value 'public class OnlyUntracked { }' -Encoding ASCII
$s4u = Invoke-Harness "$rlGate\scripts\stage-gate.ps1" @{ Root = $rlGate; Stage = '4'; StrictWorktree = $true } | Out-String -Width 4096
Expect 'stage 4 blocks on an untracked file under -StrictWorktree' $LASTEXITCODE 1
if (($s4u -match '\[FAIL\]\s+red-lines') -and ($s4u -match 'OnlyUntracked\.java') -and ($s4u -match 'rerun:')) {
    Write-Host 'ok: an untracked file is named and blocking under -StrictWorktree'
} else {
    Write-Host 'BAD: -StrictWorktree did not block on an untracked file' -ForegroundColor Red; $fail++
}
Remove-Item -LiteralPath "$rlGate\OnlyUntracked.java" -Force

# A local harness (harnessTracked:false) keeps AGENTS.md / scripts / .harness
# untracked on purpose. Strict mode must ignore those, or the switch is always red.
Step 'stage 4 -StrictWorktree ignores harness-owned untracked paths'
$localProj = Join-Path $TestRoot 'strict-local'
New-Item -ItemType Directory -Force -Path $localProj | Out-Null
Copy-Item "$pkg\assets\scripts" "$localProj\scripts" -Recurse
git -C $localProj init -q
git -C $localProj config user.email t@t.t
git -C $localProj config user.name t
Set-Content -LiteralPath "$localProj\README.md" -Value '# demo' -Encoding ASCII
git -C $localProj add README.md
git -C $localProj commit -q -m base
# This fixture models harnessTracked:false: the harness keeps its own files out
# of git, so scripts/ is a harness path and must not trip strict mode.
$reqPath = "$localProj\scripts\harness-required.json"
$reqText = [System.IO.File]::ReadAllText($reqPath, [System.Text.Encoding]::UTF8)
$reqText = $reqText -replace '"harnessTracked"\s*:\s*true', '"harnessTracked": false'
[System.IO.File]::WriteAllText($reqPath, $reqText, (New-Object System.Text.UTF8Encoding($false)))
Set-Content -LiteralPath "$localProj\AGENTS.md" -Value '# demo' -Encoding ASCII
New-Item -ItemType Directory -Force -Path "$localProj\.harness\metrics" | Out-Null
Add-Content -LiteralPath "$localProj\.harness\metrics\gate.jsonl" -Value '{"event":"scan","ts":"2026-01-01T00:00:00Z","blocked":0,"files":1,"hunks":1}' -Encoding UTF8
# Non-ASCII paths must stay plain: git's quoted form starts with a quote and
# breaks the harness-path filter.
New-Item -ItemType Directory -Force -Path "$localProj\.harness\changes\中文特性" | Out-Null
[System.IO.File]::WriteAllText("$localProj\.harness\changes\中文特性\summary.md", "# demo`n", (New-Object System.Text.UTF8Encoding($false)))
$s4l = Invoke-Harness "$localProj\scripts\stage-gate.ps1" @{ Root = $localProj; Stage = '4'; StrictWorktree = $true } | Out-String -Width 4096
if (($s4l -notmatch '\[FAIL\]\s+red-lines') -and ($s4l -notmatch 'AGENTS\.md')) {
    Write-Host 'ok: harness-owned untracked paths do not trip -StrictWorktree'
} else { Write-Host 'BAD: harness-owned paths made -StrictWorktree red' -ForegroundColor Red; $fail++ }
Set-Content -LiteralPath "$localProj\Business.java" -Value 'public class Business { }' -Encoding ASCII
$s4lb = Invoke-Harness "$localProj\scripts\stage-gate.ps1" @{ Root = $localProj; Stage = '4'; StrictWorktree = $true } | Out-String -Width 4096
if (($s4lb -match '\[FAIL\]\s+red-lines') -and ($s4lb -match 'Business\.java') -and ($s4lb -notmatch 'AGENTS\.md')) {
    Write-Host 'ok: only the untracked business file is named'
} else { Write-Host 'BAD: strict mode named harness files or missed the business file' -ForegroundColor Red; $fail++ }

Step 'stage 4 downgrades a missing scan record when nothing is uncommitted'
Rename-Item -LiteralPath "$rlGate\.harness\metrics\gate.jsonl" -NewName 'gate.jsonl.bak'
$s4b = Invoke-Harness "$rlGate\scripts\stage-gate.ps1" @{ Root = $rlGate; Stage = '4' } | Out-String
Expect 'stage 4 opens with a WARN when no record exists' $LASTEXITCODE 0
if (($s4b -match 'no scan record yet') -and ($s4b -match '\[WARN\]')) {
    Write-Host 'ok: a missing record is a WARN, not a hard stop'
} else { Write-Host 'BAD: missing scan record was not downgraded to WARN' -ForegroundColor Red; $fail++ }
Rename-Item -LiteralPath "$rlGate\.harness\metrics\gate.jsonl.bak" -NewName 'gate.jsonl'

# A summary commit needs the marker once the switch is on.
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\taskgate" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\taskgate\summary.md" -Value $s -Encoding UTF8
git -C $proj add .harness/changes/taskgate/summary.md
$savedEap5 = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$tgOut = git -C $proj commit -m 'docs: task summary without a marker' 2>&1 | Out-String
$tgCode = $LASTEXITCODE
$ErrorActionPreference = $savedEap5
Expect 'a summary commit without a marker is refused' $tgCode 1
if ($tgOut -match 'harness-start') { Write-Host 'ok: the task-start failure names harness-start' }
else { Write-Host 'BAD: the task-start failure does not name harness-start' -ForegroundColor Red; $fail++ }

# A marker for a different feature does not satisfy the check.
$startMarker = "$proj\.git\harness-task-started"
$nowIso = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
[System.IO.File]::WriteAllLines($startMarker, @('feature=demo', ('at=' + $nowIso), 'flow=L2'), (New-Object System.Text.UTF8Encoding($false)))
Start-Sleep -Seconds 2
git -C $proj commit -q -m 'docs: task summary with the wrong marker'
Expect 'a marker for another feature is refused' $LASTEXITCODE 1

# The right marker (and a timestamp later than HEAD) lets the summary land.
$nowIso = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
[System.IO.File]::WriteAllLines($startMarker, @('feature=taskgate', ('at=' + $nowIso), 'flow=L2'), (New-Object System.Text.UTF8Encoding($false)))
git -C $proj commit -q -m 'docs: task summary with its marker'
Expect 'the summary commits once its marker exists' $LASTEXITCODE 0

# An unstaged false must not switch the check off: the index still says true.
$reqText = Get-Content -LiteralPath $reqPath -Raw -Encoding UTF8
$reqText = $reqText -replace '"requireTaskStart"\s*:\s*true', '"requireTaskStart": false'
Set-Content -LiteralPath $reqPath -Value $reqText -Encoding UTF8
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\bypass" | Out-Null
Set-Content -LiteralPath "$proj\.harness\changes\bypass\summary.md" -Value $s -Encoding UTF8
git -C $proj add .harness/changes/bypass/summary.md
$savedEap6 = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$bypassOut = git -C $proj commit -m 'docs: bypass attempt' 2>&1 | Out-String
$bypassCode = $LASTEXITCODE
$ErrorActionPreference = $savedEap6
Expect 'an unstaged requireTaskStart=false cannot bypass the gate' $bypassCode 1
if ($bypassOut -match 'differs from the index|harness-start') { Write-Host 'ok: the bypass attempt was refused by the worktree/index boundary' }
else { Write-Host 'BAD: the bypass attempt failed for an unexpected reason' -ForegroundColor Red; $fail++ }
git -C $proj reset -q HEAD -- .harness/changes/bypass
git -C $proj checkout -q -- scripts/harness-required.json
Remove-Item -LiteralPath "$proj\.harness\changes\bypass" -Recurse -Force -ErrorAction SilentlyContinue

# Deleting the tracked gate script is refused.
git -C $proj reset --hard HEAD -q
git -C $proj rm -q scripts/check-task-start.ps1
git -C $proj commit -q -m 'chore: drop the task gate script'
Expect 'deleting check-task-start.ps1 is refused' $LASTEXITCODE 1
git -C $proj reset --hard HEAD -q

if ($Profile) {
    if ($script:stepName) {
        $script:stepTimes.Add([pscustomobject]@{ Step = $script:stepName; Seconds = [math]::Round($script:stepTimer.Elapsed.TotalSeconds, 2) })
        $script:stepName = ''
    }
    Write-Host ""
    Write-Host 'profile: top 10 slowest steps' -ForegroundColor Cyan
    $script:stepTimes | Sort-Object Seconds -Descending | Select-Object -First 10 | ForEach-Object {
        Write-Host ("  {0,-58} {1,8:N2}s" -f $_.Step, $_.Seconds)
    }
}

Write-Host ""
if ($fail -eq 0) { Write-Host 'GATE-AUTO OK' -ForegroundColor Green; exit 0 }
Write-Host "GATE-AUTO FAILURES: $fail" -ForegroundColor Red
exit 1
