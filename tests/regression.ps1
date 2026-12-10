param([string]$TestRoot = '')
$ErrorActionPreference = 'Stop'
if (-not $TestRoot) {
    $TestRoot = Join-Path $env:TEMP ('hb-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '\regression')
}
$pkg  = Split-Path -Parent $PSScriptRoot
$proj = Join-Path $TestRoot 'proj2'
$fail = 0
. (Join-Path $PSScriptRoot 'test-lib.ps1')

function Step([string]$Name) { Write-Host ""; Write-Host "=== $Name ===" -ForegroundColor Cyan }

if (Test-Path -LiteralPath $TestRoot) { Remove-Item -LiteralPath $TestRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $TestRoot | Out-Null
New-Item -ItemType Directory -Force -Path "$proj\.harness\changes\demo" | Out-Null
Copy-Item "$pkg\assets\scripts" "$proj\scripts" -Recurse

# --- AGENTS.md: stages 3/5/7/8 execute the declared commands for real, and a
# missing row is BLOCKED (only a placeholder row is SKIP), so the fixture must
# declare a measured command for both purposes.
$agents = @'
# demo project

## 必跑命令

| 用途 | 命令 |
| --- | --- |
| 编译 / 类型检查 | exit 0 |
| 跑全部测试 | exit 0 |
'@
Set-Content -LiteralPath "$proj\AGENTS.md" -Value $agents -Encoding UTF8

# --- git repo so the hook checks have something real to inspect
Step 'git init + install hooks'
git -C $proj init -q
git -C $proj config user.email t@t.t
git -C $proj config user.name t
& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\install-git-hooks.ps1" -Root $proj | Out-Null
foreach ($h in @('pre-commit','post-commit','pre-merge-commit')) {
    if (Test-Path "$proj\.git\hooks\$h") { Write-Host "hook ok: $h" } else { Write-Host "HOOK MISSING: $h" -ForegroundColor Red; $script:fail++ }
}

# --- the shipped template must not carry a stray garbage line. Read it as
# UTF-8 (the file has Chinese text) and assert the junk string is gone, so a
# bad edit cannot ride into a release again.
Step 'coding-skill template carries no stray garbage line'
$codingSkill = [System.IO.File]::ReadAllText("$pkg\assets\.harness\skills\main-dev\coding-skill\SKILL.md", [System.Text.Encoding]::UTF8)
if ($codingSkill.Contains('lk;l')) { Write-Host "CODING-SKILL TEMPLATE CONTAINS A STRAY 'lk;l' LINE" -ForegroundColor Red; $script:fail++ }

# --- a passing scan event is what stage 4/7 read (no full scan is run)
New-Item -ItemType Directory -Force -Path "$proj\.harness\metrics" | Out-Null
$ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
Add-Content -LiteralPath "$proj\.harness\metrics\gate.jsonl" -Value ('{"event":"scan","ts":"' + $ts + '","blocked":0,"files":1,"hunks":1}') -Encoding UTF8

# --- fill the real template exactly as an agent would
Step 'fill summary from template'
$tpl = Get-Content "$pkg\assets\.harness\changes\_template\summary.md" -Raw -Encoding UTF8
$tpl = $tpl -replace 'YYYY-MM-DD', (Get-Date -Format 'yyyy-MM-dd')
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])impl_corrections:[^\r\n]*', 'impl_corrections: 0'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])corrections:[^\r\n]*', 'corrections: 1'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: request-analysis, coding-skill'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])load_skip_reason:[^\r\n]*', 'load_skip_reason: n/a'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: demo'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])flow:[^\r\n]*', 'flow: L2'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])lesson_id:[^\r\n]*', 'lesson_id: demo-lesson'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])sql_review:[^\r\n]*', 'sql_review: no SQL change'
# A3+ needs a conclusion: fill the shortfall section (none markers are legal)
$tpl = $tpl -replace '(?m)^- 本次暴露的短板：[^\r\n]*', '- 本次暴露的短板：无'
$tpl = $tpl -replace '(?m)^- 已补的能力：[^\r\n]*', '- 已补的能力：无'
# The review ledger is strict on a fresh install: fill the reviewer, the six
# dimensions and replace the placeholder row with the no-issue row.
$tpl = $tpl -replace '(?m)^- 评审人：[^\r\n]*', '- 评审人：expert-reviewer'
$tpl = $tpl -replace '(?m)^- 六维结论：[^\r\n]*', '- 六维结论：结构 通过 / 红线 通过 / 性能 通过 / 安全 通过 / 一致性 通过 / 可测性 通过'
$tpl = $tpl -replace '(?m)^\| `<P0/P1/P2>` \|.*$', '| - | - | 不适用 | - | 本次评审未发现问题 | 六维结论见上 | - |'
# initial checks the three content sections: a filled field block alone is not
# an analysis, so the fixture must fill them like a real one would.
$tpl = $tpl -replace '(?m)^\| F1 \|.*$', '| F1 | demo feature | returns 200 | no retries |'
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
# Terminal state and cross-repo pointer are close-out fields; filling them like a
# real summary keeps the final gate honest while the deployment table stays empty.
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])delivery_status:[^\r\n]*', 'delivery_status: 已提交未部署'
$tpl = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])linked_records:[^\r\n]*', 'linked_records: -'
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $tpl -Encoding UTF8

Step 'check-summary initial / final'
# CLI parity: the first run keeps a real -File call, and the in-process run of
# the same input must agree on the exit code.
$initialOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\check-summary.ps1" -Root $proj -Feature demo -Stage initial 2>&1 | Out-String -Width 4096)
Write-Host $initialOut
if ($LASTEXITCODE -ne 0) { Write-Host "INITIAL FAILED" -ForegroundColor Red; $script:fail++ }
$cliInitialCode = $LASTEXITCODE
# The attribution pointer used to be written silently; the operator must see
# that the file exists and where it lives.
if ($initialOut -notmatch 'current task pointer') { Write-Host "POINTER WRITE WAS NOT REPORTED" -ForegroundColor Red; $script:fail++ }
$ptrFile = Join-Path $proj '.git\harness-current-task'
$ptrText = ''
if (Test-Path -LiteralPath $ptrFile) { $ptrText = ([System.IO.File]::ReadAllText($ptrFile, [System.Text.Encoding]::UTF8)).Trim() }
if ($ptrText -ne 'demo') { Write-Host "CURRENT TASK POINTER MISSING OR WRONG" -ForegroundColor Red; $script:fail++ }
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'initial' } | Out-Null
if ($LASTEXITCODE -ne $cliInitialCode) { Write-Host "IN-PROCESS INITIAL DISAGREES WITH -File" -ForegroundColor Red; $script:fail++ }
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "FINAL FAILED" -ForegroundColor Red; $script:fail++ }

Step 'check-summary skill existence and core coverage'
# loaded_skills can only be verified for existence: the summary cannot prove a
# call happened. A typo or a removed skill is named; a missing core skill is
# named at final unless load_skip_reason records why. Both are WARN for now.
$sp = Join-Path $TestRoot 'skill-warn-proj'
New-Item -ItemType Directory -Force -Path "$sp\.harness\changes\demo" | Out-Null
Copy-Item "$pkg\assets\scripts" "$sp\scripts" -Recurse
foreach ($s in @('request-analysis', 'coding-skill', 'expert-reviewer')) {
    New-Item -ItemType Directory -Force -Path "$sp\.harness\skills\main-dev\$s" | Out-Null
    Set-Content -LiteralPath "$sp\.harness\skills\main-dev\$s\SKILL.md" -Value ('---' + "`n" + 'name: ' + $s + "`n" + '---') -Encoding ASCII
}
# Sort prefixes are common (14-sql-review). The check must use the frontmatter
# name, not the folder name, or every prefixed skill becomes a false WARN.
New-Item -ItemType Directory -Force -Path "$sp\.harness\skills\biz-dev\03-redis-cache" | Out-Null
Set-Content -LiteralPath "$sp\.harness\skills\biz-dev\03-redis-cache\SKILL.md" -Value ('---' + "`n" + 'name: redis-cache' + "`n" + '---') -Encoding ASCII
$finalText = [System.IO.File]::ReadAllText("$proj\.harness\changes\demo\summary.md", [System.Text.Encoding]::UTF8)
$warnText = $finalText -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: request-analysis, ghost-skill, redis-cache'
$warnText = $warnText -replace '(?m)(?<![A-Za-z0-9_\-])load_skip_reason:[^\r\n]*', 'load_skip_reason: n/a'
[System.IO.File]::WriteAllText("$sp\.harness\changes\demo\summary.md", $warnText, (New-Object System.Text.UTF8Encoding($false)))
$warnOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\check-summary.ps1" -Root $sp -Feature demo -Stage final 2>&1 | Out-String -Width 4096)
if ($warnOut -notmatch '\[WARN\] loaded_skills names a skill that is not installed: ghost-skill') { Write-Host 'UNKNOWN SKILL WAS NOT NAMED' -ForegroundColor Red; $script:fail++ }
if ($warnOut -match 'not installed: redis-cache') { Write-Host 'PREFIXED SKILL WAS FALSELY FLAGGED' -ForegroundColor Red; $script:fail++ }
if ($warnOut -notmatch '\[WARN\] core skills not listed in loaded_skills:.*expert-reviewer') { Write-Host 'MISSING CORE SKILL WAS NOT NAMED' -ForegroundColor Red; $script:fail++ }
if ($LASTEXITCODE -ne 0) { Write-Host 'SKILL WARNINGS FAILED THE GATE' -ForegroundColor Red; $script:fail++ }
$reasonText = $warnText -replace '(?m)(?<![A-Za-z0-9_\-])load_skip_reason:[^\r\n]*', 'load_skip_reason: reviewer delegated to the reviewer sub-agent later'
[System.IO.File]::WriteAllText("$sp\.harness\changes\demo\summary.md", $reasonText, (New-Object System.Text.UTF8Encoding($false)))
$reasonOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\check-summary.ps1" -Root $sp -Feature demo -Stage final 2>&1 | Out-String -Width 4096)
if ($reasonOut -notmatch '\[WARN\] core skills skipped:.*expert-reviewer.*reason:') { Write-Host 'LOAD_SKIP_REASON WAS NOT REPORTED' -ForegroundColor Red; $script:fail++ }
if ($LASTEXITCODE -ne 0) { Write-Host 'SKIP REASON FAILED THE GATE' -ForegroundColor Red; $script:fail++ }

Step 'record-skill evidence chain'
# A declared skill with no call record is a WARN only once the log exists; with
# matching records the WARN disappears. record-skill writes append-only JSONL.
$recOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\record-skill.ps1" -Root $sp -Skill request-analysis -Feature demo 2>&1 | Out-String -Width 4096)
if ($LASTEXITCODE -ne 0 -or $recOut -notmatch 'skill call recorded') { Write-Host 'RECORD-SKILL FAILED TO WRITE' -ForegroundColor Red; $script:fail++ }
$logFile = Join-Path $sp '.harness\metrics\skill-calls.jsonl'
if (-not (Test-Path -LiteralPath $logFile)) { Write-Host 'SKILL CALL LOG MISSING' -ForegroundColor Red; $script:fail++ }
$claimOnly = $reasonText -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: coding-skill'
[System.IO.File]::WriteAllText("$sp\.harness\changes\demo\summary.md", $claimOnly, (New-Object System.Text.UTF8Encoding($false)))
$evOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\check-summary.ps1" -Root $sp -Feature demo -Stage final 2>&1 | Out-String -Width 4096)
if ($evOut -notmatch '\[WARN\] loaded_skills has no record-skill call record: coding-skill') { Write-Host 'UNRECORDED SKILL CLAIM NOT FLAGGED' -ForegroundColor Red; $script:fail++ }
if ($LASTEXITCODE -ne 0) { Write-Host 'EVIDENCE WARN FAILED THE GATE' -ForegroundColor Red; $script:fail++ }
& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\record-skill.ps1" -Root $sp -Skill coding-skill -Feature demo | Out-Null
$evOk = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$sp\scripts\check-summary.ps1" -Root $sp -Feature demo -Stage final 2>&1 | Out-String -Width 4096)
if ($evOk -match 'no record-skill call record: coding-skill') { Write-Host 'RECORDED SKILL STILL FLAGGED' -ForegroundColor Red; $script:fail++ }

Step 'delivery_status: close-out terminal state'
# The record used to demand a deployment row from every task, so L2 either left
# the table blank (invisible) or invented a deployment. delivery_status is the
# machine-readable answer: only "deployed" promises a real row.
$dsDir = Join-Path $proj '.harness\changes\ds-probe'
New-Item -ItemType Directory -Force -Path $dsDir | Out-Null
$dsPath = Join-Path $dsDir 'summary.md'
# missing field
$noDs = ($tpl -replace '(?m)^.*delivery_status:[^\r\n]*\r?\n', '')
[System.IO.File]::WriteAllText($dsPath, $noDs, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "FINAL ACCEPTED A SUMMARY WITHOUT delivery_status" -ForegroundColor Red; $script:fail++ }
# placeholder value
[System.IO.File]::WriteAllText($dsPath, ($tpl -replace '(?m)(?<![A-Za-z0-9_\-])delivery_status:[^\r\n]*', 'delivery_status: <已部署|不适用>'), (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "FINAL ACCEPTED A PLACEHOLDER delivery_status" -ForegroundColor Red; $script:fail++ }
# deployed + empty deployment table -> FAIL
[System.IO.File]::WriteAllText($dsPath, ($tpl -replace '(?m)(?<![A-Za-z0-9_\-])delivery_status:[^\r\n]*', 'delivery_status: 已部署'), (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "FINAL ACCEPTED deployed WITH AN EMPTY DEPLOYMENT TABLE" -ForegroundColor Red; $script:fail++ }
# committed-not-deployed + empty deployment table -> PASS
[System.IO.File]::WriteAllText($dsPath, ($tpl -replace '(?m)(?<![A-Za-z0-9_\-])delivery_status:[^\r\n]*', 'delivery_status: 已提交未部署'), (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "FINAL REJECTED committed-not-deployed WITH AN EMPTY DEPLOYMENT TABLE" -ForegroundColor Red; $script:fail++ }
# linked_records is optional for single-repo tasks: an old summary without the
# field must still close. A placeholder is not acceptable.
$noLink = ($tpl -replace '(?m)^.*linked_records:[^\r\n]*\r?\n', '')
[System.IO.File]::WriteAllText($dsPath, $noLink, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "FINAL REJECTED A SUMMARY WITHOUT linked_records" -ForegroundColor Red; $script:fail++ }
$badLink = ($tpl -replace '(?m)(?<![A-Za-z0-9_\-])linked_records:[^\r\n]*', 'linked_records: <repo:path>')
[System.IO.File]::WriteAllText($dsPath, $badLink, (New-Object System.Text.UTF8Encoding($true)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = $dsPath; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "FINAL ACCEPTED A PLACEHOLDER linked_records" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath $dsDir -Recurse -Force

Step 'initial validates content, not the close-out counts'
# The failure this guards: every field filled, the three content sections still
# templates. That summary used to pass and let coding start with no acceptance
# criteria at all.
$badDir = Join-Path $proj '.harness\changes\bad-content'
New-Item -ItemType Directory -Force -Path $badDir | Out-Null
$bad = Get-Content "$pkg\assets\.harness\changes\_template\summary.md" -Raw -Encoding UTF8
$bad = $bad -replace 'YYYY-MM-DD', (Get-Date -Format 'yyyy-MM-dd')
$bad = $bad -replace '(?m)(?<![A-Za-z0-9_\-])loaded_skills:[^\r\n]*', 'loaded_skills: request-analysis'
$bad = $bad -replace '(?m)(?<![A-Za-z0-9_\-])touched_modules:[^\r\n]*', 'touched_modules: demo'
$bad = $bad -replace '(?m)(?<![A-Za-z0-9_\-])flow:[^\r\n]*', 'flow: L2'
Set-Content -LiteralPath (Join-Path $badDir 'summary.md') -Value $bad -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $badDir 'summary.md'); Stage = 'initial' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "INITIAL ACCEPTED A SUMMARY WITH PLACEHOLDER CONTENT" -ForegroundColor Red; $script:fail++ }

# Corrections are only knowable at close-out, so their absence must not block
# the initial stage (it did before, which forced a fake "corrections: 0").
$noCounts = $tpl -replace '(?m)(?<![A-Za-z0-9_\-])corrections:[^\r\n]*', '' -replace '(?m)(?<![A-Za-z0-9_\-])impl_corrections:[^\r\n]*', ''
$countDir = Join-Path $proj '.harness\changes\no-counts'
New-Item -ItemType Directory -Force -Path $countDir | Out-Null
Set-Content -LiteralPath (Join-Path $countDir 'summary.md') -Value $noCounts -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $countDir 'summary.md'); Stage = 'initial' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "INITIAL REJECTED A SUMMARY WITHOUT CLOSE-OUT COUNTS" -ForegroundColor Red; $script:fail++ }
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $countDir 'summary.md'); Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "FINAL ACCEPTED A SUMMARY WITHOUT CLOSE-OUT COUNTS" -ForegroundColor Red; $script:fail++ }

# Legacy exemption: a record can skip the close-out fields only when it declares
# `legacy: yes` AND predates summaryLegacy.before. The date bound is what keeps
# it from becoming a bypass switch for new work.
$legacyCfg = Join-Path $proj 'scripts\harness-required.json'
$legacyCfgBackup = [System.IO.File]::ReadAllText($legacyCfg, [System.Text.Encoding]::UTF8)
$legacyText = "<!-- 2026-01-01 -->`n" + $noCounts + "`n- legacy: yes`n"
$legacyDir = Join-Path $proj '.harness\changes\legacy-probe'
New-Item -ItemType Directory -Force -Path $legacyDir | Out-Null
Set-Content -LiteralPath (Join-Path $legacyDir 'summary.md') -Value $legacyText -Encoding UTF8
# Cutoff off (empty) -> the declaration must not help.
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $legacyDir 'summary.md'); Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host 'LEGACY ACCEPTED A RECORD WITH THE CUTOFF DISABLED' -ForegroundColor Red; $script:fail++ }
$legacyCfgNew = $legacyCfgBackup -replace '"before"\s*:\s*""', '"before": "2026-06-01"'
[System.IO.File]::WriteAllText($legacyCfg, $legacyCfgNew, (New-Object System.Text.UTF8Encoding($false)))
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $legacyDir 'summary.md'); Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host 'LEGACY DID NOT EXEMPT A DATED OLD RECORD' -ForegroundColor Red; $script:fail++ }
# A NEW record with the same flag stays subject to the full check.
$legacyNew = ($legacyText -replace '2026-01-01', (Get-Date -Format 'yyyy-MM-dd'))
Set-Content -LiteralPath (Join-Path $legacyDir 'summary.md') -Value $legacyNew -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $legacyDir 'summary.md'); Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host 'LEGACY EXEMPTED A NEW RECORD (bypass switch)' -ForegroundColor Red; $script:fail++ }
[System.IO.File]::WriteAllText($legacyCfg, $legacyCfgBackup, (New-Object System.Text.UTF8Encoding($false)))
Remove-Item -LiteralPath $legacyDir -Recurse -Force

# A read-only investigation (flow L1 + record_kind) has no change to describe:
# the change-oriented sections may stay empty. Without the marker the same shape
# must fail, otherwise every task could take this exit.
$invDir = Join-Path $proj '.harness\changes\inv-probe'
New-Item -ItemType Directory -Force -Path $invDir | Out-Null
$invText = @(
    '# inv-probe',
    '',
    '- loaded_skills: request-analysis',
    '- touched_modules: none',
    '- flow: L1',
    '- record_kind: investigation',
    '- delivery_status: 不适用'
) -join "`r`n"
Set-Content -LiteralPath (Join-Path $invDir 'summary.md') -Value $invText -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'inv-probe'; Stage = 'initial' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "INVESTIGATION RECORD REJECTED AT INITIAL" -ForegroundColor Red; $script:fail++ }
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '2'; Feature = 'inv-probe' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "INVESTIGATION RECORD REJECTED AT STAGE 2" -ForegroundColor Red; $script:fail++ }
$plainInv = ($invText -replace '(?m)^.*record_kind:[^\r\n]*\r?\n', '')
Set-Content -LiteralPath (Join-Path $invDir 'summary.md') -Value $plainInv -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'inv-probe'; Stage = 'initial' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "NON-INVESTIGATION SUMMARY SKIPPED THE CONTENT CHECKS" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath $invDir -Recurse -Force

# These two fixtures are probes, not tasks: leaving them in .harness/changes
# would add demo-lesson to the lesson counter and break stage 10 below.
Remove-Item -LiteralPath $badDir, $countDir -Recurse -Force

Step 'stage-gate -All'
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; All = $true; Feature = 'demo' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "STAGE GATE FAILED" -ForegroundColor Red; $script:fail++ }
# Stage 10 refreshes the tracked indexes before the lesson gate. No manual
# metrics run happens before this point, so their presence proves the refresh.
$lessonsIdx = Join-Path $proj '.harness\lessons.md'
$reviewsIdx = Join-Path $proj '.harness\reviews.md'
if (-not (Test-Path -LiteralPath $lessonsIdx)) {
    Write-Host "STAGE 10 DID NOT REFRESH lessons.md" -ForegroundColor Red; $script:fail++
} elseif (([System.IO.File]::ReadAllText($lessonsIdx, [System.Text.Encoding]::UTF8)) -notmatch 'demo-lesson') {
    Write-Host "STAGE 10 lessons.md DOES NOT LIST THE TASK LESSON" -ForegroundColor Red; $script:fail++
}
if (-not (Test-Path -LiteralPath $reviewsIdx)) { Write-Host "STAGE 10 DID NOT REFRESH reviews.md" -ForegroundColor Red; $script:fail++ }

Step 'metrics -Days 14 -Compare'
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Compare = $true } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "METRICS FAILED" -ForegroundColor Red; $script:fail++ }

Step 'assoc_skip events are counted and the ignored case is called out'
# The pre-commit hook writes assoc_skip when a source commit cannot be tied to a
# record. Two reasons look identical in a raw log but mean opposite things:
# "not-committed" is the legal first adoption, "ignored" means the gate is off.
$gateLog = "$proj\.harness\metrics\gate.jsonl"
# Local time, no "Z": a UTC suffix shifts the date forward by the offset and the
# event falls outside today's exclusive window.
$tsNow = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$evt = @(
    ('{"event":"assoc_skip","ts":"' + $tsNow + '","reason":"ignored"}'),
    ('{"event":"assoc_skip","ts":"' + $tsNow + '","reason":"not-committed"}')
) -join "`r`n"
[System.IO.File]::AppendAllText($gateLog, $evt + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
$mj = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Json = $true } | Out-String
$jj = $mj | ConvertFrom-Json
if ($jj.attributionSkipped -ne 2) { Write-Host "ASSOC SKIP NOT COUNTED: $($jj.attributionSkipped)" -ForegroundColor Red; $script:fail++ }
if ($jj.attributionSkippedIgnored -ne 1) { Write-Host "IGNORED SUBTYPE NOT COUNTED: $($jj.attributionSkippedIgnored)" -ForegroundColor Red; $script:fail++ }
$mt = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14 } | Out-String
if ($mt -notmatch 'attribution skipped: 2 \(ignored \.harness: 1\)') { Write-Host "ATTRIBUTION LINE MISSING" -ForegroundColor Red; $script:fail++ }
if ($mt -notmatch 'ignored: the gate is off by accident') { Write-Host "IGNORED VERDICT MISSING" -ForegroundColor Red; $script:fail++ }

Step '_small.md L1 row is counted and lessons.md is generated'
$smallDate = Get-Date -Format 'yyyy-MM-dd'
$small = @(
    '| 日期 | 特性 | 档位 | 加载技能 | 纠正 | 实现纠正 | 教训 | 触及模块 | 说明 |',
    '| --- | --- | --- | --- | --- | --- | --- | --- | --- |',
    ('| {0} | small-demo | L1 | none | 1 | 0 | small-lesson -- 小改 | demo | 小改 |' -f $smallDate)
) -join "`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value $small -Encoding UTF8
$m = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Json = $true } | Out-String
$j = $m | ConvertFrom-Json
if ($j.tasks -ne 2) { Write-Host "SMALL RECORD NOT COUNTED: tasks=$($j.tasks)" -ForegroundColor Red; $script:fail++ }
if (-not $j.lessons.'small-lesson') { Write-Host "SMALL LESSON NOT COUNTED" -ForegroundColor Red; $script:fail++ }
$idx = Get-Content "$proj\.harness\lessons.md" -Raw -Encoding UTF8
if ($idx -notmatch 'small-lesson') { Write-Host "LESSONS INDEX MISSING small-lesson" -ForegroundColor Red; $script:fail++ }

Step 'metrics lists shortfalls and skips none markers'
# A3+ used to be write-only: stage 6 checked that the section exists, but no
# report ever surfaced its content, so a real gap disappeared when the task closed.
$sfTaskDir = Join-Path $proj '.harness\changes\shortfall-demo'
New-Item -ItemType Directory -Force -Path $sfTaskDir | Out-Null
$sfSum = $tpl -replace '(?m)^- 本次暴露的短板：[^\r\n]*', '- 本次暴露的短板：方案对比清单缺失'
Set-Content -LiteralPath (Join-Path $sfTaskDir 'summary.md') -Value $sfSum -Encoding UTF8
$sfJson = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Json = $true } | Out-String
$sj = $sfJson | ConvertFrom-Json
if (@($sj.shortfalls).Count -ne 1) { Write-Host "SHORTFALL COUNT IS NOT 1: $(@($sj.shortfalls).Count)" -ForegroundColor Red; $script:fail++ }
if (@($sj.shortfalls).Count -ge 1 -and $sj.shortfalls[0].feature -ne 'shortfall-demo') { Write-Host "SHORTFALL ATTRIBUTED TO THE WRONG TASK" -ForegroundColor Red; $script:fail++ }
$sfText = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14 } | Out-String -Width 4096
if ($sfText -notmatch 'shortfalls recorded \(gap found') { Write-Host "SHORTFALL HEADER MISSING" -ForegroundColor Red; $script:fail++ }
if ($sfText -notmatch 'shortfall-demo') { Write-Host "SHORTFALL NOT NAMED IN THE REPORT" -ForegroundColor Red; $script:fail++ }
# The filled demo summary writes none for both lines; listing it would turn
# every ordinary task into a finding.
if ($sfText -match '本次暴露的短板：无') { Write-Host "NONE MARKER LISTED AS A SHORTFALL" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath $sfTaskDir -Recurse -Force

Step '_small.md malformed rows are reported, not silently dropped'
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value @(
    '| | broken | L1 | none | 1 | 0 | bad | demo | short |',
    '| 2026-11-05 | short | L1 | none | 1 | 0 |'
) -Encoding UTF8
$m2 = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Json = $true } | Out-String
$j2 = $m2 | ConvertFrom-Json
if ($j2.smallRecordErrors -lt 1) { Write-Host "MALFORMED SMALL ROWS NOT REPORTED" -ForegroundColor Red; $script:fail++ }
if ($j2.tasks -ne 2) { Write-Host "MALFORMED SMALL ROWS CHANGED task count: $($j2.tasks)" -ForegroundColor Red; $script:fail++ }
if (($j2.verdict -join "`n") -notmatch 'malformed') { Write-Host "MALFORMED SMALL ROWS NOT IN VERDICT" -ForegroundColor Red; $script:fail++ }

Step 'review ledger: severity, fingerprint and close-out rules'
# The review table is the machine-readable half of stage 6. Each probe rewrites
# the no-issue row of the filled template, so the rest of the summary stays valid.
$reviewDir = Join-Path $proj '.harness\changes\review-probe'
function Set-ReviewProbe {
    param([string]$Rows)
    New-Item -ItemType Directory -Force -Path $reviewDir | Out-Null
    $t = $tpl -replace '(?m)^\| - \| - \| 不适用 \|.*$', $Rows
    Set-Content -LiteralPath (Join-Path $reviewDir 'summary.md') -Value $t -Encoding UTF8
}
function Invoke-ReviewProbe {
    param([string]$ProbeStage)
    Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $reviewDir 'summary.md'); Stage = $ProbeStage } | Out-Null
    return $LASTEXITCODE
}

$okP1 = '| P1 | 本次 | 已修 | demo-review | demo issue | demo.java:1 | fixed |'
Set-ReviewProbe $okP1
if ((Invoke-ReviewProbe 'review') -ne 0) { Write-Host "REVIEW REJECTED A VALID P1 ROW" -ForegroundColor Red; $script:fail++ }
if ((Invoke-ReviewProbe 'final') -ne 0) { Write-Host "FINAL REJECTED A CLOSED P1 ROW" -ForegroundColor Red; $script:fail++ }

# P0 without a fingerprint is not actionable.
Set-ReviewProbe '| P0 | 本次 | 已修 | - | p0 without fingerprint | demo.java:2 | fixed |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "P0 WITHOUT A FINGERPRINT ACCEPTED" -ForegroundColor Red; $script:fail++ }

# 未修 is legal at review time, illegal at close-out.
Set-ReviewProbe '| P0 | 本次 | 未修 | demo-p0 | p0 open | demo.java:3 | pending |'
if ((Invoke-ReviewProbe 'review') -ne 0) { Write-Host "REVIEW REJECTED A NOT-YET-FIXED ROW" -ForegroundColor Red; $script:fail++ }
if ((Invoke-ReviewProbe 'final') -eq 0) { Write-Host "FINAL ACCEPTED A P0 THAT IS STILL OPEN" -ForegroundColor Red; $script:fail++ }

# A P0 cannot be deferred.
Set-ReviewProbe '| P0 | 本次 | 转待办 | demo-p0 | p0 deferred | demo.java:3 | later |'
if ((Invoke-ReviewProbe 'final') -eq 0) { Write-Host "FINAL ACCEPTED A DEFERRED P0" -ForegroundColor Red; $script:fail++ }

# Stage 6 must not launder a P0: accepted / deferred are close-out states, and
# at review time the only legal P0 states are open and fixed.
Set-ReviewProbe '| P0 | 本次 | 接受 | demo-p0 | p0 accepted | demo.java:3 | accepted |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "REVIEW ACCEPTED A P0 AS ACCEPTED" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| P0 | 本次 | 转待办 | demo-p0 | p0 deferred | demo.java:3 | later |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "REVIEW ACCEPTED A DEFERRED P0" -ForegroundColor Red; $script:fail++ }

# Stage 7 is the last gate before the merge, so an open P0 must block there.
# A fixed P0 passes, and a P1 may still be deferred with a disposition.
Set-ReviewProbe '| P0 | 本次 | 未修 | demo-p0 | p0 open | demo.java:3 | pending |'
if ((Invoke-ReviewProbe 'merge') -eq 0) { Write-Host "MERGE ACCEPTED AN OPEN P0" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| P0 | 本次 | 已修 | demo-p0 | p0 fixed | demo.java:3 | fixed |'
if ((Invoke-ReviewProbe 'merge') -ne 0) { Write-Host "MERGE REJECTED A FIXED P0" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| P1 | 本次 | 转待办 | demo-p1 | p1 deferred | demo.java:4 | moved to backlog |'
if ((Invoke-ReviewProbe 'merge') -ne 0) { Write-Host "MERGE REJECTED A DEFERRED P1" -ForegroundColor Red; $script:fail++ }

# P1 may be deferred, but only with a disposition.
Set-ReviewProbe '| P1 | 本次 | 转待办 | demo-p1 | p1 deferred | demo.java:4 |  |'
if ((Invoke-ReviewProbe 'final') -eq 0) { Write-Host "DEFERRED P1 WITHOUT A DISPOSITION ACCEPTED" -ForegroundColor Red; $script:fail++ }

# Unknown severity and a wrong column count are format errors, strict or not.
Set-ReviewProbe '| P9 | 本次 | 已修 | demo-p9 | bad severity | demo.java:5 | fixed |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "UNKNOWN SEVERITY ACCEPTED" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| P1 | 本次 | 已修 | demo-cols | six columns | demo.java:6 |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "SIX-COLUMN ROW ACCEPTED" -ForegroundColor Red; $script:fail++ }

# A row without a problem statement is not a finding; a blank no-issue row is
# the same self-report the table exists to prevent.
Set-ReviewProbe '| P1 | 本次 | 已修 | demo-empty-problem |  | demo.java:7 | fixed |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "EMPTY PROBLEM ACCEPTED" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| - | - | 不适用 | - |  |  | - |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "EMPTY NO-ISSUE ROW ACCEPTED" -ForegroundColor Red; $script:fail++ }

# "Not applicable" is the no-issue row's marker. On a finding row it must fail at
# review time, not only at close-out: the template used to list it as a generic
# state, so a P1 could pass stage 6 and only be rejected at stage 10.
Set-ReviewProbe '| P1 | 本次 | 不适用 | demo-p1 | p1 marked not applicable | demo.java:8 | none |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "REVIEW ACCEPTED P1 AS NOT APPLICABLE" -ForegroundColor Red; $script:fail++ }
Set-ReviewProbe '| P2 | 本次 | 不适用 | demo-p2 | p2 marked not applicable | demo.java:9 | none |'
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "REVIEW ACCEPTED P2 AS NOT APPLICABLE" -ForegroundColor Red; $script:fail++ }

# A P2 finding may still close as accepted (or deferred); only the no-issue
# marker was removed from the terminal vocabulary.
Set-ReviewProbe '| P2 | 本次 | 接受 | demo-p2 | p2 accepted | demo.java:9 | accepted: cosmetic |'
if ((Invoke-ReviewProbe 'final') -ne 0) { Write-Host "FINAL REJECTED AN ACCEPTED P2" -ForegroundColor Red; $script:fail++ }

# The no-issue row itself keeps using 不适用 at every stage.
Set-ReviewProbe '| - | - | 不适用 | - | none found | six dimensions above | - |'
if ((Invoke-ReviewProbe 'review') -ne 0) { Write-Host "NO-ISSUE ROW REJECTED AT REVIEW" -ForegroundColor Red; $script:fail++ }
if ((Invoke-ReviewProbe 'final') -ne 0) { Write-Host "NO-ISSUE ROW REJECTED AT FINAL" -ForegroundColor Red; $script:fail++ }

# Strict=true (fresh install) rejects a missing table; strict=false only warns.
$noTable = $tpl
$noTable = $noTable -replace '(?m)^\| 严重度 \| 范围 \|.*$', ''
$noTable = $noTable -replace '(?m)^\| --- \| --- \| --- \| --- \| --- \| --- \| --- \|$', ''
$noTable = $noTable -replace '(?m)^\| - \| - \| 不适用 \|.*$', ''
New-Item -ItemType Directory -Force -Path $reviewDir | Out-Null
Set-Content -LiteralPath (Join-Path $reviewDir 'summary.md') -Value $noTable -Encoding UTF8
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "STRICT MODE ACCEPTED A MISSING REVIEW TABLE" -ForegroundColor Red; $script:fail++ }

$cfgFile = "$proj\scripts\harness-required.json"
$cfgText = [System.IO.File]::ReadAllText($cfgFile, [System.Text.Encoding]::UTF8)
$cfgLoose = $cfgText | ConvertFrom-Json
$cfgLoose.reviewLedgerStrict = $false
[System.IO.File]::WriteAllText($cfgFile, (($cfgLoose | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
$looseCode = Invoke-ReviewProbe 'review'
$looseOut = Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; File = (Join-Path $reviewDir 'summary.md'); Stage = 'review' } | Out-String
$cfgLoose.reviewLedgerStrict = $true
[System.IO.File]::WriteAllText($cfgFile, (($cfgLoose | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
if ($looseCode -ne 0) { Write-Host "NON-STRICT MODE REJECTED A MISSING REVIEW TABLE" -ForegroundColor Red; $script:fail++ }
if ($looseOut -notmatch '\[WARN\] review_ledger') { Write-Host "NON-STRICT MODE DID NOT WARN" -ForegroundColor Red; $script:fail++ }

# L1 has no summary; the review stage must skip it.
$l1Text = $noTable -replace '(?m)(?<![A-Za-z0-9_\-])flow:[^\r\n]*', 'flow: L1'
Set-Content -LiteralPath (Join-Path $reviewDir 'summary.md') -Value $l1Text -Encoding UTF8
if ((Invoke-ReviewProbe 'review') -ne 0) { Write-Host "L1 WAS NOT SKIPPED BY THE REVIEW STAGE" -ForegroundColor Red; $script:fail++ }
if ((Invoke-ReviewProbe 'merge') -ne 0) { Write-Host "L1 WAS NOT SKIPPED BY THE MERGE STAGE" -ForegroundColor Red; $script:fail++ }

# Upgrade fallback: a config without findingStatuses must still reject the
# no-issue marker on a finding row (derived from statuses minus that marker).
$cfgOrig = [System.IO.File]::ReadAllText($cfgFile, [System.Text.Encoding]::UTF8)
$cfgFb = $cfgOrig | ConvertFrom-Json
$noIssueVal = [string]$cfgFb.reviewLedger.noIssueStatus
$cfgFb.reviewLedger.PSObject.Properties.Remove('findingStatuses')
[System.IO.File]::WriteAllText($cfgFile, (($cfgFb | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Set-ReviewProbe ('| P1 | 本次 | ' + $noIssueVal + ' | demo-p1 | p1 fallback | demo.java:8 | none |')
if ((Invoke-ReviewProbe 'review') -eq 0) { Write-Host "FALLBACK ACCEPTED P1 AS NOT APPLICABLE" -ForegroundColor Red; $script:fail++ }

# An old P2 final list that still carries the no-issue marker must not keep the
# hole open at close-out.
$cfgP2 = $cfgOrig | ConvertFrom-Json
$cfgP2.reviewLedger.p2FinalStatuses = @(@($cfgP2.reviewLedger.p2FinalStatuses) + $noIssueVal)
[System.IO.File]::WriteAllText($cfgFile, (($cfgP2 | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Set-ReviewProbe ('| P2 | 本次 | ' + $noIssueVal + ' | demo-p2 | p2 final | demo.java:9 | none |')
if ((Invoke-ReviewProbe 'final') -eq 0) { Write-Host "OLD P2 LIST KEPT THE NO-ISSUE MARKER OPEN" -ForegroundColor Red; $script:fail++ }
[System.IO.File]::WriteAllText($cfgFile, $cfgOrig, (New-Object System.Text.UTF8Encoding($false)))

# A P1 may stay unfixed at the review stage; only final rejects it. The error
# must say so, otherwise "cannot end as" reads like a review-stage rule and the
# agent marks the finding fixed just to pass.
$openDir = Join-Path $proj '.harness\changes\review-open'
New-Item -ItemType Directory -Force -Path $openDir | Out-Null
$openSummary = @(
    '# open finding',
    '',
    '- 评审人：expert-reviewer',
    '- 六维结论：结构 通过 / 红线 通过 / 性能 通过 / 安全 通过 / 一致性 通过 / 可测性 通过',
    '',
    '## 评审结论',
    '',
    '| 严重度 | 范围 | 状态 | 指纹 | 问题 | 证据 | 处置 |',
    '| --- | --- | --- | --- | --- | --- | --- |',
    '| P1 | 本次 | 未修 | demo-open | pending | demo.java:1 | - |'
) -join "`r`n"
Set-Content -LiteralPath (Join-Path $openDir 'summary.md') -Value $openSummary -Encoding UTF8
$openReview = Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'review-open'; Stage = 'review' } | Out-String
if ($LASTEXITCODE -ne 0) { Write-Host "REVIEW STAGE REJECTED AN UNFIXED P1" -ForegroundColor Red; Write-Host $openReview; $script:fail++ }
$openFinal = Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'review-open'; Stage = 'final' } | Out-String
if (($LASTEXITCODE -ne 1) -or ($openFinal -notmatch 'review stage may leave P1')) {
    Write-Host "FINAL DID NOT EXPLAIN THE UNFIXED-P1 RULE" -ForegroundColor Red; Write-Host $openFinal; $script:fail++
}
Remove-Item -LiteralPath $openDir -Recurse -Force
Remove-Item -LiteralPath $reviewDir -Recurse -Force

Step 'reviews.md aggregates the same fingerprint across tasks'
$aggRow = '| P1 | 本次 | 已修 | demo-recurring | repeated finding | demo.java:1 | fixed |'
foreach ($name in @('review-agg-a', 'review-agg-b')) {
    $d = Join-Path $proj ('.harness\changes\' + $name)
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    $t = $tpl -replace '(?m)^\| - \| - \| 不适用 \|.*$', $aggRow
    Set-Content -LiteralPath (Join-Path $d 'summary.md') -Value $t -Encoding UTF8
}
$aggJson = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; Days = 14; Json = $true } | Out-String
$aj = $aggJson | ConvertFrom-Json
if ($aj.reviewTotals.P1 -lt 2) { Write-Host "REVIEW TOTALS NOT COUNTED: $($aj.reviewTotals.P1)" -ForegroundColor Red; $script:fail++ }
$rv = Get-Content "$proj\.harness\reviews.md" -Raw -Encoding UTF8
if ($rv -notmatch 'demo-recurring') { Write-Host "REVIEWS INDEX MISSING THE FINGERPRINT" -ForegroundColor Red; $script:fail++ }
if ($rv -notmatch '\|\s*P1\s*\|\s*promote\s*\|\s*2\s*\|') { Write-Host "REVIEWS INDEX DID NOT MARK THE FINDING AS PROMOTE x2" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath (Join-Path $proj '.harness\changes\review-agg-a'), (Join-Path $proj '.harness\changes\review-agg-b') -Recurse -Force

Step 'a review finding stays unresolved until a newer record closes it'
# "Recorded once, never revisited" was invisible: the index counted findings but
# never said whether one was still owed. The status of the LATEST record decides.
$openRow = '| P0 | 本次 | 未修 | demo-still-open | crash on empty page | demo.java:42 | 待修 |'
$fixedRow = '| P0 | 本次 | 已修 | demo-still-open | crash on empty page | demo.java:42 | fixed in follow-up |'
$openDir = Join-Path $proj '.harness\changes\review-open-a'
$fixDir = Join-Path $proj '.harness\changes\review-open-b'
New-Item -ItemType Directory -Force -Path $openDir | Out-Null
New-Item -ItemType Directory -Force -Path $fixDir | Out-Null
# The record date orders the two statuses, so pin it on the FIRST line: the
# template's own date field sits below the long preamble, outside the head that
# metrics.ps1 scans, which would fall back to mtime and make both records tie.
$openText = ($tpl -replace '(?m)^\| - \| - \| 不适用 \|.*$', $openRow)
$fixText = ($tpl -replace '(?m)^\| - \| - \| 不适用 \|.*$', $fixedRow)
$openText = "<!-- 2026-01-01 -->`n" + $openText
$fixText = "<!-- 2026-01-05 -->`n" + $fixText
Set-Content -LiteralPath (Join-Path $openDir 'summary.md') -Value $openText -Encoding UTF8
Set-Content -LiteralPath (Join-Path $fixDir 'summary.md') -Value $fixText -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-Null
$rvOpen = Get-Content "$proj\.harness\reviews.md" -Raw -Encoding UTF8
if ($rvOpen -notmatch [regex]::Escape('| demo-still-open |') -or $rvOpen -notmatch '\|\s*P0\s*\|\s*promote\s*\|\s*2\s*\|\s*2026-01-01\s*\|\s*2026-01-05\s*\|\s*no\s*\|') {
    Write-Host "LATEST STATUS DID NOT CLOSE THE FINDING (expected unresolved=no): $rvOpen" -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: a later 已修 closes the earlier open finding' }
# Remove the closing record: the same P0 must turn unresolved again.
Remove-Item -LiteralPath $fixDir -Recurse -Force
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-Null
$rvStill = Get-Content "$proj\.harness\reviews.md" -Raw -Encoding UTF8
# Split on CRLF instead of anchoring a regex at $: in .NET multiline mode $ sits
# before \n, which is after \r, so an anchored pattern never matches a CRLF row.
$stillRow = @(($rvStill -split "`r?`n") | Where-Object { $_ -match '^\|\s*demo-still-open\s*\|' })[0]
# Status is open (a single record that is still unfixed), and unresolved must be yes.
if (-not $stillRow -or $stillRow -notmatch '\|\s*open\s*\|' -or $stillRow -notmatch '\|\s*yes\s*\|') {
    Write-Host "AN OPEN P0 WAS NOT REPORTED AS open + unresolved=yes: $stillRow" -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: an unfixed P0 stays unresolved=yes' }
# The verdict must name it: a count alone is what people skip over.
$rvVerdict = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-String
if ($rvVerdict -notmatch 'demo-still-open') {
    Write-Host 'THE VERDICT DID NOT NAME THE STILL-OPEN FINDING' -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: the verdict names the still-open finding' }
# Stage 10 reads the same index and blocks on an unresolved P0.
$outP0 = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
if ($outP0 -notmatch 'P0 finding\(s\) still unresolved: demo-still-open') {
    Write-Host 'STAGE 10 DID NOT BLOCK ON AN UNRESOLVED P0' -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: stage 10 blocks on an unresolved P0' }
Remove-Item -LiteralPath $openDir -Recurse -Force

Step 'module-card freshness: touched before card update is named by the verdict'
# The fixture's filled summary declares touched_modules: demo, dated today.
# A card older than that touch must be flagged; touching the card after the
# touch date must clear the flag.
New-Item -ItemType Directory -Force -Path "$proj\.harness\modules" | Out-Null
$staleCard = "$proj\.harness\modules\demo.md"
Set-Content -LiteralPath $staleCard -Value @('# demo module', '# stub body', '- verified: 2026-01-01') -Encoding UTF8
# A freshly written card has today's mtime, which is NOT older than the touch.
# The stale case is defined by mtime, so set it explicitly to a past date.
(Get-Item -LiteralPath $staleCard).LastWriteTime = (Get-Date).AddDays(-90)
$staleOut = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-String
if ($staleOut -notmatch 'module card\(s\) written before their module was touched') {
    Write-Host 'A STALE MODULE CARD WAS NOT FLAGGED' -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: a card older than the window touch is flagged' }
# A card touched AFTER the summary date is fresh: no verdict line.
(Get-Item -LiteralPath $staleCard).LastWriteTime = (Get-Date).AddMinutes(5)
$freshOut = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-String
if ($freshOut -match 'module card\(s\) written before their module was touched') {
    Write-Host 'A FRESH CARD WAS STILL FLAGGED' -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: a card updated after the touch clears the flag' }
# An untouched module with a stale card is NOT flagged: touching is the signal,
# mtime alone says nothing about whether the facts still hold.
Set-Content -LiteralPath "$proj\.harness\modules\other.md" -Value '# other module' -Encoding UTF8
(Get-Item -LiteralPath "$proj\.harness\modules\other.md").LastWriteTime = (Get-Date).AddDays(-90)
$untouchedOut = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj } | Out-String
if ($untouchedOut -match 'module card\(s\) written before their module was touched') {
    Write-Host 'AN UNTOUCHED CARD WAS FLAGGED (touch is the trigger, not age)' -ForegroundColor Red; $script:fail++
} else { Write-Host 'ok: an untouched stale card is not flagged' }
Remove-Item -LiteralPath "$proj\.harness\modules" -Recurse -Force

Step 'lesson gate: a repeated lesson must become a check'
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value @(
    ('| {0} | dup-a | L1 | none | 1 | 0 | dup-lesson -- first | demo | a |' -f $smallDate),
    ('| {0} | dup-b | L1 | none | 1 | 0 | dup-lesson -- second | demo | b |' -f $smallDate)
) -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A REPEATED LESSON WITHOUT A CHECK" -ForegroundColor Red; $script:fail++ }
# Existence is not relevance: the check file must name the lesson it covers.
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', '# fails-when: a summary records the same lesson id twice and this suite must exit 1', 'exit 0') -Encoding ASCII
Add-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value 'dup-lesson :: check=scripts/check-dup.ps1::duplicate lesson blocked' -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
# A registered check without a mount is an orphan under the new rule: the
# rejection is expected, so the old PASS assertion became a FAIL one.
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A CHECK WITHOUT A MOUNT" -ForegroundColor Red; $script:fail++ }
# A check that never mentions the id is an unrelated script, not evidence.
$lp = Get-Content "$proj\.harness\lessons-promoted.txt" -Raw -Encoding UTF8
$lpWrong = $lp -replace 'check=scripts/check-dup\.ps1', 'check=scripts/red-line-scan.ps1'
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lpWrong.TrimEnd() -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A CHECK THAT DOES NOT NAME THE LESSON" -ForegroundColor Red; $script:fail++ }
# Naming the lesson is not enough either: the check must declare what makes it red.
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', 'exit 0') -Encoding ASCII
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A CHECK WITHOUT fails-when" -ForegroundColor Red; $script:fail++ }
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', '# fails-when: a summary records the same lesson id twice and this suite must exit 1', 'exit 0') -Encoding ASCII
# A promoted lesson that points at a file which does not exist is not evidence.
$lp = $lp -replace 'check=scripts/check-dup\.ps1', 'check=scripts/does-not-exist.ps1'
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lp.TrimEnd() -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A MISSING CHECK FILE" -ForegroundColor Red; $script:fail++ }
# A doc or a directory proves nothing; only an executable check counts. Each
# probe swaps the path from the current value and restores the exact original
# line afterwards -- restoring via a stale replace needle left the fixture
# pointing at the missing file and broke the mount step below.
foreach ($bad in @('.harness/lessons.md', '.harness')) {
    $lpBad = $lp -replace 'check=scripts/does-not-exist\.ps1', ('check=' + $bad)
    Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lpBad.TrimEnd() -Encoding UTF8
    Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Host ("LESSON GATE ACCEPTED A NON-EXECUTABLE CHECK: " + $bad) -ForegroundColor Red; $script:fail++ }
}
# Restore the real check path so the mount step starts from a valid promotion.
$lp = $lp -replace 'check=scripts/does-not-exist\.ps1', 'check=scripts/check-dup.ps1'
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lp.TrimEnd() -Encoding UTF8

Step 'lesson gate: a promotion must name a mount that runs the check'
# The earlier "registered check" line had no mount; under the new rule that is
# an orphan, so the earlier PASS expectation is replaced by a FAIL expectation.
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A PROMOTION WITHOUT A MOUNT" -ForegroundColor Red; $script:fail++ }
# An unknown mount is a typo, not a wiring.
$lp = $lp -replace 'duplicate lesson blocked', 'duplicate lesson blocked :: gate=nowhere'
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lp.TrimEnd() -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED AN UNKNOWN MOUNT" -ForegroundColor Red; $script:fail++ }
# gate=stage10 is a CAPABILITY check: stage-gate.ps1 is package-owned and an
# upgrade replaces it, so a per-project comment written into it cannot survive.
# The mount is live when the installed gate carries the generic runner that
# reads gate=stage10 lines from the promoted file.
$lp = $lp -replace ':: gate=nowhere', ':: gate=stage10'
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lp.TrimEnd() -Encoding UTF8
Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "LESSON GATE REJECTED A stage10 MOUNT ON A CAPABLE GATE" -ForegroundColor Red; $script:fail++ }
# An old gate without the runner must be rejected with an upgrade instruction.
$sgPath = "$proj\scripts\stage-gate.ps1"
$sg = [System.IO.File]::ReadAllText($sgPath, [System.Text.Encoding]::UTF8)
$sgStub = "# old stage-gate: no stage10 lesson runner`r`nparam([string]`$Stage='',[string]`$Feature='',[string]`$Root=(Get-Location).Path,[switch]`$All,[switch]`$ListStages,[switch]`$NoExit)`r`nexit 0`r`n"
[System.IO.File]::WriteAllText($sgPath, $sgStub, (New-Object System.Text.UTF8Encoding($false)))
$oldMountOut = Invoke-Harness "$proj\scripts\metrics.ps1" @{ Root = $proj; LessonGate = $true } | Out-String
if ($LASTEXITCODE -eq 0) { Write-Host "LESSON GATE ACCEPTED A stage10 MOUNT ON AN OLD GATE" -ForegroundColor Red; $script:fail++ }
elseif ($oldMountOut -notmatch 'no stage10 lesson runner') { Write-Host "OLD-GATE REJECTION DID NOT SAY WHY" -ForegroundColor Red; $script:fail++ }
[System.IO.File]::WriteAllText($sgPath, $sg, (New-Object System.Text.UTF8Encoding($false)))
# Runtime side 1: two lessons sharing one check file run that file once.
Add-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value @(
    ('| {0} | dup-c | L1 | none | 1 | 0 | dup-lesson-two -- first | demo | c |' -f $smallDate),
    ('| {0} | dup-d | L1 | none | 1 | 0 | dup-lesson-two -- second | demo | d |' -f $smallDate)
) -Encoding UTF8
Add-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value 'dup-lesson-two :: check=scripts/check-dup.ps1::same file as dup-lesson :: gate=stage10' -Encoding UTF8
# One check file, two lessons: both ids must be named for -LessonGate, and the
# shared file must still run only once.
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', '# lesson: dup-lesson-two', '# fails-when: a summary records the same lesson id twice and this suite must exit 1', 'exit 0') -Encoding ASCII
$out10ok = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String
$ranCount = ([regex]::Matches($out10ok, [regex]::Escape('[lesson-check] running scripts/check-dup.ps1'))).Count
if ($LASTEXITCODE -ne 0) { Write-Host "STAGE 10 BLOCKED ON A PASSING LESSON CHECK" -ForegroundColor Red; $script:fail++ }
elseif ($ranCount -ne 1) { Write-Host "SHARED CHECK FILE RAN $ranCount TIME(S), EXPECTED 1" -ForegroundColor Red; $script:fail++ }
else { Write-Host 'ok: stage 10 runs a shared stage10 check exactly once' }
# Runtime side 2: a stage10-mounted check that exits 1 must block stage 10, and
# the promoted line's expect= must be surfaced so the fix task is concrete.
# Write the promoted file explicitly: the earlier rewrites are BOM/line-ending
# sensitive, and this assertion is about stage 10 output, not about the rewrite.
$promoted = @(
    'dup-lesson :: check=scripts/check-dup.ps1::duplicate lesson blocked :: gate=stage10 :: expect=.harness/rules/x.md#gate-all',
    'dup-lesson-two :: check=scripts/check-dup.ps1::same file as dup-lesson :: gate=stage10'
) -join "`r`n"
[System.IO.File]::WriteAllText("$proj\.harness\lessons-promoted.txt", ($promoted + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', '# lesson: dup-lesson-two', '# fails-when: always red in this scenario', 'exit 1') -Encoding ASCII
$out10 = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '10'; Feature = 'demo' } | Out-String -Width 4096
if ($LASTEXITCODE -ne 1) { Write-Host "STAGE 10 IGNORED A FAILING stage10-MOUNTED LESSON CHECK" -ForegroundColor Red; $script:fail++ }
elseif ($out10 -notmatch 'lesson check failed') { Write-Host "STAGE 10 FAILED WITHOUT NAMING THE LESSON CHECK" -ForegroundColor Red; $script:fail++ }
elseif (($out10 -notmatch 'expected') -or ($out10 -notmatch 'x\.md#gate-all')) {
    Write-Host "STAGE 10 DID NOT PRINT THE EXPECTED SNIPPET" -ForegroundColor Red
    Write-Host $out10
    $script:fail++
}
else { Write-Host 'ok: stage 10 runs stage10-mounted lesson checks and names the expectation' }
# Restore the passing check and the single-lesson fixture so later steps stay green.
Set-Content -LiteralPath "$proj\scripts\check-dup.ps1" -Value @('# lesson: dup-lesson', '# fails-when: a summary records the same lesson id twice and this suite must exit 1', 'exit 0') -Encoding ASCII
$lp = Get-Content "$proj\.harness\lessons-promoted.txt" -Raw -Encoding UTF8
$lp = $lp -replace '(?m)^dup-lesson-two ::[^\r\n]*\r?\n?', ''
Set-Content -LiteralPath "$proj\.harness\lessons-promoted.txt" -Value $lp.TrimEnd() -Encoding UTF8
$small = Get-Content "$proj\.harness\changes\_small.md" -Raw -Encoding UTF8
$small = $small -replace '(?m)^\|[^\r\n]*dup-lesson-two[^\r\n]*\r?\n?', ''
Set-Content -LiteralPath "$proj\.harness\changes\_small.md" -Value $small.TrimEnd() -Encoding UTF8

Step 'promote-pattern names the expected snippet'
$patDir = "$proj\.harness\patterns"
New-Item -ItemType Directory -Force -Path $patDir | Out-Null
Set-Content -LiteralPath "$patDir\p1.md" -Value @(
    'id: p1',
    'stack: java',
    'symptom: rule drifted',
    'projects: 2',
    'where: .harness/rules/x.md',
    'pattern: gate-all',
    '',
    '## 模式',
    'body',
    '## 反例',
    'bad',
    '## 证据',
    'e1'
) -Encoding UTF8
$ppOut = & powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\promote-pattern.ps1" -Root $proj -Force 2>&1 | Out-String
if (($LASTEXITCODE -eq 0) -and ($ppOut -match 'expect=\.harness/rules/x\.md#gate-all')) {
    Write-Host 'ok: a promotable candidate prints an expect= line'
} else { Write-Host 'BAD: promote-pattern did not print expect=' -ForegroundColor Red; Write-Host $ppOut; $script:fail++ }
Remove-Item -LiteralPath $patDir -Recurse -Force

Step 'sql_review: a pass verdict cannot hide unverified layers'
$sumPath = "$proj\.harness\changes\demo\summary.md"
$sumOrig = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8
# A pass verdict now has to cite an artefact that exists on disk, so the fixture
# writes one where the template says it belongs.
$sqlEvDir = "$proj\.harness\changes\demo\sql-review"
New-Item -ItemType Directory -Force -Path $sqlEvDir | Out-Null
Set-Content -LiteralPath "$sqlEvDir\explain.txt" -Value 'INDEX RANGE SCAN' -Encoding ASCII
function Set-SqlReview {
    param([string]$Value)
    $t = $sumOrig -replace '(?m)(?<![A-Za-z0-9_\-])sql_review:[^\r\n]*', $Value
    Set-Content -LiteralPath $sumPath -Value $t -Encoding UTF8
}
Set-SqlReview 'sql_review: demo.t · 语法 未验证(no sandbox) · 结构 未验证 · 绑定 未验证 · 结果 未验证 · 计划 未跑 · 结论 通过'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "CONTRADICTORY SQL REVIEW ACCEPTED" -ForegroundColor Red; $script:fail++ }
Set-SqlReview 'sql_review: demo.t · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验(.harness/changes/demo/sql-review/explain.txt) · 计划 type=ref · 结论 通过'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "CONSISTENT SQL REVIEW REJECTED" -ForegroundColor Red; $script:fail++ }
# Hand-written evidence often sits inside full-width brackets or backticks; the
# closing character must not become part of the path.
Set-SqlReview 'sql_review: demo.t · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验（.harness/changes/demo/sql-review/explain.txt） · 计划 type=ref · 结论 通过'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "FULL-WIDTH BRACKETS AROUND SQL EVIDENCE REJECTED" -ForegroundColor Red; $script:fail++ }
Set-SqlReview 'sql_review: demo.t · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验(`.harness/changes/demo/sql-review/explain.txt`) · 计划 type=ref · 结论 通过'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "BACKTICK-WRAPPED SQL EVIDENCE REJECTED" -ForegroundColor Red; $script:fail++ }
# "pass" written by hand with no locatable artefact is self-report, not evidence.
Set-SqlReview 'sql_review: demo.t · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验 · 计划 type=ref · 结论 通过'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "SQL PASS WITHOUT AN EVIDENCE PATH ACCEPTED" -ForegroundColor Red; $script:fail++ }
# A cited evidence path is a claim: it must exist on disk.
Set-SqlReview 'sql_review: demo.t · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验(.harness/changes/demo/sql-review/missing.txt) · 计划 未跑 · 结论 待 DBA'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "MISSING SQL EVIDENCE ACCEPTED" -ForegroundColor Red; $script:fail++ }
# The review may only use data sources the compiled skill declares.
$skillDir = "$proj\.harness\skills\biz-dev\14-sql-review"
New-Item -ItemType Directory -Force -Path $skillDir | Out-Null
$skillText = @(
    '---', 'name: sql-review', 'description: fixture', '---', '',
    '# sql', '',
    '- 数据源与方言（Oracle / MySQL）：oracle_main / his_mssql'
) -join "`r`n"
Set-Content -LiteralPath "$skillDir\SKILL.md" -Value $skillText -Encoding UTF8
Set-SqlReview 'sql_review: THIRD_ORACLE.v_mz_hzcfxx · 语法 OK · 结构 OK · 绑定 #{} · 结果 已验(fixture) · 计划 未跑 · 结论 待 DBA'
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "UNDECLARED DATA SOURCE ACCEPTED" -ForegroundColor Red; $script:fail++ }
$skillText2 = $skillText -replace 'oracle_main / his_mssql', 'oracle_main / his_mssql / THIRD_ORACLE'
Set-Content -LiteralPath "$skillDir\SKILL.md" -Value $skillText2 -Encoding UTF8
Invoke-Harness "$proj\scripts\check-summary.ps1" @{ Root = $proj; Feature = 'demo'; Stage = 'final' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "DECLARED DATA SOURCE REJECTED" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath $skillDir -Recurse -Force
Remove-Item -LiteralPath $sqlEvDir -Recurse -Force
Set-Content -LiteralPath $sumPath -Value $sumOrig -Encoding UTF8

Step 'shortfall failure lists the accepted none markers'
$sfSrc = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8
# Plain prose: no .harness/ or scripts/ path and none of the configured markers.
$sfProse = "## 待补短板" + "`r`n" + "需要补一个规则" + "`r`n" + "还在排期"
$sfText = $sfSrc -replace '(?ms)^## 待补短板\r?\n.*?(?=\r?\n## )', $sfProse
Set-Content -LiteralPath $sumPath -Value $sfText -Encoding UTF8
$sfOut = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '6'; Feature = 'demo' } | Out-String -Width 4096
if ($LASTEXITCODE -eq 0) { Write-Host "SHORTFALL PROSE ACCEPTED" -ForegroundColor Red; $script:fail++ }
if (($sfOut -notmatch 'none') -or ($sfOut -notmatch 'N/A') -or ($sfOut -notmatch '无')) { Write-Host "SHORTFALL DETAIL DOES NOT LIST THE CONFIGURED MARKERS" -ForegroundColor Red; $script:fail++ }
# The section is harness-only: a business source path is not a harness capability.
$sfBiz = "## 待补短板" + "`r`n" + "- 本次暴露的短板：规则缺口还在排期" + "`r`n" + "- 已补的能力：src/main/java/OrderService.java"
$sfBizText = $sfSrc -replace '(?ms)^## 待补短板\r?\n.*?(?=\r?\n## )', $sfBiz
Set-Content -LiteralPath $sumPath -Value $sfBizText -Encoding UTF8
$sfOut2 = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '6'; Feature = 'demo' } | Out-String -Width 4096
if ($LASTEXITCODE -eq 0) { Write-Host "BUSINESS PATH ACCEPTED AS A HARNESS CAPABILITY" -ForegroundColor Red; $script:fail++ }
if (($sfOut2 -notmatch 'harness capability') -or ($sfOut2 -notmatch 'business-code')) { Write-Host "SHORTFALL DETAIL DOES NOT EXPLAIN THE HARNESS-ONLY RULE" -ForegroundColor Red; Write-Host $sfOut2; $script:fail++ }
# Business work with nothing to add: a none marker is a legal conclusion.
$sfNone = "## 待补短板" + "`r`n" + "- 本次暴露的短板：无" + "`r`n" + "- 已补的能力：无"
$sfNoneText = $sfSrc -replace '(?ms)^## 待补短板\r?\n.*?(?=\r?\n## )', $sfNone
Set-Content -LiteralPath $sumPath -Value $sfNoneText -Encoding UTF8
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '6'; Feature = 'demo' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "A NONE MARKER WAS REJECTED IN THE SHORTFALL SECTION" -ForegroundColor Red; $script:fail++ }
Set-Content -LiteralPath $sumPath -Value $sfSrc -Encoding UTF8

Step 'stage 7 blocks an open P0 before the merge'
# The close-out gate runs after the merge, so an open P0 must stop at stage 7.
# Assert the criterion line itself: other stage-7 criteria (compile / hook) are
# environment-dependent and would make a whole-stage exit code unreliable.
$p0OpenRow = '| P0 | 本次 | 未修 | demo-merge-p0 | open P0 at merge | demo.java:11 | pending |'
$p0FixedRow = '| P0 | 本次 | 已修 | demo-merge-p0 | fixed before merge | demo.java:11 | fixed |'
$demoSum = "$proj\.harness\changes\demo\summary.md"
$demoOrig = Get-Content -LiteralPath $demoSum -Raw -Encoding UTF8
foreach ($case in @(@{ Row = $p0OpenRow; ExpectFail = $true }, @{ Row = $p0FixedRow; ExpectFail = $false })) {
    $t = $demoOrig -replace '(?m)^\| - \| - \| 不适用 \|.*$', $case.Row
    Set-Content -LiteralPath $demoSum -Value $t -Encoding UTF8
    $sg = Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '7'; Feature = 'demo' } | Out-String -Width 4096
    $blocked = ($sg -match '\[FAIL\]\s+review-p0-closed')
    if ($case.ExpectFail -and -not $blocked) { Write-Host "STAGE 7 ACCEPTED AN OPEN P0" -ForegroundColor Red; Write-Host $sg; $script:fail++ }
    if (-not $case.ExpectFail -and $blocked) { Write-Host "STAGE 7 REJECTED A FIXED P0" -ForegroundColor Red; Write-Host $sg; $script:fail++ }
}
Set-Content -LiteralPath $demoSum -Value $demoOrig -Encoding UTF8

Step 'A3+ spoof must fail'
$s = Get-Content "$proj\.harness\changes\demo\summary.md" -Raw -Encoding UTF8
$s2 = $s -replace '(?ms)^## 待补短板\r?\n.*?(?=\r?\n## )', ''
$s2 = $s2 + "`r`n待补短板一节省略，结论已写在别处。`r`n"
Set-Content -LiteralPath "$proj\.harness\changes\demo\summary.md" -Value $s2 -Encoding UTF8
Invoke-Harness "$proj\scripts\stage-gate.ps1" @{ Root = $proj; Stage = '6'; Feature = 'demo' } | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "spoof correctly rejected" } else { Write-Host "SPOOF ACCEPTED" -ForegroundColor Red; $script:fail++ }

Step 'red-line-scan -Files splits a comma list'
Set-Content -LiteralPath "$proj\a.java" -Value 'class A { void f() { throw new RuntimeException("x"); } }' -Encoding ASCII
Set-Content -LiteralPath "$proj\b.java" -Value 'class B { void f() { throw new RuntimeException("x"); } }' -Encoding ASCII
$rlBoth = Invoke-Harness "$proj\scripts\red-line-scan.ps1" @{ Root = $proj; Files = 'a.java,b.java' } | Out-String
if ($LASTEXITCODE -ne 1) { Write-Host "COMMA LIST DID NOT FAIL: exit $LASTEXITCODE" -ForegroundColor Red; $script:fail++ }
if (($rlBoth -notmatch 'a\.java') -or ($rlBoth -notmatch 'b\.java')) { Write-Host "COMMA LIST DID NOT SCAN BOTH FILES" -ForegroundColor Red; $script:fail++ }

Step 'red-line-scan fails closed on an explicit list with 0 files'
$rlNone = Invoke-Harness "$proj\scripts\red-line-scan.ps1" @{ Root = $proj; Files = 'missing1.java,missing2.java' } | Out-String
if ($LASTEXITCODE -ne 1) { Write-Host "0-FILE EXPLICIT LIST PASSED: exit $LASTEXITCODE" -ForegroundColor Red; $script:fail++ }
if ($rlNone -notmatch '\[FAIL\]') { Write-Host "0-FILE EXPLICIT LIST DID NOT PRINT [FAIL]" -ForegroundColor Red; $script:fail++ }
if ($rlNone -match '\[OK\]') { Write-Host "0-FILE EXPLICIT LIST STILL PRINTED [OK]" -ForegroundColor Red; $script:fail++ }

Step 'red-line-scan warns about missing paths but still scans the rest'
$rlPart = Invoke-Harness "$proj\scripts\red-line-scan.ps1" @{ Root = $proj; Files = 'a.java,missing.java' } | Out-String
if ($LASTEXITCODE -ne 1) { Write-Host "PARTIAL LIST DID NOT FAIL: exit $LASTEXITCODE" -ForegroundColor Red; $script:fail++ }
if ($rlPart -notmatch '\[WARN\]') { Write-Host "PARTIAL LIST DID NOT PRINT [WARN]" -ForegroundColor Red; $script:fail++ }
if ($rlPart -notmatch 'missing\.java') { Write-Host "PARTIAL LIST DID NOT NAME THE SKIPPED PATH" -ForegroundColor Red; $script:fail++ }
Remove-Item -LiteralPath "$proj\a.java", "$proj\b.java" -Force

Step 'red-line-scan ignores generated bin/obj .cs files'
# .NET puts generated sources under bin/ and obj/. A project that rewrites its
# red lines for *.cs must not have the scanner flag machine-written files.
# The probe rule lives in its own file so this step cannot leak into later ones
# (the GBK test below reads the project's real rule table).
$csRules = Join-Path $proj 'generated-cs-rules.json'
$csRuleText = @'
{
  "rules": [
    {
      "id": "R1",
      "name": "regression generated-code probe",
      "pattern": "throw new RuntimeException",
      "include": ["*.cs"],
      "hint": "test rule"
    }
  ]
}
'@
[System.IO.File]::WriteAllText($csRules, $csRuleText, (New-Object System.Text.UTF8Encoding($false)))
try {
    New-Item -ItemType Directory -Force -Path "$proj\bin" | Out-Null
    New-Item -ItemType Directory -Force -Path "$proj\src" | Out-Null
    Set-Content -LiteralPath "$proj\bin\Generated.cs" -Value 'class G { void f() { throw new RuntimeException("x"); } }' -Encoding ASCII
    Set-Content -LiteralPath "$proj\src\Violation.cs" -Value 'class V { void f() { throw new RuntimeException("x"); } }' -Encoding ASCII
    Set-Content -LiteralPath "$proj\src\Clean.cs" -Value 'class C { }' -Encoding ASCII
    $rlGen = Invoke-Harness "$proj\scripts\red-line-scan.ps1" @{ Root = $proj; RulesFile = $csRules; Files = 'bin/Generated.cs,src/Violation.cs,src/Clean.cs' } | Out-String
    # The control file under src/ must be reported; otherwise a green result only
    # proves the custom rule was never applied.
    if ($LASTEXITCODE -ne 1) { Write-Host "GENERATED-CODE PROBE RULE NOT APPLIED (exit $LASTEXITCODE)" -ForegroundColor Red; Write-Host $rlGen; $script:fail++ }
    if ($rlGen -notmatch 'Violation\.cs') { Write-Host "CONTROL .cs WAS NOT REPORTED" -ForegroundColor Red; Write-Host $rlGen; $script:fail++ }
    if ($rlGen -match 'Generated\.cs') { Write-Host "GENERATED .cs WAS REPORTED" -ForegroundColor Red; $script:fail++ }
} finally {
    if (Test-Path -LiteralPath "$proj\bin") { Remove-Item -LiteralPath "$proj\bin" -Recurse -Force }
    if (Test-Path -LiteralPath "$proj\src") { Remove-Item -LiteralPath "$proj\src" -Recurse -Force }
    if (Test-Path -LiteralPath $csRules) { Remove-Item -LiteralPath $csRules -Force }
}

Step 'red-line-scan decodes the index blob as UTF-8 on a GBK console'
# Regression: the blob used to be read with `& git show`, so the PowerShell
# pipeline decoded it with [Console]::OutputEncoding. On a zh-CN host that is
# GBK whenever an IDE (not a UTF-8 terminal) starts the pre-commit hook, so any
# Chinese text turned to mojibake and a rule that depends on a Chinese keyword
# (here R1's amount words) silently stopped matching: the violating commit
# passed. The scanner must decode the blob as UTF-8 regardless of the console.
$encBefore = [Console]::OutputEncoding
$encSwitched = $false
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(936)
    $encSwitched = $true
} catch {
    Write-Host ('SKIP: cannot switch console encoding: ' + $_.Exception.Message) -ForegroundColor Yellow
}
if ($encSwitched) {
    try {
        New-Item -ItemType Directory -Force -Path "$proj\src" | Out-Null
        $feeLines = @('public class Fee {', '    private double 金额;', '}')
        [System.IO.File]::WriteAllLines("$proj\src\Fee.java", $feeLines, (New-Object System.Text.UTF8Encoding($false)))
        git -C $proj add src/Fee.java
        $gbkDiff = Join-Path $proj 'gbk.diff'
        $gbkDiffText = "diff --git a/src/Fee.java b/src/Fee.java`nnew file mode 100644`n--- /dev/null`n+++ b/src/Fee.java`n@@ -0,0 +1,3 @@`n+public class Fee {`n+    private double 金额;`n+}`n"
        [System.IO.File]::WriteAllText($gbkDiff, $gbkDiffText, (New-Object System.Text.UTF8Encoding($false)))
        $gbkOut = Invoke-Harness "$proj\scripts\red-line-scan.ps1" @{ Root = $proj; DiffFile = $gbkDiff } | Out-String -Width 4096
        if ($LASTEXITCODE -ne 1) { Write-Host "GBK CONSOLE: CHINESE-KEYWORD RULE MISSED (exit $LASTEXITCODE)" -ForegroundColor Red; $script:fail++ }
        if ($gbkOut -notmatch 'Fee\.java:2') { Write-Host "GBK CONSOLE: VIOLATION IS NOT REPORTED AT LINE 2" -ForegroundColor Red; Write-Host $gbkOut; $script:fail++ }
        if ($gbkOut -notmatch '金额') { Write-Host "GBK CONSOLE: SNIPPET LOST THE CHINESE TEXT" -ForegroundColor Red; Write-Host $gbkOut; $script:fail++ }
    } finally {
        [Console]::OutputEncoding = $encBefore
        git -C $proj rm --cached -q src/Fee.java 2>$null
        Remove-Item -LiteralPath "$proj\gbk.diff" -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath "$proj\src") { Remove-Item -LiteralPath "$proj\src" -Recurse -Force }
    }
}

# --- A1: a diff-mode mismatch must be rejected before it is reported as a
# violation. The old parser trusted the @@ range, so a non -U0 diff judged
# context lines as added, and a worktree diff carried worktree line numbers
# while the scanner read the index blob.
Step 'red-line-scan rejects a diff without -U0'
$rlProj = Join-Path $TestRoot 'redline'
New-Item -ItemType Directory -Force -Path $rlProj | Out-Null
Copy-Item "$pkg\assets\scripts" "$rlProj\scripts" -Recurse
git -C $rlProj init -q
git -C $rlProj config user.email t@t.t
git -C $rlProj config user.name t
$rlUtf8 = New-Object System.Text.UTF8Encoding($false)
# line 6 is a stock @Autowired violation; the change below it is harmless
$demoHead = @('class Demo {', '  private int a1;', '  private int a2;', '  private int a3;', '  private int a4;', '  @Autowired private Svc svc;', '}')
[System.IO.File]::WriteAllLines("$rlProj\Demo.java", $demoHead, $rlUtf8)
git -C $rlProj add Demo.java
git -C $rlProj commit -q -m base
Add-Content -LiteralPath "$rlProj\Demo.java" -Value '  private int a5;' -Encoding ASCII
git -C $rlProj add Demo.java
$ctxDiff = (& git -C $rlProj --no-pager diff --cached 2>&1) -join "`n"
$ctxOut = ($ctxDiff | & powershell -NoProfile -ExecutionPolicy Bypass -File "$rlProj\scripts\red-line-scan.ps1" -Root $rlProj -DiffFromStdin 2>&1 | Out-String)
$ctxCode = $LASTEXITCODE
if ($ctxCode -ne 1) { Write-Host "NON-U0 DIFF WAS NOT REJECTED: exit $ctxCode" -ForegroundColor Red; $script:fail++ }
if ($ctxOut -notmatch 'wrong diff mode') { Write-Host "NON-U0 DIFF DID NOT NAME THE MODE" -ForegroundColor Red; Write-Host $ctxOut; $script:fail++ }
if ($ctxOut -match 'Demo\.java:6') { Write-Host "NON-U0 DIFF STILL BLAMED THE CONTEXT LINE" -ForegroundColor Red; Write-Host $ctxOut; $script:fail++ }
$u0Diff = (& git -C $rlProj --no-pager diff --cached -U0 2>&1) -join "`n"
$u0Out = ($u0Diff | & powershell -NoProfile -ExecutionPolicy Bypass -File "$rlProj\scripts\red-line-scan.ps1" -Root $rlProj -DiffFromStdin 2>&1 | Out-String)
$u0Code = $LASTEXITCODE
if ($u0Code -ne 0) { Write-Host "U0 DIFF WAS REJECTED: exit $u0Code" -ForegroundColor Red; Write-Host $u0Out; $script:fail++ }

Step 'red-line-scan rejects a worktree diff read against the index'
git -C $rlProj reset --hard -q
$head7 = @('class Demo {', '  private int a1;', '  private int a2;', '  private int a3;', '  private int a4;', '  private int a5;', '  @Autowired private Svc svc;', '}')
[System.IO.File]::WriteAllLines("$rlProj\Demo.java", $head7, $rlUtf8)
git -C $rlProj add Demo.java
git -C $rlProj commit -q -m head7
$workTree = @('// pad1', '// pad2', '// pad3', '// pad4', '// pad5', '// pad6') + $head7
[System.IO.File]::WriteAllLines("$rlProj\Demo.java", $workTree, $rlUtf8)
$wtDiff = (& git -C $rlProj --no-pager diff -U0 -- Demo.java 2>&1) -join "`n"
$wtOut = ($wtDiff | & powershell -NoProfile -ExecutionPolicy Bypass -File "$rlProj\scripts\red-line-scan.ps1" -Root $rlProj -DiffFromStdin 2>&1 | Out-String)
$wtCode = $LASTEXITCODE
if ($wtCode -ne 1) { Write-Host "WORKTREE DIFF WAS NOT REJECTED: exit $wtCode" -ForegroundColor Red; $script:fail++ }
if ($wtOut -notmatch 'does not match the index') { Write-Host "WORKTREE DIFF DID NOT NAME THE INDEX MISMATCH" -ForegroundColor Red; Write-Host $wtOut; $script:fail++ }
if ($wtOut -match 'Demo\.java:7') { Write-Host "WORKTREE DIFF STILL BLAMED THE INDEX LINE" -ForegroundColor Red; Write-Host $wtOut; $script:fail++ }
git -C $rlProj add Demo.java
$stagedDiff = (& git -C $rlProj --no-pager diff --cached -U0 -- Demo.java 2>&1) -join "`n"
$stagedOut = ($stagedDiff | & powershell -NoProfile -ExecutionPolicy Bypass -File "$rlProj\scripts\red-line-scan.ps1" -Root $rlProj -DiffFromStdin 2>&1 | Out-String)
$stagedCode = $LASTEXITCODE
if ($stagedCode -ne 0) { Write-Host "STAGED U0 DIFF WAS REJECTED: exit $stagedCode" -ForegroundColor Red; Write-Host $stagedOut; $script:fail++ }

Step 'red-line-scan python twin has the same mode guards'
$pyHost = $null
if (Get-Command python3 -ErrorAction SilentlyContinue) { $pyHost = 'python3' }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $pyHost = 'python' }
if (-not $pyHost) {
    Write-Host 'SKIP: no python3/python on PATH'
} else {
    $pyCtx = ($ctxDiff | & $pyHost "$rlProj\scripts\red-line-scan.py" --root $rlProj --diff-from-stdin 2>&1 | Out-String)
    $pyCtxCode = $LASTEXITCODE
    if ($pyCtxCode -ne 1 -or $pyCtx -notmatch 'wrong diff mode') { Write-Host "PY: NON-U0 DIFF NOT REJECTED" -ForegroundColor Red; Write-Host $pyCtx; $script:fail++ }
    git -C $rlProj reset --hard -q
    $pyWt = ($wtDiff | & $pyHost "$rlProj\scripts\red-line-scan.py" --root $rlProj --diff-from-stdin 2>&1 | Out-String)
    $pyWtCode = $LASTEXITCODE
    if ($pyWtCode -ne 1 -or $pyWt -notmatch 'does not match the index') { Write-Host "PY: WORKTREE DIFF NOT REJECTED" -ForegroundColor Red; Write-Host $pyWt; $script:fail++ }
    # The .py twin must fail closed on an explicit empty list exactly like .ps1.
    $pyNone = (& $pyHost "$rlProj\scripts\red-line-scan.py" --root $rlProj --files missing1.java missing2.java 2>&1 | Out-String)
    $pyNoneCode = $LASTEXITCODE
    if ($pyNoneCode -ne 1 -or $pyNone -notmatch '\[FAIL\]') { Write-Host "PY: EXPLICIT EMPTY LIST DID NOT FAIL CLOSED" -ForegroundColor Red; Write-Host $pyNone; $script:fail++ }
}

Step 'verify-harness tracks the scanner and the hook installer'
# A project can have the old four core files committed and still lose the two
# files that make the gate real. The tracked check must name them.
$trProj = Join-Path $TestRoot 'tracked'
New-Item -ItemType Directory -Force -Path $trProj | Out-Null
Copy-Item "$pkg\assets\scripts" "$trProj\scripts" -Recurse
Copy-Item "$pkg\assets\AGENTS.md" "$trProj\AGENTS.md"
git -C $trProj init -q
$trOut = Invoke-Harness "$trProj\scripts\verify-harness.ps1" @{ Root = $trProj } | Out-String
if (($trOut -match '\[WARN\]\s+tracked') -and ($trOut -match 'red-line-scan\.ps1') -and ($trOut -match 'install-git-hooks\.ps1')) {
    Write-Host 'ok: the tracked-core warning names both gate files'
} else { Write-Host 'BAD: tracked-core warning did not name both gate files' -ForegroundColor Red; Write-Host $trOut; $script:fail++ }

Step 'verify-harness flags module cards without usable triggers'
$mtModules = Join-Path $trProj '.harness\modules'
New-Item -ItemType Directory -Force -Path $mtModules | Out-Null
$mtUtf8 = New-Object System.Text.UTF8Encoding($false)
$secTrigger = -join ([char]0x89E6, [char]0x53D1, [char]0x8BCD)
[System.IO.File]::WriteAllText((Join-Path $mtModules 'card-a.md'), (@('# card a', '- [E1] card-a.md :: test') -join "`r`n"), $mtUtf8)
[System.IO.File]::WriteAllText((Join-Path $mtModules 'card-b.md'), (@('# card b', ('## ' + $secTrigger), '- domain-word', '- [E1] card-b.md :: test') -join "`r`n"), $mtUtf8)
[System.IO.File]::WriteAllText((Join-Path $mtModules 'card-c.md'), (@('# card c', ('## ' + $secTrigger), '<!-- only a comment -->', '- [E1] card-c.md :: test') -join "`r`n"), $mtUtf8)
[System.IO.File]::WriteAllText((Join-Path $mtModules 'card-d.md'), (@('# card d', ('## ' + $secTrigger), '- dict / sys_dictionary / SysDictService', '- [E1] card-d.md :: test') -join "`r`n"), $mtUtf8)
$mtOut = Invoke-Harness "$trProj\scripts\verify-harness.ps1" @{ Root = $trProj } | Out-String
if (($mtOut -match '\[WARN\]\s+module-triggers[^\r\n]*no usable') -and ($mtOut -match 'card-a') -and ($mtOut -match 'card-c') -and ($mtOut -notmatch 'module-triggers[^\r\n]*card-b')) {
    Write-Host 'ok: cards without usable triggers are warned by name'
} else { Write-Host 'BAD: module-triggers warning missing or wrong cards' -ForegroundColor Red; Write-Host $mtOut; $script:fail++ }
if (($mtOut -match '\[WARN\]\s+module-triggers[^\r\n]*does not split') -and ($mtOut -match 'card-d')) {
    Write-Host 'ok: a slash-separated trigger line is warned as unsplittable'
} else { Write-Host 'BAD: slash-separated trigger line was not warned' -ForegroundColor Red; Write-Host $mtOut; $script:fail++ }
$mtCfgPath = "$trProj\scripts\harness-required.json"
$mtCfg = (Get-Content -LiteralPath $mtCfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
$mtCfg | Add-Member -NotePropertyName moduleTriggerStrict -NotePropertyValue $true -Force
[System.IO.File]::WriteAllText($mtCfgPath, (($mtCfg | ConvertTo-Json -Depth 10) + "`r`n"), $mtUtf8)
$mtStrictOut = Invoke-Harness "$trProj\scripts\verify-harness.ps1" @{ Root = $trProj } | Out-String
if ($mtStrictOut -match '\[FAIL\]\s+module-triggers') {
    Write-Host 'ok: moduleTriggerStrict turns the trigger warning into a failure'
} else { Write-Host 'BAD: moduleTriggerStrict did not fail' -ForegroundColor Red; Write-Host $mtStrictOut; $script:fail++ }

Step 'verify-harness flags recordsTracked without tracked records'
$trChanges = Join-Path $trProj '.harness\changes\demo'
New-Item -ItemType Directory -Force -Path $trChanges | Out-Null
[System.IO.File]::WriteAllText((Join-Path $trChanges 'summary.md'), "# demo`r`n", (New-Object System.Text.UTF8Encoding($false)))
$recOut = Invoke-Harness "$trProj\scripts\verify-harness.ps1" @{ Root = $trProj } | Out-String
if ($recOut -match 'record\(s\) exist on disk but none is tracked') {
    Write-Host 'ok: on-disk records without a tracked summary are warned'
} else { Write-Host 'BAD: untracked records were not warned' -ForegroundColor Red; Write-Host $recOut; $script:fail++ }
$trCfgPath = "$trProj\scripts\harness-required.json"
$trCfg = (Get-Content -LiteralPath $trCfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
$trCfg | Add-Member -NotePropertyName harnessTracked -NotePropertyValue $false -Force
[System.IO.File]::WriteAllText($trCfgPath, (($trCfg | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
$comboOut = Invoke-Harness "$trProj\scripts\verify-harness.ps1" @{ Root = $trProj } | Out-String
if ($comboOut -match 'recordsTracked=true but harnessTracked=false') {
    Write-Host 'ok: recordsTracked=true with harnessTracked=false is called out'
} else { Write-Host 'BAD: the recordsTracked/harnessTracked conflict was not named' -ForegroundColor Red; Write-Host $comboOut; $script:fail++ }
$hookText = Get-Content -LiteralPath "$proj\.git\hooks\pre-commit" -Raw -Encoding UTF8
if ($hookText -match 'change-record gate is off') {
    Write-Host 'ok: the installed hook warns when records are on disk but not in HEAD'
} else { Write-Host 'BAD: the hook lost the not-committed warning' -ForegroundColor Red; $script:fail++ }

Step 'uninstall removes all three hooks'
& powershell -NoProfile -ExecutionPolicy Bypass -File "$proj\scripts\uninstall-harness.ps1" -Root $proj | Out-Null
foreach ($h in @('pre-commit','post-commit','pre-merge-commit')) {
    if (Test-Path "$proj\.git\hooks\$h") { Write-Host "NOT REMOVED: $h" -ForegroundColor Red; $script:fail++ }
    else { Write-Host "removed ok: $h" }
}

Write-Host ""
if ($fail -eq 0) { Write-Host "REGRESSION OK" -ForegroundColor Green; exit 0 }
Write-Host "REGRESSION FAILURES: $fail" -ForegroundColor Red
exit 1
