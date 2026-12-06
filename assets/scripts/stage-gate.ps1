<#
  stage-gate.ps1 -- pipeline stage readiness check (stateless, computed on demand)

  WHY
    The pipeline is a protocol, not a machine: nothing physically stops an agent from
    skipping stage 4 and jumping to stage 5. This script gives it teeth without
    becoming a state machine -- it recomputes readiness from evidence on disk.

    Principle: "if the gate does not pass, you do not move on."

  CRITERIA KINDS
    AUTO  - machine verifiable (file exists, scan clean, command exits 0)
    HUMAN - cannot be verified from disk; reported but never blocks

  SKIP
    A declared command row that is still a placeholder or marked not-applicable
    prints [SKIP] and does not block. A missing row is a FAIL, not a SKIP: "declared
    but not measured" and "not declared at all" are different gaps. The SKIP count
    is printed separately so "not checked" never looks like "passed".

  USAGE  (no pwsh on Windows PS 5.1; Bypass required by execution policy)
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\stage-gate.ps1 -ListStages
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\stage-gate.ps1 -Stage 4 -Feature <name>
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\stage-gate.ps1 -Stage 4 -Feature <name> -StrictWorktree
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\stage-gate.ps1 -All -Feature <name>

  EXIT CODE  0 = ready (HUMAN items may remain) / 1 = not ready

  NOTE  Pure ASCII. Chinese match strings live in stage-gate-rules.json (read as UTF-8).
#>
[CmdletBinding()]
param(
    [string]$Stage = '',
    [string]$Feature = '',
    [string]$Root = (Get-Location).Path,
    [switch]$All,
    [switch]$ListStages,
    [switch]$StrictWorktree,
    [switch]$NoExit
)

function Complete-Harness {
    param([int]$Code)
    if ($NoExit) { throw ('__HARNESS_EXIT__' + $Code) }
    exit $Code
}

$ErrorActionPreference = 'Stop'
$rootPath    = (Resolve-Path -LiteralPath $Root).Path
$changesRoot = Join-Path $rootPath '.harness\changes'

$rulesPath = Join-Path $PSScriptRoot 'stage-gate-rules.json'
if (-not (Test-Path -LiteralPath $rulesPath)) { throw "Rule file not found: $rulesPath" }
$RULES = (Get-Content -LiteralPath $rulesPath -Raw -Encoding UTF8) | ConvertFrom-Json

# Freshness anchor for test-report evidence: a report written before this run
# says nothing about whether this run executed any test.
$script:runStartedAt = Get-Date

# Delegate to the PowerShell that exists on this machine: Windows ships
# powershell.exe, a POSIX/pwsh-only box has pwsh. Hardcoding one name made the
# gate crash instead of reporting a failed criterion.
$PS = if (Get-Command powershell -ErrorAction SilentlyContinue) { 'powershell' } else { 'pwsh' }

# Module-aware run-command config. A rules file from an older install may not
# carry moduleCommands; without a fallback the module column silently stopped
# being recognised. The built-in names are ASCII except the Chinese header
# words, which are assembled from code points (this file must stay parseable
# without a BOM on PS 5.1).
$script:moduleConfigFallback = $false

function New-DefaultModuleMessages {
    return [pscustomobject]@{
        missingModuleRow    = 'no compile/test command for module {0}; add a row or *; check the name against .harness/modules/ cards'
        singleCommandWarn   = 'single command; add a module column to cover: {0}'
        emptyTouchedModules = 'table has a module column but touched_modules is empty/none; list the touched modules in summary.md (or add a * row)'
    }
}

function Get-ModuleCommandConfig {
    $defaults = [pscustomobject]@{
        moduleHeader  = @(([string][char]0x6A21 + [char]0x5757), 'module')
        commandHeader = @(([string][char]0x547D + [char]0x4EE4), 'command')
        purposeHeader = @(([string][char]0x7528 + [char]0x9014), 'purpose')
        allModules    = @('*', 'all', ([string][char]0x5168 + [char]0x90E8))
        noneMarkers   = @('none', '-', ([string][char]0x65E0), ([string][char]0x4E0D + [char]0x9002 + [char]0x7528))
        messages      = (New-DefaultModuleMessages)
    }
    $mc = $RULES.moduleCommands
    if (-not $mc) {
        $script:moduleConfigFallback = $true
        return $defaults
    }
    $cfg = [pscustomobject]@{
        moduleHeader  = $defaults.moduleHeader
        commandHeader = $defaults.commandHeader
        purposeHeader = $defaults.purposeHeader
        allModules    = $defaults.allModules
        noneMarkers   = $defaults.noneMarkers
        messages      = $defaults.messages
    }
    if ($mc.moduleHeader)  { $cfg.moduleHeader  = @($mc.moduleHeader) }
    if ($mc.commandHeader) { $cfg.commandHeader = @($mc.commandHeader) }
    if ($mc.purposeHeader) { $cfg.purposeHeader = @($mc.purposeHeader) }
    if ($mc.allModules)    { $cfg.allModules    = @($mc.allModules) }
    if ($mc.noneMarkers)   { $cfg.noneMarkers   = @($mc.noneMarkers) }
    if ($mc.messages) {
        $msg = $defaults.messages
        foreach ($p in $mc.messages.PSObject.Properties) {
            if (-not $p.Value) { continue }
            # A future rules key must not crash the gate under
            # $ErrorActionPreference='Stop'; add it when unknown.
            if ($msg.PSObject.Properties.Name -contains $p.Name) {
                $msg.($p.Name) = [string]$p.Value
            } else {
                $msg | Add-Member -NotePropertyName $p.Name -NotePropertyValue ([string]$p.Value) -Force
            }
        }
        $cfg.messages = $msg
    }
    return $cfg
}

$MC = Get-ModuleCommandConfig

function Get-McMessage {
    param([string]$Name, [string]$Default)
    $v = [string]$MC.messages.$Name
    if ($v) { return $v }
    return $Default
}

function New-Stage {
    param([string]$Key, [string]$Name, [array]$Criteria)
    return [pscustomobject]@{ Key = $Key; Name = $Name; Criteria = $Criteria }
}

$stageDefs = @(
    New-Stage '1' 'requirement analysis' @(
        @{ Id='summary-exists';       Kind='AUTO';  Text='summary.md exists under .harness/changes/<feature>/' },
        @{ Id='summary-sections';     Kind='AUTO';  Text='summary.md has what / why sections' },
        @{ Id='summary-fields-initial'; Kind='AUTO'; Text='summary.md records flow / loaded_skills / touched_modules and real acceptance, impact and task content' },
        @{ Id='module-commands';      Kind='AUTO';  Text='touched modules have a compile/test row in AGENTS.md (read-only; a missing row is WARN here, the hard stop is stage 3/5/7/8)' },
        @{ Id='acceptance-checkable'; Kind='HUMAN'; Text='every acceptance criterion is verifiable' }
    )
    New-Stage '2' 'solution design' @(
        @{ Id='tech-impact';   Kind='AUTO';  Text='summary.md has an impact section (modules / interfaces / tables)' },
        @{ Id='risks-listed';  Kind='AUTO';  Text='summary.md writes the main risk' },
        @{ Id='tasks-listed';  Kind='AUTO';  Text='summary.md breaks the work into tasks (<= 4h each)' },
        @{ Id='plan-reviewed'; Kind='HUMAN'; Text='the user confirmed the design direction' }
    )
    New-Stage '3' 'coding' @(
        @{ Id='summary-exists'; Kind='AUTO';  Text='summary.md exists (stage 1 product)' },
        @{ Id='compiles';       Kind='AUTO';  Text='compile / type-check command from AGENTS.md exits 0 (placeholder row -> SKIP, missing row -> BLOCKED)' },
        @{ Id='change-size';    Kind='HUMAN'; Text='change size <= 40% of touched files' }
    )
    New-Stage '4' 'static check' @(
        @{ Id='red-lines';   Kind='AUTO'; Text='staged increment is scanned when present; unstaged changes are warned about, never silently passed (-StrictWorktree turns that WARN into a FAIL); otherwise the last pre-commit scan record (missing record -> WARN)' },
        @{ Id='gate-proven'; Kind='AUTO'; Text='pre-commit and pre-merge-commit are harness hooks calling red-line-scan' }
    )
    New-Stage '5' 'test (unit + integration)' @(
        @{ Id='compiles';              Kind='AUTO';  Text='compile / type-check command from AGENTS.md exits 0 (placeholder row -> SKIP, missing row -> BLOCKED)' },
        @{ Id='verification-recorded'; Kind='AUTO';  Text='summary.md records how the change was verified' },
        @{ Id='tests-green';           Kind='AUTO';  Text='test command from AGENTS.md exits 0; zero-test output or no fresh test report is a WARN; missing/placeholder row needs test_skip_reason (WARN), otherwise BLOCKED' },
        @{ Id='coverage';              Kind='HUMAN'; Text='key logic coverage meets the project bar' },
        @{ Id='integration-evidence';  Kind='AUTO';  Text='summary.md records integration evidence or a not-applicable reason (missing field -> WARN, placeholder -> FAIL)' }
    )
    New-Stage '6' 'code review' @(
        @{ Id='review-recorded'; Kind='AUTO';  Text='summary.md has a review conclusion (record shape only; whether a reviewer was delegated is guidance, not machine-checkable)' },
        @{ Id='review-ledger';   Kind='AUTO';  Text='summary.md review table is well-formed (P0/P1 have fingerprints and evidence; record shape only)' },
        @{ Id='shortfall-listed'; Kind='AUTO'; Text='summary.md names the harness capability added (business-code work writes a none marker)' },
        @{ Id='review-report';   Kind='HUMAN'; Text='no open P0 issue' },
        @{ Id='six-dimensions';  Kind='HUMAN'; Text='all review dimensions were concluded' }
    )
    New-Stage '7' 'merge (quality gate)' @(
        @{ Id='review-p0-closed'; Kind='AUTO'; Text='no P0 is still open at merge (fix it, re-run stage 5/6, then merge)' },
        @{ Id='compiles';    Kind='AUTO';  Text='compile / type-check command from AGENTS.md exits 0 (placeholder row -> SKIP, missing row -> BLOCKED)' },
        @{ Id='tests-green'; Kind='AUTO';  Text='test command from AGENTS.md exits 0; missing/placeholder row needs test_skip_reason (WARN), otherwise BLOCKED' },
        @{ Id='red-lines';   Kind='AUTO'; Text='staged increment is scanned when present; unstaged changes are warned about, never silently passed (-StrictWorktree turns that WARN into a FAIL); otherwise the last pre-commit scan record (missing record -> WARN)' },
        @{ Id='gate-proven'; Kind='AUTO'; Text='pre-commit and pre-merge-commit are harness hooks calling red-line-scan' }
    )
    New-Stage '8' 'deploy (conditional)' @(
        @{ Id='compiles';          Kind='AUTO';  Text='compile / type-check command from AGENTS.md exits 0 before deploy (placeholder row -> SKIP, missing row -> BLOCKED)' },
        @{ Id='migrations-paired'; Kind='AUTO'; Text='db-migrations.sql and rollback.sql are paired' }
    )
    New-Stage '9' 'verify (conditional)' @(
        @{ Id='rollback-ready'; Kind='AUTO';  Text='rollback plan recorded in summary.md' },
        @{ Id='smoke-evidence'; Kind='AUTO';  Text='summary.md records smoke evidence or a not-applicable reason (missing field -> WARN, placeholder -> FAIL)' }
    )
    New-Stage '10' 'distill' @(
        @{ Id='distill-recorded'; Kind='AUTO';  Text='summary.md has a distill / lesson section' },
        @{ Id='lessons-asserted'; Kind='AUTO';  Text='every repeated lesson is promoted into a check' },
        @{ Id='open-p0-findings'; Kind='AUTO';  Text='no review finding is still open at P0 (reviews.md is refreshed by the lesson step above)' },
        @{ Id='corrections-attributed'; Kind='AUTO'; Text='corrections carry a lesson_id so they can be promoted' },
        @{ Id='summary-fields-final'; Kind='AUTO'; Text='summary.md fields are complete and valid' },
        @{ Id='skill-log'; Kind='AUTO'; Text='every loaded_skills entry has a record-skill call record; a missing whole log or an unrecorded skill is a WARN (guidance, not a block)' },
        @{ Id='checks-really-fail'; Kind='HUMAN'; Text='opened every promoted lesson check and confirmed it fails when that lesson is reintroduced' },
        @{ Id='metrics-normal';   Kind='HUMAN'; Text='no new error type left unrecorded' }
    )
)

function Get-SummaryText {
    param([string]$FeatureName)
    if (-not $FeatureName) { return $null }
    $f = Join-Path $changesRoot "$FeatureName\summary.md"
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    return (Get-Content -LiteralPath $f -Raw -Encoding UTF8)
}

# Read one ASCII field from summary.md. The pattern matches check-summary.ps1's
# Get-FieldRaw so the two gates cannot disagree about the field shape.
function Get-SummaryFieldValue {
    param([string]$FeatureName, [string]$Name)
    $summary = Get-SummaryText -FeatureName $FeatureName
    if (-not $summary) { return $null }
    $n = [regex]::Escape($Name)
    $rx = '(?m)^[ \t]*(?:[-*][ \t]+)?(?:[^\r\n:\uFF1A]*?[:\uFF1A][ \t]*`?`?)?`?`?(?<![A-Za-z0-9_\-])' + $n + ':\s*([^\r\n]*)'
    $m = [regex]::Match($summary, $rx)
    if (-not $m.Success) { return $null }
    $raw = $m.Groups[1].Value.Trim()
    $parts = @($raw -split '`' | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
    if ($parts.Count -gt 0) { return $parts[0] }
    return $raw
}

# Parse loaded_skills into individual names. This accepts both the template's
# whole-field backtick form and per-item backticks; check-summary.ps1 only reads
# the first backtick piece, so this side is deliberately more permissive (it can
# only add WARNs the other gate would miss, never hide one). Parenthesised
# explanations are dropped, and a value starting with "none" yields no names.
function Get-LoadedSkillNamesFromText {
    param([string]$Text)
    $out = New-Object System.Collections.Generic.List[string]
    if (-not $Text) { return @() }
    $m = [regex]::Match($Text, '(?m)^[ \t]*(?:[-*][ \t]+)?[^\r\n]*?(?<![A-Za-z0-9_\-])loaded_skills:[ \t]*([^\r\n]*)')
    if (-not $m.Success) { return @() }
    $raw = ($m.Groups[1].Value -split '[\uFF08(]')[0]
    $raw = ($raw -replace '[`<>]', '').Trim()
    # Match check-summary.ps1: "none" may carry an inline reason
    # ("none, because ..."), and a lone "-" means no skills.
    if ($raw -match '(?i)^none\b') { return @() }
    if ($raw -match '^-(\s|$)') { return @() }
    foreach ($part in ($raw -split '[,;\uFF0C\u3001]')) {
        $n = $part.Trim()
        if (-not $n) { continue }
        $n = ($n -split '\s+')[0]
        if ($n -match '^[A-Za-z0-9._-]+$') { $out.Add($n) }
    }
    return @($out | Select-Object -Unique)
}

# Read the record-skill JSONL and return the skills recorded for this feature.
# A malformed line is skipped (never trusted as evidence). An entry with no
# feature field (or an empty one) counts for any feature; a literal feature=none
# written by older versions does not match a named feature (same as
# check-summary.ps1's cross-check).
function Get-RecordedSkillNames {
    param([string]$LogPath, [string]$FeatureName)
    $out = New-Object System.Collections.Generic.List[string]
    if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath)) { return @() }
    foreach ($line in @([System.IO.File]::ReadAllLines($LogPath, [System.Text.Encoding]::UTF8))) {
        if (-not $line -or -not $line.Trim()) { continue }
        try {
            $entry = $line | ConvertFrom-Json
            if (-not $entry.skill) { continue }
            $feat = if ($entry.feature) { [string]$entry.feature } else { '' }
            if (-not $FeatureName -or -not $feat -or $feat -eq $FeatureName) {
                $out.Add([string]$entry.skill)
            }
        } catch { }
    }
    return @($out | Select-Object -Unique)
}

function Test-SummaryTextPlaceholder {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    return ($Text -match '<|(?i)\b(TODO|TBD)\b')
}

# Evidence values may contain "<" as a comparison ("p99 < 200ms"), so only a
# leading slot is a placeholder here. This matches check-summary's
# Test-Placeholder rather than the broader summary-text rule above.
function Test-EvidencePlaceholder {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    if ($Text.Trim() -match '^\s*<') { return $true }
    return ($Text -match '(?i)\b(TODO|TBD)\b')
}

# "A reason was written" must be a sentence, not the template's "no reason"
# token. The summary template tells projects to write "-" when a test command
# exists, so accepting "-" here meant a summary copied straight from the
# template could excuse a missing or empty test row: the fail-closed promise
# only held for projects that deleted the field instead of leaving it alone.
function Test-SkipReasonUsable {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    if (Test-SummaryTextPlaceholder $Text) { return $false }
    $t = ($Text.Trim().Trim('`').Trim()).ToLowerInvariant()
    if ($t -match '^-+$') { return $false }
    if ($t -eq 'n/a' -or $t -eq 'na' -or $t -eq 'none' -or $t -eq 'no') { return $false }
    $cnNone = [string][char]0x65E0
    $cnNa = -join @([char]0x4E0D, [char]0x9002, [char]0x7528)
    if ($t -eq $cnNone -or $t -eq $cnNa) { return $false }
    return $true
}

# Evidence fields (integration at stage 5, smoke at stage 9) are record-shape
# checks: the gate cannot verify a manual run, but it can refuse a template slot.
# A missing field only WARNs, so records written before the field existed do not
# turn red on upgrade.
function Get-EvidenceFieldResult {
    param([string]$FeatureName, [string]$Name)
    $summary = Get-SummaryText -FeatureName $FeatureName
    if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
    if (Test-InvestigationSummary -Text $summary) { return @{ Ok=$true; Detail='investigation record: evidence not required' } }
    $v = Get-SummaryFieldValue -FeatureName $FeatureName -Name $Name
    if ($null -eq $v) { return @{ Ok=$true; Warn=$true; Detail=($Name + ': not recorded (older record); add the field with the evidence or a not-applicable reason') } }
    if (Test-EvidencePlaceholder $v) { return @{ Ok=$false; Detail=($Name + ': placeholder; record the evidence path/result, or write not-applicable plus the reason') } }
    $t = ($v.Trim().Trim('`').Trim()).ToLowerInvariant()
    $cnNone = [string][char]0x65E0
    $cnNa = -join @([char]0x4E0D, [char]0x9002, [char]0x7528)
    if (($t -match '^-+$') -or $t -eq 'n/a' -or $t -eq 'na' -or $t -eq 'none' -or $t -eq $cnNone -or $t -eq $cnNa) {
        return @{ Ok=$false; Detail=($Name + ': a bare marker is not evidence; write what ran and what it returned, or a not-applicable reason') }
    }
    return @{ Ok=$true; Detail=($Name + ': ' + $v) }
}

# Split one markdown table line into raw cells. An escaped pipe (\|) belongs to
# the command, not to the table: Split('|') silently truncated it and ran a
# different command.
function Split-TableLine {
    param([string]$Line)
    $raw = @([regex]::Split($Line.Trim().Trim('|'), '(?<!\\)\|'))
    $out = @()
    foreach ($c in $raw) { $out += ($c.Trim() -replace '\\\|', '|') }
    return ,$out
}

function Test-SeparatorCells {
    param([string[]]$Cells)
    if ($Cells.Count -eq 0) { return $false }
    foreach ($c in $Cells) { if (($c.Trim()) -notmatch '^:?-{2,}:?$') { return $false } }
    return $true
}

# Finds a header cell by its exact text first, then by a unique substring.
# Searching for a substring alone used to pick a data-like header cell (one that
# merely contains the word) over the real command column. When several cells
# match a substring the header is ambiguous, so -1 is returned instead of
# guessing.
function Find-HeaderIndex {
    param([string[]]$Cells, [string[]]$Needles)
    if (-not $Cells -or -not $Needles) { return -1 }
    for ($c = 0; $c -lt $Cells.Count; $c++) {
        $cell = ([string]$Cells[$c]).Trim()
        foreach ($n in $Needles) {
            if ($n -and ($cell -ieq ([string]$n).Trim())) { return $c }
        }
    }
    $hits = @()
    for ($c = 0; $c -lt $Cells.Count; $c++) {
        $cell = ([string]$Cells[$c]).Trim()
        $hit = $false
        foreach ($n in $Needles) {
            if (-not $n) { continue }
            if ($cell.IndexOf(([string]$n), [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hit = $true; break }
        }
        if ($hit) { $hits += $c }
    }
    if ($hits.Count -eq 1) { return $hits[0] }
    return -1
}

# Purpose cells are short labels, not commands: a compile label is compile,
# while a test label with a parenthetical note mentioning compile is still only
# a test row, because the segment after dropping the parenthetical must equal a
# keyword. Whole-segment equality stops a keyword that merely appears inside a
# free-text cell from selecting that row.
function Test-PurposeMatch {
    param([string]$Purpose, [string[]]$Keywords)
    if (-not $Purpose) { return $false }
    $segments = @($Purpose -split '[/\uFF0F]')
    foreach ($s in $segments) {
        $t = $s.Trim()
        $t = ($t -replace '\s*[\uFF08(][^\uFF09)]*[\uFF09)]\s*$', '').Trim()
        if (-not $t) { continue }
        foreach ($k in $Keywords) {
            if ($k -and ($t -ieq ([string]$k).Trim())) { return $true }
        }
    }
    return $false
}

# Same marker semantics as Test-RunCommand, exposed so row selection can tell a
# placeholder from a real command before deciding whether to fall back to *.
function Test-PlaceholderCommand {
    param([object]$RawCell, [string[]]$SkipMarkers, [string[]]$SkipExact)
    if ($null -eq $RawCell) { return $true }
    $cmd = ([string]$RawCell).Trim().Trim('`').Trim()
    if ($cmd -eq '') { return $true }
    if ($cmd -match '<') { return $true }
    foreach ($e in @($SkipExact)) { if ($e -and ($cmd -eq [string]$e)) { return $true } }
    foreach ($m in @($SkipMarkers)) { if ($m -and ($cmd -match [regex]::Escape([string]$m))) { return $true } }
    return $false
}

# Parses the run-commands table. Two header shapes are accepted:
#   | purpose | command |
#   | purpose | module | command |
# The command / module / purpose columns are identified by their header text
# (keywords live in stage-gate-rules.json). A table without a header falls back
# to the second column for the command, which matches the old template wording.
# Parsing stops at a blank line so a second table in the same section cannot be
# merged into this one.
function Get-AgentsCommandTable {
    param([string]$ProjectRoot, [string[]]$SectionNames)
    $agents = Join-Path $ProjectRoot 'AGENTS.md'
    if (-not (Test-Path -LiteralPath $agents)) { return $null }
    $lines = [System.IO.File]::ReadAllLines($agents, [System.Text.Encoding]::UTF8)

    # Only rows inside the run-commands section count. Scanning every table used
    # to execute a cell from the red-line table whenever that row happened to
    # contain a keyword such as "compile".
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        # The template labels this section in bold rather than as a heading, so
        # both forms count as a section marker.
        $isSectionLine = ($lines[$i] -match '^#{2,6}[ \t]*') -or ($lines[$i] -match '^\*\*')
        if ($isSectionLine -and (Test-HasAny -Text $lines[$i] -Needles $SectionNames)) {
            $start = $i
            break
        }
    }
    if ($start -lt 0) { return $null }

    $tableIdx = @()
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^#{2,6}[ \t]*') { break }
        if ($lines[$i].Trim() -eq '') {
            if ($tableIdx.Count -gt 0) { break }
            continue
        }
        if ($lines[$i] -match '^\|') { $tableIdx += $i } else { if ($tableIdx.Count -gt 0) { break } }
    }
    if ($tableIdx.Count -eq 0) { return $null }

    $cfg = $MC
    $headerCells = $null
    $cmdIdx = -1
    $modIdx = -1
    $purposeIdx = 0
    $hasHeader = $false
    $dataFrom = $tableIdx[0]

    # A header exists only when the second table line is a separator row.
    if ($tableIdx.Count -ge 2) {
        $second = Split-TableLine $lines[$tableIdx[1]]
        if (Test-SeparatorCells -Cells $second) { $hasHeader = $true; $dataFrom = $tableIdx[1] + 1 }
    }

    $ambiguous = $false
    $purposeMissing = $false
    if ($hasHeader) {
        $headerCells = Split-TableLine $lines[$tableIdx[0]]
        $cmdIdx = Find-HeaderIndex -Cells $headerCells -Needles $cfg.commandHeader
        $modIdx = Find-HeaderIndex -Cells $headerCells -Needles $cfg.moduleHeader
        $pi = Find-HeaderIndex -Cells $headerCells -Needles $cfg.purposeHeader
        if ($pi -ge 0) { $purposeIdx = $pi } else { $purposeMissing = $true }
        if ($cmdIdx -ge 0 -and $modIdx -ge 0 -and $cmdIdx -eq $modIdx) {
            # One cell cannot be both the module and the command; keep the
            # command and stop pretending the table has a module column.
            $modIdx = -1
            $ambiguous = $true
        }
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $started = $false
    for ($i = $dataFrom; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^#{2,6}[ \t]*') { break }
        if ($lines[$i].Trim() -eq '') { if ($started) { break } else { continue } }
        if ($lines[$i] -notmatch '^\|') { if ($started) { break } else { continue } }
        $started = $true
        $cells = Split-TableLine $lines[$i]
        if (Test-SeparatorCells -Cells $cells) { continue }
        $ci = $cmdIdx
        if ($ci -lt 0) { $ci = if ($cells.Count -ge 2) { 1 } else { $cells.Count - 1 } }
        if ($ci -ge $cells.Count) { $ci = $cells.Count - 1 }
        $cmd = $cells[$ci]
        $mod = ''
        if ($hasHeader -and $modIdx -ge 0 -and $modIdx -ne $ci -and $modIdx -lt $cells.Count) {
            $mod = ([string]$cells[$modIdx]).Trim().Trim('`').Trim()
        }
        $purpose = ''
        if ($purposeIdx -ge 0 -and $purposeIdx -lt $cells.Count) { $purpose = $cells[$purposeIdx] }
        $rows.Add([pscustomobject]@{ Line = $lines[$i]; Cells = $cells; Module = $mod; Command = $cmd; Purpose = $purpose })
    }

    $hasModule = ($hasHeader -and $modIdx -ge 0)
    return [pscustomobject]@{
        HasHeader       = $hasHeader
        HasModuleColumn = $hasModule
        HeaderAmbiguous = $ambiguous
        PurposeMissing  = $purposeMissing
        CommandIndex    = $cmdIdx
        ModuleIndex     = $modIdx
        PurposeIndex    = $purposeIdx
        HeaderCells     = $headerCells
        Rows            = $rows
    }
}

function Test-IsAllModule {
    param([string]$Module)
    if (-not $Module) { return $false }
    $v = $Module.Trim()
    foreach ($a in $MC.allModules) { if ($v -eq [string]$a) { return $true } }
    return $false
}

# Reads touched_modules from summary.md. Only a field line counts: after an
# optional list bullet the line must start with the field itself (English name
# or the configured Chinese label), so a prose sentence that merely mentions
# the word is not treated as the declaration. Accepted shapes: the bare field,
# the Chinese label, the backticked field, and the template's labelled bullet
# that repeats the English field after the Chinese label.
# Every token drops a trailing parenthetical note and a trailing dot, so an
# annotated or punctuated module name still resolves to the module. A none
# marker means "no module"; names keep their case and dashes.
function Get-TouchedModules {
    param([string]$FeatureName)
    $text = Get-SummaryText -FeatureName $FeatureName
    if (-not $text) { return @() }
    $rx = '(?m)^[ \t]*(?:[-*][ \t]+)?(?:\u89E6\u53CA\u6A21\u5757[ \t]*[:\uFF1A][ \t]*`?touched_modules`?[ \t]*[:\uFF1A]|`?touched_modules`?[ \t]*[:\uFF1A]|\u89E6\u53CA\u6A21\u5757[ \t]*[:\uFF1A])[ \t]*([^\r\n]*)'
    $m = [regex]::Match($text, $rx)
    if (-not $m.Success) { return @() }
    $tokens = @($m.Groups[1].Value -split '[,\uFF0C\u3001\s]+' | ForEach-Object { $_.Trim().Trim('`').Trim() } | Where-Object { $_ })
    $out = @()
    foreach ($t in $tokens) {
        $name = ($t -replace '\s*[\uFF08(][^\uFF09)]*[\uFF09)]\s*$', '').Trim()
        $name = $name -replace '\.$', ''
        $name = $name.Trim()
        if (-not $name) { continue }
        $isNone = $false
        foreach ($n in $MC.noneMarkers) { if ($name -eq [string]$n) { $isNone = $true; break } }
        if (-not $isNone) { $out += $name }
    }
    return $out
}

# Provenance of touched_modules. "plan" means harness-start prefilled the list
# from the plan's keyword hits; the module names are a guess, not a decision.
# Only a missing module command is downgraded for that case -- a command that
# really ran and failed must still block.
function Get-TouchedModulesSource {
    param([string]$FeatureName)
    $text = Get-SummaryText -FeatureName $FeatureName
    if (-not $text) { return 'manual' }
    $m = [regex]::Match($text, '(?m)^[^\r\n]*touched_modules_source[ \t]*[:\uFF1A][ \t]*`?([A-Za-z]+)`?')
    if ($m.Success) { return $m.Groups[1].Value.ToLowerInvariant() }
    return 'manual'
}

function Add-PlanModuleGapWarn {
    param($Result, [string]$FeatureName)
    if (-not $Result.Ok -and $Result.ModuleGap -and (Get-TouchedModulesSource -FeatureName $FeatureName) -eq 'plan') {
        return @{ Ok=$true; Ran=$false; Found=$true; Warn=$true; Detail='module rows missing for plan-suggested modules; confirm touched_modules or pass -Modules, then re-run this stage' }
    }
    return $Result
}

# Capture git stdout as UTF-8 through .NET. `& git` would decode with the console
# encoding (GBK on a zh-CN host), which corrupts a diff that contains Chinese.
function Get-GitUtf8Output {
    param([string]$ProjectRoot, [string[]]$GitArgs)
    $gitExe = (Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $gitExe) { $gitExe = 'git' }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $gitExe
        $psi.Arguments = '-C "' + $ProjectRoot + '" ' + ($GitArgs -join ' ')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        # Redirect and close stdin: outside a repo `git diff` falls into
        # --no-index mode and may wait for input on an inherited pipe. Closing
        # stdin keeps every probe non-interactive.
        $psi.RedirectStandardInput = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { }
        $out = $proc.StandardOutput.ReadToEnd()
        $null = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()
        return @{ Text = $out; Code = $proc.ExitCode }
    } catch {
        return @{ Text = ''; Code = 1 }
    }
}

# Stage 4/7 must judge THIS increment. A gate.jsonl scan belongs to a commit, so
# an uncommitted violation could still be called OPEN. When there are staged
# changes the scanner runs on the staged -U0 diff. A mixed tree (staged plus
# unstaged changes) must not report PASS on the staged half alone: the unstaged
# half is named as a WARN with the `git add` next step. When only the worktree is
# dirty the check warns and asks for `git add` as well. With a clean tree the
# historical record is the only evidence, and a missing record is a WARN (not
# FAIL): a new task legitimately has nothing to scan yet.
# -StrictWorktree is about business changes. A project with harnessTracked:false
# keeps AGENTS.md / scripts / .harness untracked on purpose, and .harness/metrics
# churns on every scan; counting those made strict mode red for unrelated files.
function Test-HarnessOwnedPath {
    param([string]$Rel, [bool]$HarnessTracked = $true)
    if (-not $Rel) { return $false }
    $p = $Rel.Replace('\', '/').ToLowerInvariant()
    if ($p -eq 'agents.md') { return $true }
    foreach ($d in @('.harness/', '.trae/', '.claude/', '.agents/', '.codebuddy/')) {
        if ($p.StartsWith($d)) { return $true }
    }
    # scripts/ is harness-owned only when the project declared a local harness;
    # in a tracked project a business script there must still be scanned.
    if (-not $HarnessTracked -and $p.StartsWith('scripts/')) { return $true }
    return $false
}

function Invoke-IncrementalRedLineScan {
    param([string]$ProjectRoot, [switch]$Strict)
    $scanner = Join-Path $ProjectRoot 'scripts\red-line-scan.ps1'
    if (-not (Test-Path -LiteralPath $scanner)) {
        return @{ Ok=$false; Detail='scripts\red-line-scan.ps1 is missing; the red-line gate cannot run' }
    }
    # Outside a work tree, `git diff` is `--no-index` and can block on stdin;
    # there is also nothing to scan. Treat it as "no uncommitted changes".
    $inside = (Get-GitUtf8Output -ProjectRoot $ProjectRoot -GitArgs @('rev-parse', '--is-inside-work-tree')).Text.Trim()
    if ($inside -ne 'true') { return @{ Ok=$null } }
    # A local harness (harnessTracked:false) declares scripts/ as its own; a
    # tracked project keeps scripts/ in the business set.
    $harnessTracked = $true
    $reqPath = Join-Path $ProjectRoot 'scripts\harness-required.json'
    if (Test-Path -LiteralPath $reqPath) {
        try {
            $req = (Get-Content -LiteralPath $reqPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($req.PSObject.Properties['harnessTracked'] -and $req.harnessTracked -eq $false) { $harnessTracked = $false }
        } catch { }
    }
    # core.quotePath=false keeps non-ASCII paths plain; the quoted form starts
    # with a quote and breaks the prefix filter (Chinese feature directories).
    $stagedText = (Get-GitUtf8Output -ProjectRoot $ProjectRoot -GitArgs @('-c', 'core.quotePath=false', 'diff', '--cached', '--name-only', '--diff-filter=ACMR')).Text
    $unstagedText = (Get-GitUtf8Output -ProjectRoot $ProjectRoot -GitArgs @('-c', 'core.quotePath=false', 'diff', '--name-only', '--diff-filter=ACMR')).Text
    $staged = @($stagedText -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $unstaged = @($unstagedText -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    # Strict mode means "the whole worktree is covered". git diff omits untracked
    # files, so they are collected only when the caller opted in; the default
    # path keeps its old WARN-only shape.
    $untracked = @()
    if ($Strict) {
        $untrackedText = (Get-GitUtf8Output -ProjectRoot $ProjectRoot -GitArgs @('-c', 'core.quotePath=false', 'ls-files', '--others', '--exclude-standard')).Text
        $untracked = @($untrackedText -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    # Default keeps the old shape (unstaged tracked files only). Strict widens to
    # untracked business files but ignores harness-owned paths, so a local
    # harness (harnessTracked:false) does not make the switch permanently red.
    $gap = @($unstaged)
    if ($Strict) {
        $gap = @((@($unstaged) + @($untracked)) | Where-Object { $_ -and -not (Test-HarnessOwnedPath -Rel $_ -HarnessTracked $harnessTracked) } | Select-Object -Unique)
    }
    if ($staged.Count -eq 0 -and $gap.Count -eq 0) { return @{ Ok=$null } }
    # Strict FAIL text is a task book: what was not scanned, the exact files, and
    # the command to re-run after git add.
    $gapDetail = ''
    if ($gap.Count -gt 0) {
        $shown = @($gap | Select-Object -First 10)
        $more = if ($gap.Count -gt $shown.Count) { ' (+' + ($gap.Count - $shown.Count) + ' more)' } else { '' }
        $gateScript = Join-Path $ProjectRoot 'scripts\stage-gate.ps1'
        $rerun = 'rerun: ' + $PS + ' -NoProfile -ExecutionPolicy Bypass -File "' + $gateScript + '" -Root "' + $ProjectRoot + '"'
        if ($Stage) { $rerun += ' -Stage ' + $Stage } else { $rerun += ' -All' }
        if ($Feature) { $rerun += ' -Feature ' + $Feature }
        $rerun += ' -StrictWorktree'
        $gapDetail = ('unstaged / untracked file(s) NOT scanned: ' + ($shown -join ', ') + $more + '; run git add so stage 4/7 judges the whole change; ' + $rerun)
    }
    if ($staged.Count -eq 0) {
        if ($Strict) { return @{ Ok=$false; Detail=$gapDetail } }
        return @{ Ok=$true; Warn=$true; Detail='working tree has unstaged changes; stage them (git add) so the incremental scan covers them' }
    }
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        $diffText = (Get-GitUtf8Output -ProjectRoot $ProjectRoot -GitArgs @('diff', '--cached', '-U0', '--diff-filter=ACMR', '--no-color')).Text
        [System.IO.File]::WriteAllText($tmp, ($diffText + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        $psHost = if (Get-Command powershell -ErrorAction SilentlyContinue) { 'powershell' } else { 'pwsh' }
        $out = @(& $psHost -NoProfile -ExecutionPolicy Bypass -File $scanner -Root $ProjectRoot -DiffFile $tmp 2>&1)
        $code = $LASTEXITCODE
        if ($code -eq 0) {
            # The staged half passed. The scanner reads the index blob on purpose,
            # so an unstaged diff cannot be judged against it; say so instead of
            # letting "staged clean + worktree dirty" look like a full PASS.
            if ($gap.Count -gt 0) {
                if ($Strict) { return @{ Ok=$false; Detail=('incremental scan passed (staged diff); ' + $gapDetail) } }
                return @{ Ok=$true; Warn=$true; Detail=('incremental scan passed (staged diff); ' + [string]$unstaged.Count + ' unstaged file(s) are NOT scanned: run git add so stage 4/7 judges the whole change') }
            }
            return @{ Ok=$true; Detail='incremental scan passed (staged diff)' }
        }
        # Keep the scanner's task book: the FAIL line alone hides which mode ran,
        # how many added lines were judged, and the exact command to reproduce.
        # Without this the agent has to run the scanner a second time by hand.
        $first = @($out | Where-Object { $_ -match '\[FAIL\]' } | Select-Object -First 1)
        $modeLine = @($out | Where-Object { $_ -match '^\s*scan mode\s*:' } | Select-Object -First 1)
        $addedLine = @($out | Where-Object { $_ -match '^\s*added lines\s*:' } | Select-Object -First 1)
        $rerun = 'git -C "' + $ProjectRoot + '" diff --cached -U0 --diff-filter=ACMR --no-color | ' + $psHost + ' -NoProfile -ExecutionPolicy Bypass -File "' + $scanner + '" -Root "' + $ProjectRoot + '" -DiffFromStdin'
        $detail = if ($first) { ([string]$first).Trim() } else { 'incremental scan failed' }
        if ($modeLine.Count -gt 0) { $detail += '; ' + ([string]$modeLine[0]).Trim() }
        if ($addedLine.Count -gt 0) { $detail += '; ' + ([string]$addedLine[0]).Trim() }
        $detail += '; rerun: ' + $rerun
        return @{ Ok=$false; Detail=('incremental scan failed: ' + $detail) }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# Copies a cached command result before decorating its detail: Test-RunCommand
# hands back the same hashtable for a repeated command, and a hint appended in
# place would leak into the next criterion that reuses that command.
function Copy-RunResult {
    param($Result)
    return @{ Ok = $Result.Ok; Ran = $Result.Ran; Found = $Result.Found; Warn = $Result.Warn; Detail = [string]$Result.Detail }
}

# Adds the configuration / header hints to a detail string. A gate that quietly
# fell back to built-in header names looks identical to a correctly configured
# one; naming it is what makes the drift visible.
function Add-TableHints {
    param($Result, $Table)
    $extra = @()
    if ($script:moduleConfigFallback) { $extra += '[HINT] moduleCommands config missing; built-in header names used' }
    if ($Table -and $Table.HeaderAmbiguous) {
        $extra += '[HINT] header ambiguity: module and command columns resolved to the same cell; the module column is ignored'
    }
    if ($Table -and $Table.PurposeMissing) {
        $col = [int]$Table.PurposeIndex + 1
        $extra += ('[HINT] purpose column not found; used column ' + $col)
    }
    if ($extra.Count -gt 0) {
        $d = [string]$Result.Detail
        if ($d) { $Result.Detail = $d + ' ; ' + ($extra -join ' ; ') } else { $Result.Detail = ($extra -join ' ; ') }
    }
    return $Result
}

# Runs the compile / test command set for the touched modules.
#   no matching row                 -> FAIL (missing row)
#   table has a module column       -> per-module row or *; a module without one -> FAIL
#   module column, no touched items -> * rows only; without one the declaration is
#                                      empty, which is a gap, not a default module
#   table without a module column   -> first row (old behaviour), plus a WARN in
#                                      the detail when modules are touched (still Ok)
# A selected placeholder / not-applicable row makes the whole set a SKIP: one
# module left unmeasured must never be summarised as PASS. Commands are cached
# so -All does not run the same command twice, and rows sharing a command are
# deduplicated with every benefiting module named in the label.
function Test-RunCommandSet {
    param([string]$ProjectRoot, [string]$FeatureName, [string[]]$Keywords, [string[]]$SkipMarkers, [string[]]$SkipExact, [switch]$TestLike)
    $table = Get-AgentsCommandTable -ProjectRoot $ProjectRoot -SectionNames $RULES.agentsCommandSection
    $matched = @()
    if ($table) { $matched = @($table.Rows | Where-Object { Test-PurposeMatch -Purpose $_.Purpose -Keywords $Keywords }) }
    if ($matched.Count -eq 0) {
        $noRow = @{ Ok=$false; Ran=$false; Found=$false; Detail='AGENTS.md run-commands table has no such row (add a measured command, or mark it not-applicable)' }
        return (Add-TableHints -Result $noRow -Table $table)
    }
    $touched = @(Get-TouchedModules -FeatureName $FeatureName)

    if (-not $table.HasModuleColumn) {
        $r = Copy-RunResult (Test-RunCommand -ProjectRoot $ProjectRoot -RawCell $matched[0].Command -SkipMarkers $SkipMarkers -SkipExact $SkipExact -TestLike:$TestLike)
        if ($touched.Count -gt 0) {
            $warn = [string]::Format([string](Get-McMessage 'singleCommandWarn' 'single command; add a module column to cover: {0}'), ($touched -join ', '))
            $r.Detail = ((('' + $r.Detail) + ' ; ' + $warn))
        }
        return (Add-TableHints -Result $r -Table $table)
    }

    $starRows = @($matched | Where-Object { Test-IsAllModule $_.Module })
    $selected = New-Object System.Collections.Generic.List[object]
    if ($touched.Count -eq 0) {
        if ($starRows.Count -gt 0) {
            foreach ($row in $starRows) { $selected.Add($row) }
        } else {
            # No touched module and no default row: running the first module row
            # would compile module-a only and call a module-b change PASS.
            # Found=$false (not $true) on purpose: with Ran/Found both true this
            # result was a hard FAIL that no documented reason could excuse, so a
            # docs-only change declaring touched_modules: none was blocked even
            # after writing test_skip_reason. Now it behaves like any other gap:
            # a recorded reason turns it into WARN, no reason stays FAIL.
            $msg = Get-McMessage 'emptyTouchedModules' 'table has a module column but touched_modules is empty/none; list the touched modules in summary.md (or add a * row)'
            return (Add-TableHints -Result @{ Ok=$false; Ran=$false; Found=$false; EmptyModules=$true; ModuleGap=$true; Detail=$msg } -Table $table)
        }
    } else {
        $missing = @()
        foreach ($mod in $touched) {
            $hit = @($matched | Where-Object { $_.Module -and (($_.Module.Trim()) -eq $mod) })
            if ($hit.Count -gt 0) {
                $row = $hit[0]
                # A placeholder exact row must not shadow a real * row: the
                # module would look covered while nothing ran for it.
                if ((Test-PlaceholderCommand -RawCell $row.Command -SkipMarkers $SkipMarkers -SkipExact $SkipExact) -and $starRows.Count -gt 0) {
                    $selected.Add($starRows[0])
                } else {
                    $selected.Add($row)
                }
                continue
            }
            if ($starRows.Count -gt 0) { $selected.Add($starRows[0]); continue }
            $missing += $mod
        }
        if ($missing.Count -gt 0) {
            $tmpl = Get-McMessage 'missingModuleRow' 'no compile/test command for module {0}; add a row or *; check the name against .harness/modules/ cards'
            $details = @($missing | ForEach-Object { [string]::Format([string]$tmpl, $_) }) -join '; '
            return (Add-TableHints -Result @{ Ok=$false; Ran=$true; Found=$true; ModuleGap=$true; Detail=$details } -Table $table)
        }
    }

    # The same command declared for two modules must run once, and its label must
    # name every module it covers.
    $groups = New-Object System.Collections.Generic.List[object]
    $byCommand = @{}
    foreach ($row in $selected) {
        $key = [string]$row.Command
        $mod = if ($row.Module) { $row.Module.Trim() } else { '' }
        if ($byCommand.ContainsKey($key)) {
            $g = $byCommand[$key]
            if ($mod -and ($g.Modules -notcontains $mod)) { $g.Modules.Add($mod) }
            continue
        }
        $g = [pscustomobject]@{ Command = $key; Modules = (New-Object System.Collections.Generic.List[string]) }
        if ($mod) { $g.Modules.Add($mod) }
        $byCommand[$key] = $g
        $groups.Add($g)
    }

    $labels = @()
    $failed = $null
    $hasSkip = $false
    $warnDetail = ''
    foreach ($g in $groups) {
        $label = if ($g.Modules.Count -gt 0) { (($g.Modules -join '+') + ': ' + $g.Command) } else { [string]$g.Command }
        $r = Test-RunCommand -ProjectRoot $ProjectRoot -RawCell $g.Command -SkipMarkers $SkipMarkers -SkipExact $SkipExact -TestLike:$TestLike
        if ($r.Ran -eq $false -and $r.Found -eq $true) {
            $hasSkip = $true
            $labels += ('SKIP ' + $label)
            continue
        }
        if (-not $r.Ok) { $failed = ($label + ' -> ' + $r.Detail); break }
        if ($r.Warn -and -not $warnDetail) { $warnDetail = [string]$r.Detail }
        $labels += $label
    }
    if ($failed) {
        return (Add-TableHints -Result @{ Ok=$false; Ran=$true; Found=$true; Detail=('module command failed: ' + $failed) } -Table $table)
    }
    if ($hasSkip) {
        return (Add-TableHints -Result @{ Ok=$false; Ran=$false; Found=$true; Detail=('placeholder or not-applicable marker: ' + ($labels -join ', ')) } -Table $table)
    }
    if ($warnDetail) {
        return (Add-TableHints -Result @{ Ok=$true; Ran=$true; Found=$true; Warn=$true; Detail=('modules ok: ' + ($labels -join ', ') + ' ; ' + $warnDetail) } -Table $table)
    }
    return (Add-TableHints -Result @{ Ok=$true; Ran=$true; Found=$true; Detail=('modules ok: ' + ($labels -join ', ')) } -Table $table)
}

# A test command that exits 0 can still have run zero tests. Two signals count:
# an explicit zero-test line in the output, and - for JVM runners that print
# nothing under -q - the absence of a report file written by this run. Both are
# WARN, never FAIL: a project may legitimately have no tests, and a custom
# report directory must not turn into a hard stop.
function Get-NoTestsMarker {
    param([string]$Text)
    if (-not $Text) { return '' }
    foreach ($pat in @($RULES.noTestsPatterns)) {
        if (-not $pat) { continue }
        $m = [regex]::Match($Text, [string]$pat)
        if ($m.Success) { return $m.Value.Trim() }
    }
    return ''
}

function Test-FreshTestReport {
    param([string]$ProjectRoot, [datetime]$Since)
    $ev = $RULES.testEvidence
    if (-not $ev) { return $true }
    $glob = if ($ev.reportGlob) { [string]$ev.reportGlob } else { 'TEST-*.xml' }
    $rels = @($ev.reportDirs | Where-Object { $_ })
    if ($rels.Count -eq 0) { return $true }
    # Root plus two directory levels covers flat Maven/Gradle modules and the
    # common services/<name> layout. Heavy trees are pruned so a node_modules
    # checkout cannot make this scan expensive.
    $heavy = @('.git', 'node_modules', '.idea', '.vscode')
    $bases = New-Object System.Collections.Generic.List[string]
    $bases.Add($ProjectRoot)
    $level1 = @(Get-ChildItem -LiteralPath $ProjectRoot -Directory -ErrorAction SilentlyContinue |
                Where-Object { $heavy -notcontains $_.Name })
    foreach ($d in $level1) { $bases.Add($d.FullName) }
    foreach ($d in $level1) {
        foreach ($c in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue |
                         Where-Object { $heavy -notcontains $_.Name })) {
            $bases.Add($c.FullName)
        }
    }
    $since = $Since.AddSeconds(-3)
    foreach ($b in $bases) {
        foreach ($rel in $rels) {
            $dir = Join-Path $b ([string]$rel)
            if (-not (Test-Path -LiteralPath $dir)) { continue }
            $hit = @(Get-ChildItem -LiteralPath $dir -Filter $glob -File -ErrorAction SilentlyContinue |
                     Where-Object { $_.LastWriteTime -ge $since } | Select-Object -First 1)
            if ($hit.Count -gt 0) { return $true }
        }
    }
    return $false
}

function Get-NoTestEvidence {
    param([string]$ProjectRoot, [string]$Command, [string]$Output)
    $ev = $RULES.testEvidence
    $isJvmTest = $false
    if ($ev -and ($Command -match [string]$ev.jvmCommandPattern) -and ($Command -match [string]$ev.jvmTestVerbPattern)) { $isJvmTest = $true }
    $fresh = $false
    if ($isJvmTest) { $fresh = Test-FreshTestReport -ProjectRoot $ProjectRoot -Since $script:runStartedAt }
    $hit = Get-NoTestsMarker -Text $Output
    if ($hit) {
        # Surefire prints "Tests run: 0" for an empty test class and "No tests
        # to run" for an empty module; a report written by this same run proves
        # other tests did execute, so that output must not turn green into WARN.
        if ($isJvmTest -and $fresh) { return '' }
        # Go prints one "[no test files]" line per testless package; an "ok pkg"
        # line proves other packages ran tests in the same invocation.
        if ($hit -match '^\[no test files\]$' -and ($Output -match '(?m)^ok\s+\S+')) { return '' }
        return ('no test ran (' + $hit + ')')
    }
    if ($isJvmTest -and -not $fresh) { return 'no fresh test report was found under target/surefire-reports, target/failsafe-reports or build/test-results' }
    return ''
}

function Test-RunCommand {
    # [object], not [string]: PowerShell coerces "no output" ($null) to '' when
    # binding to [string], which made a MISSING table row look like an EMPTY
    # cell and turned the promised FAIL into a SKIP.
    param([string]$ProjectRoot, [object]$RawCell, [string[]]$SkipMarkers, [string[]]$SkipExact, [switch]$TestLike)
    # Tri-state, not boolean:
    #   Found=$false              -> the table has no such row: FAIL (declare it)
    #   Found=$true, Ran=$false   -> placeholder / not-applicable marker: SKIP
    #   Ran=$true                 -> the command really ran; exit code decides
    # SKIP is printed as SKIP and counted separately, so "not checked" never looks
    # like "passed"; a missing row is a configuration gap, not a free pass.
    if ($null -eq $RawCell) {
        return @{ Ok = $false; Ran = $false; Found = $false; Detail = 'AGENTS.md run-commands table has no such row (add a measured command, or mark it not-applicable)' }
    }
    $cmd = ([string]$RawCell).Trim().Trim('`').Trim()
    # Marker semantics live in Test-PlaceholderCommand so row selection and
    # execution cannot disagree about what counts as a placeholder.
    if (Test-PlaceholderCommand -RawCell $RawCell -SkipMarkers $SkipMarkers -SkipExact $SkipExact) {
        return @{ Ok = $false; Ran = $false; Found = $true; Detail = "row is a placeholder or not-applicable marker: $RawCell" }
    }
    # Same command, same answer: -All would otherwise compile and test four times.
    # A test row is cached separately because its zero-test verdict is not the
    # compile verdict for the same command text.
    $cacheKey = if ($TestLike) { 'test|' + $cmd } else { $cmd }
    if ($script:cmdCache.ContainsKey($cacheKey)) { return $script:cmdCache[$cacheKey] }
    # The command belongs to the project, so it must run in the project root;
    # without this, -Root <path> ran the build in the caller's directory.
    Push-Location -LiteralPath $rootPath
    try {
        $out  = & $PS -NoProfile -ExecutionPolicy Bypass -Command $cmd 2>&1 | Out-String
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    if ($code -eq 0) {
        $res = @{ Ok = $true; Ran = $true; Found = $true; Detail = "$cmd -> exit 0" }
        if ($TestLike) {
            $gap = Get-NoTestEvidence -ProjectRoot $ProjectRoot -Command $cmd -Output $out
            if ($gap) {
                $res.Warn = $true
                $res.Detail = "$cmd -> exit 0, but $gap; add tests, or record test_skip_reason if this project is meant to have none"
            }
        }
    } else {
        $script:lastFailedCmd = $cmd
        # A module-scoped command that fails because of an unrelated module's
        # infrastructure (fixture, fork crash, env) is not this feature's fault.
        # The summary may own that judgement explicitly via test_skip_reason;
        # without a reason the failure still blocks (fail-closed default).
        $tail = ($out -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 2) -join ' / '
        $res = @{ Ok = $false; Ran = $true; Found = $true; Detail = "$cmd -> exit $code ; $tail" }
    }
    $script:cmdCache[$cacheKey] = $res
    return $res
}

# Map a failed module command to the module it belongs to, then let the summary
# accept it with a reason. Only commands scoped to modules (not a single unscoped
# command) can be excused: a whole-tree command failing means the tree is red.
function Test-UnrelatedModuleFailure {
    param([string]$FeatureName, [string]$ProjectRoot, [string[]]$Keywords, [string[]]$SkipMarkers, [string[]]$SkipExact)
    $table = Get-AgentsCommandTable -ProjectRoot $ProjectRoot -SectionNames $RULES.agentsCommandSection
    if (-not $table -or -not $table.HasModuleColumn) { return $null }
    $matched = @($table.Rows | Where-Object { Test-PurposeMatch -Purpose $_.Purpose -Keywords $Keywords })
    if ($matched.Count -eq 0) { return $null }
    $touched = @(Get-TouchedModules -FeatureName $FeatureName)
    if ($touched.Count -eq 0) { return $null }
    foreach ($mod in $touched) {
        $hit = @($matched | Where-Object { $_.Module -and (($_.Module.Trim()) -eq $mod) })
        if ($hit.Count -eq 0) { continue }
        $cmd = ([string]$hit[0].Command).Trim().Trim('`').Trim()
        if ($cmd -and ($script:lastFailedCmd -eq $cmd)) { return $mod }
    }
    return $null
}

$script:lastFailedCmd = ''

$script:cmdCache = @{}

# Field-level exit check. Kept in its own script so stage-gate, pre-commit and
# verify-harness all use the same rules instead of three drifting regexes.
function Test-SummaryFields {
    param([string]$FeatureName, [string]$ProjectRoot, [string]$GateStage)
    if (-not $FeatureName) { return @{ Ok = $false; Detail = 'no -Feature given' } }
    $check = Join-Path $ProjectRoot 'scripts\check-summary.ps1'
    if (-not (Test-Path -LiteralPath $check)) {
        return @{ Ok = $false; Detail = 'missing scripts\check-summary.ps1' }
    }
    $out = & $PS -NoProfile -ExecutionPolicy Bypass -File $check -Root $ProjectRoot -Feature $FeatureName -Stage $GateStage 2>&1
    $code = $LASTEXITCODE
    if ($code -eq 0) { return @{ Ok = $true; Detail = (@($out) | Select-Object -Last 1) } }
    $first = @($out | Where-Object { $_ -match 'FAIL' } | Select-Object -First 1)
    return @{ Ok = $false; Detail = [string]$first }
}

function Test-HasAny {
    param([string]$Text, [string[]]$Needles)
    foreach ($n in $Needles) { if ($Text -match [regex]::Escape($n)) { return $true } }
    return $false
}

# A read-only investigation is declared by record_kind + flow L1. It has no
# change to describe, so the change-oriented stage 2 criteria are satisfied by
# the declaration itself; any other summary still has to write them.
function Test-InvestigationSummary {
    param([string]$Text)
    if (-not $Text) { return $false }
    $kind = [regex]::Match($Text, '(?m)(?<![A-Za-z0-9_\-])record_kind:\s*`?([A-Za-z][A-Za-z-]*)')
    if (-not $kind.Success -or $kind.Groups[1].Value -ine 'investigation') { return $false }
    $flow = [regex]::Match($Text, '(?m)(?<![A-Za-z0-9_\-])flow:\s*`?\s*(L[0-3])')
    return ($flow.Success -and $flow.Groups[1].Value -eq 'L1')
}

# A section counts only when it exists as a heading. A passing mention in prose
# ("risk: low", "reviewed already") used to satisfy the gate without the section
# being written. Body truth is the reviewer's job; structure is this gate's job.
function Test-SectionHeading {
    param([string]$Text, [string[]]$Needles)
    foreach ($n in $Needles) {
        if ($Text -match ('(?m)^#{2,6}[ \t]*' + [regex]::Escape($n))) { return $true }
    }
    return $false
}

# Body of a heading section, up to the next heading. Needed where the section
# must carry a conclusion, not just a title.
function Get-SectionBody {
    param([string]$Text, [string[]]$Needles)
    foreach ($n in $Needles) {
        $rx = '(?ms)^#{2,6}[ \t]*' + [regex]::Escape($n) + '[ \t]*\r?\n(.*?)(?=\r?\n#{2,6}[ \t]|\z)'
        $m = [regex]::Match($Text, $rx)
        if ($m.Success) { return $m.Groups[1].Value }
    }
    return $null
}

function Test-Criterion {
    param($Criterion, [string]$FeatureName, [string]$ProjectRoot, [switch]$StrictWorktree)

    $summary = Get-SummaryText -FeatureName $FeatureName
    $S = $RULES.summarySections
    $M = $RULES.messages

    switch ($Criterion.Id) {
        'summary-exists' {
            if (-not $FeatureName) { return @{ Ok=$false; Detail=$M.noFeature } }
            if ($summary) { return @{ Ok=$true; Detail=$M.summaryFound } }
            return @{ Ok=$false; Detail="missing .harness/changes/$FeatureName/summary.md" }
        }
        'summary-sections' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            # Keywords for one criterion are OR-ed (stage-gate-rules.json). Requiring
            # both requirement keywords blocked a summary that states the why inside
            # the overview paragraph, which the template explicitly allows.
            if (Test-HasAny -Text $summary -Needles $S.requirement) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail="$($M.missingSections): $($S.requirement -join ', ')" }
        }
        'summary-fields-initial' {
            return Test-SummaryFields -FeatureName $FeatureName -ProjectRoot $ProjectRoot -GateStage 'initial'
        }
        'module-commands' {
            # Early warning, never a hard stop: stage 1 must stay able to create
            # the record (harness-start exits non-zero on FAIL), and running the
            # real commands here would contradict "stage 1 compiles nothing".
            # This only reads the AGENTS.md table; stage 3/5/7/8 owns the FAIL.
            if (-not $summary) { return @{ Ok=$true; Detail='no summary.md yet' } }
            if (Test-InvestigationSummary -Text $summary) { return @{ Ok=$true; Detail='investigation record: module commands not required' } }
            $touched = @(Get-TouchedModules -FeatureName $FeatureName)
            $table = Get-AgentsCommandTable -ProjectRoot $ProjectRoot -SectionNames $RULES.agentsCommandSection
            if (-not $table -or $table.Rows.Count -eq 0) {
                return @{ Ok=$true; Warn=$true; Detail='AGENTS.md has no run-commands table yet; the compile/test gate will block at stage 3/5' }
            }
            if (-not $table.HasModuleColumn) {
                return @{ Ok=$true; Warn=$true; Detail='single command row (no module column); per-module coverage starts at stage 3/5' }
            }
            # Only compile/test rows count, and a placeholder row is not coverage:
            # stage 5 treats "<...>" as SKIP/FAIL, so accepting it here would be a
            # stage 1 PASS that stage 5 immediately contradicts.
            $keywords = @(@($RULES.agentsCommandPurpose.compile) + @($RULES.agentsCommandPurpose.test))
            $rows = @($table.Rows | Where-Object {
                (Test-PurposeMatch -Purpose $_.Purpose -Keywords $keywords) -and
                -not (Test-PlaceholderCommand -RawCell $_.Command -SkipMarkers $RULES.commandSkipMarkers -SkipExact $RULES.commandSkipExact)
            })
            if ($rows.Count -eq 0) {
                return @{ Ok=$true; Warn=$true; Detail='no real compile/test rows in AGENTS.md; the hard stop is stage 3/5' }
            }
            $star = @($rows | Where-Object { Test-IsAllModule $_.Module })
            if ($touched.Count -eq 0) {
                if ($star.Count -gt 0) { return @{ Ok=$true; Detail='no touched modules; the * default row covers stage 5' } }
                # Same input stage 5 blocks on: surface it early without blocking.
                return @{ Ok=$true; Warn=$true; Detail='touched_modules is empty/none and the table has no * row; stage 5 will block' }
            }
            $missing = @()
            foreach ($mod in $touched) {
                $hit = @($rows | Where-Object { $_.Module -and (($_.Module.Trim()) -eq $mod) })
                if ($hit.Count -eq 0 -and $star.Count -eq 0) { $missing += $mod }
            }
            if ($missing.Count -gt 0) {
                return @{ Ok=$true; Warn=$true; Detail=("no compile/test row for module(s): " + ($missing -join ', ') + " -- add a row or * in AGENTS.md before stage 3/5") }
            }
            return @{ Ok=$true; Detail='every touched module has a command row (or a * default)' }
        }
        'summary-fields-final' {
            return Test-SummaryFields -FeatureName $FeatureName -ProjectRoot $ProjectRoot -GateStage 'final'
        }
        'tech-impact' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-InvestigationSummary -Text $summary) { return @{ Ok=$true; Detail='investigation record: change list not required' } }
            if (Test-SectionHeading -Text $summary -Needles $S.techImpact) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no technical change list' }
        }
        'risks-listed' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-InvestigationSummary -Text $summary) { return @{ Ok=$true; Detail='investigation record: risk section not required' } }
            if (Test-SectionHeading -Text $summary -Needles $S.risk) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no risk section' }
        }
        'tasks-listed' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-InvestigationSummary -Text $summary) { return @{ Ok=$true; Detail='investigation record: task breakdown not required' } }
            if (Test-SectionHeading -Text $summary -Needles $S.tasks) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no task breakdown table' }
        }
        'rollback-ready' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-SectionHeading -Text $summary -Needles $S.rollback) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no rollback section' }
        }
        'verification-recorded' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-SectionHeading -Text $summary -Needles $S.verification) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no verification section (how was it verified)' }
        }
        'review-recorded' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-SectionHeading -Text $summary -Needles $S.review) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no review conclusion section' }
        }
        'review-ledger' {
            # Delegated to check-summary -Stage review: the review stage allows a
            # row that is not fixed yet, final decides whether every P0/P1 closes.
            return Test-SummaryFields -FeatureName $FeatureName -ProjectRoot $ProjectRoot -GateStage 'review'
        }
        'review-p0-closed' {
            # Stage 7 is the last gate before the merge, so an open P0 must stop
            # here; the close-out gate runs after the merge and is too late.
            # L1 has no record (or a record without a review table), so it is a
            # documented WARN rather than a block.
            $text = Get-SummaryText -FeatureName $FeatureName
            if (-not $text) {
                return @{ Ok=$true; Warn=$true; Detail='no summary.md (L1 record); no review ledger to close before merge' }
            }
            $flow = [regex]::Match($text, '(?m)(?<![A-Za-z0-9_\-])flow:\s*`?\s*(L[0-3])')
            if ($flow.Success -and $flow.Groups[1].Value -eq 'L1') {
                return @{ Ok=$true; Warn=$true; Detail='flow L1: no review ledger to close before merge' }
            }
            return Test-SummaryFields -FeatureName $FeatureName -ProjectRoot $ProjectRoot -GateStage 'merge'
        }
        'shortfall-listed' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            # A3+ is an acceptance criterion, so it needs a machine-readable resting
            # place. The section is about harness assets only: a rule / gate / skill
            # path, or a none marker when business code had nothing to add. A plain
            # business source path is not a harness capability and stays a failure.
            $body = Get-SectionBody -Text $summary -Needles $S.shortfall
            if ($null -eq $body) { return @{ Ok=$false; Detail='no shortfall section (state the harness capability added, or write a none marker)' } }
            if (Test-HasAny -Text $body -Needles $RULES.noneMarkers) { return @{ Ok=$true; Detail=$M.present } }
            if ($body -match '(\.harness|scripts)[\\/]') { return @{ Ok=$true; Detail=$M.present } }
            # List the configured markers instead of "a none marker": the failure
            # is only actionable if it says what would have been accepted.
            $markerList = @($RULES.noneMarkers | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join ' / '
            return @{ Ok=$false; Detail=("shortfall section must name a harness capability (.harness/ or scripts/ path); business-code changes need no harness asset, so a none marker is enough. Accepted: " + $markerList) }
        }
        'distill-recorded' {
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-SectionHeading -Text $summary -Needles $S.distill) { return @{ Ok=$true; Detail=$M.present } }
            return @{ Ok=$false; Detail='no distill / lesson section' }
        }
        'lessons-asserted' {
            # Delegated to metrics.ps1 so the count and the gate cannot drift.
            $mp = Join-Path $ProjectRoot 'scripts\metrics.ps1'
            if (-not (Test-Path -LiteralPath $mp)) { return @{ Ok=$false; Detail='missing scripts\metrics.ps1' } }
            # -LessonGate is side-effect free on purpose, so the tracked indexes
            # are refreshed here first; otherwise stage 10 closes while
            # lessons.md / reviews.md still describe the previous task.
            & powershell -NoProfile -ExecutionPolicy Bypass -File $mp -Root $ProjectRoot 2>&1 | Out-Null
            $lg = & powershell -NoProfile -ExecutionPolicy Bypass -File $mp -Root $ProjectRoot -LessonGate 2>&1
            if ($LASTEXITCODE -ne 0) {
                $first = @($lg | Where-Object { $_ -match '\[FAIL\]' } | Select-Object -First 1)
                return @{ Ok=$false; Detail=("repeated lesson without a wired check: " + $first) }
            }
            # Lesson checks mounted at stage10 (gate=stage10 in
            # .harness/lessons-promoted.txt) are EXECUTED here: promotion without
            # an execution point is the third occurrence of the same pit. A check
            # that exits non-zero blocks stage 10 with its own output as the fix
            # task. This is the only runtime these composite checks have; pre-commit
            # cannot run them (they may need a build), guidance cannot enforce them.
            $promotedFile = Join-Path $ProjectRoot '.harness\lessons-promoted.txt'
            if (-not (Test-Path -LiteralPath $promotedFile)) {
                return @{ Ok=$true; Detail='repeated lessons have checks' }
            }
            $PSHost = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }
            $anyRan = $false
            # One check file may be the evidence for several lessons (a project
            # often keeps a single check-lessons.ps1). Run each file once.
            $ranPaths = @{}
            foreach ($raw in [System.IO.File]::ReadAllLines($promotedFile, [System.Text.Encoding]::UTF8)) {
                $line = $raw.Trim()
                if (-not $line -or $line.StartsWith('#')) { continue }
                $m = [regex]::Match($line, '^[A-Za-z0-9][A-Za-z0-9_.\-]*\s*::\s*check=(?<p>[^:]+?)::.*?(?i)gate=stage10')
                if (-not $m.Success) { continue }
                $em = [regex]::Match($line, '(?i)(?:^|\s)expect=(?<e>.+?)(?:\s+::\s+|$)')
                $expect = if ($em.Success) { $em.Groups['e'].Value.Trim() } else { '' }
                $rel = $m.Groups['p'].Value.Trim()
                $full = Join-Path $ProjectRoot ($rel -replace '/', '\')
                if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
                if ($ranPaths.ContainsKey($full.ToLowerInvariant())) { continue }
                $ranPaths[$full.ToLowerInvariant()] = $true
                $anyRan = $true
                Write-Host ("  [lesson-check] running {0}" -f $rel) -ForegroundColor Cyan
                if ($full -match '\.py$') {
                    # A .py check is legal (metrics -LessonGate accepts .ps1/.py);
                    # running it through powershell would always fail.
                    $pyHost = ''
                    if (Get-Command python3 -ErrorAction SilentlyContinue) { $pyHost = 'python3' }
                    elseif (Get-Command python -ErrorAction SilentlyContinue) { $pyHost = 'python' }
                    if (-not $pyHost) {
                        return @{ Ok=$false; Detail=("lesson check is .py but no python3/python on PATH: $rel") }
                    }
                    $out = & $pyHost $full -Root $ProjectRoot 2>&1
                } else {
                    $out = & $PSHost -NoProfile -ExecutionPolicy Bypass -File $full -Root $ProjectRoot 2>&1
                }
                $code = $LASTEXITCODE
                if ($code -ne 0) {
                    $tail = (@($out | Where-Object { $_ -match '\S' } | Select-Object -Last 2) -join ' / ')
                    # The promoted line may name the exact snippet the check wants
                    # (expect=<file>#<snippet>). Surfacing it here turns "a rule is
                    # missing" into "this text must exist in this file".
                    $detail = "lesson check failed: $rel -> exit $code"
                    if ($tail) { $detail += "; $tail" }
                    if ($expect) { $detail += "; expected $expect" }
                    return @{ Ok=$false; Detail=$detail }
                }
            }
            if ($anyRan) { return @{ Ok=$true; Detail=("repeated lessons have checks; {0} stage10-mounted check file(s) ran clean" -f $ranPaths.Count) } }
            return @{ Ok=$true; Detail='repeated lessons have checks' }
        }
        'open-p0-findings' {
            # reviews.md is refreshed by the lessons-asserted step just above, so
            # this reads the current index rather than a stale one. Only P0 blocks:
            # a P1 may legally close as deferred with a linked record, and turning
            # that into a hard stop would push people to mark findings as fixed.
            $reviewsFile = Join-Path $ProjectRoot '.harness\reviews.md'
            if (-not (Test-Path -LiteralPath $reviewsFile)) {
                return @{ Ok=$true; Detail='no review index yet (no findings recorded)' }
            }
            $openP0 = @()
            foreach ($line in [System.IO.File]::ReadAllLines($reviewsFile, [System.Text.Encoding]::UTF8)) {
                $t = $line.Trim()
                if (-not $t.StartsWith('|')) { continue }
                $cells = @($t.Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
                if ($cells.Count -lt 7) { continue }
                # | fingerprint | severity | status | tasks | first | last | unresolved | example |
                if ($cells[1] -ne 'P0') { continue }
                if ($cells[6] -ne 'yes') { continue }
                $openP0 += $cells[0]
            }
            if ($openP0.Count -gt 0) {
                return @{ Ok=$false; Detail=("P0 finding(s) still unresolved: " + ($openP0 -join ', ') + " -- fix them, or record an accepted status with the reason in the newer summary") }
            }
            return @{ Ok=$true; Detail='no P0 finding is still open' }
        }
        'corrections-attributed' {
            # Accepted shapes: a bare "corrections: 3" and the template's
            # labelled "- <label>:`corrections: 3`". The old anchored regex only
            # matched the bare shape, so every summary copied from the template
            # silently skipped this gate. The pattern below is the same one
            # check-summary.ps1 uses (Get-FieldRaw), so the two cannot diverge.
            if (-not $summary) { return @{ Ok=$false; Detail='no summary.md' } }
            $rx = '(?m)^[ \t]*(?:[-*][ \t]+)?(?:[^\r\n:\uFF1A]*?[:\uFF1A][ \t]*`?`?)?`?`?(?<![A-Za-z0-9_\-])corrections:\s*([^\r\n]*)'
            $cm = [regex]::Match($summary, $rx)
            if (-not $cm.Success) { return @{ Ok=$true; Detail='no corrections field' } }
            $raw = $cm.Groups[1].Value.Trim()
            $parts = @($raw -split '`' | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
            $val = if ($parts.Count -gt 0) { $parts[0] } else { $raw }
            if ($val -notmatch '^(\d+)') { return @{ Ok=$true; Detail='corrections value is not numeric yet' } }
            if ([int]$matches[1] -le 0) { return @{ Ok=$true; Detail='no corrections to attribute' } }
            $lr = '(?m)^[ \t]*(?:[-*][ \t]+)?(?:[^\r\n:\uFF1A]*?[:\uFF1A][ \t]*`?`?)?`?`?(?<![A-Za-z0-9_\-])lesson_id:\s*`?\s*([^`\r\n]+)'
            $lm = [regex]::Match($summary, $lr)
            $lid = if ($lm.Success) { $lm.Groups[1].Value.Trim() } else { '' }
            if ($lid -match '^[A-Za-z0-9]') {
                return @{ Ok=$true; Detail='corrections attributed to a lesson id' }
            }
            return @{ Ok=$false; Detail='corrections > 0 but no lesson_id; attribute it so the lesson can be promoted' }
        }
        'compiles' {
            $r = Test-RunCommandSet -ProjectRoot $ProjectRoot -FeatureName $FeatureName -Keywords $RULES.agentsCommandPurpose.compile -SkipMarkers $RULES.commandSkipMarkers -SkipExact $RULES.commandSkipExact
            $r = Add-PlanModuleGapWarn -Result $r -FeatureName $FeatureName
            if ($r.Ok) { return $r }
            # An empty touched_modules declaration is the same documented gap as a
            # missing test row: with test_skip_reason it is a WARN, without it the
            # FAIL stands. Scoped to EmptyModules so a genuinely missing compile
            # row stays FAIL even when a test reason exists.
            if ($r.EmptyModules) {
                $reason = Get-SummaryFieldValue -FeatureName $FeatureName -Name 'test_skip_reason'
                if (Test-SkipReasonUsable $reason) {
                    return @{ Ok=$true; Ran=$false; Found=$true; Warn=$true; Detail=([string]::Format([string](Get-McMessage 'compileSkipped' 'compile skipped: {0}'), $reason)) }
                }
            }
            return $r
        }
        'tests-green' {
            $r = Test-RunCommandSet -ProjectRoot $ProjectRoot -FeatureName $FeatureName -Keywords $RULES.agentsCommandPurpose.test -SkipMarkers $RULES.commandSkipMarkers -SkipExact $RULES.commandSkipExact -TestLike
            $r = Add-PlanModuleGapWarn -Result $r -FeatureName $FeatureName
            if ($r.Ok) { return $r }
            # A missing or placeholder test row may be skipped only when the
            # summary records why. A command that actually ran and failed cannot
            # be excused by a reason - unless the failure came from one of the
            # touched modules' own declared commands AND the reason names that
            # module as unrelated (an infra failure elsewhere must not block
            # this feature, but only when the summary owns the judgement).
            if ($r.Ran -eq $false -or $r.Found -eq $false) {
                $reason = Get-SummaryFieldValue -FeatureName $FeatureName -Name 'test_skip_reason'
                if (Test-SkipReasonUsable $reason) {
                    return @{ Ok=$true; Ran=$false; Found=$true; Warn=$true; Detail=([string]::Format([string](Get-McMessage 'testsSkipped' 'tests skipped: {0}'), $reason)) }
                }
            }
            if ($r.Ran -eq $true -and $r.Found -eq $true) {
                $unrelated = Test-UnrelatedModuleFailure -FeatureName $FeatureName -ProjectRoot $ProjectRoot -Keywords $RULES.agentsCommandPurpose.test -SkipMarkers $RULES.commandSkipMarkers -SkipExact $RULES.commandSkipExact
                if ($unrelated) {
                    $reason = Get-SummaryFieldValue -FeatureName $FeatureName -Name 'test_skip_reason'
                    if ((Test-SkipReasonUsable $reason) -and ($reason -match [regex]::Escape($unrelated))) {
                        return @{ Ok=$true; Ran=$false; Found=$true; Warn=$true; Detail=([string]::Format([string](Get-McMessage 'unrelatedSkip' 'tests skipped ({0} declared the failure unrelated): {1}'), $unrelated, $reason)) }
                    }
                }
            }
            return $r
        }
        'integration-evidence' {
            return (Get-EvidenceFieldResult -FeatureName $FeatureName -Name 'integration')
        }
        'smoke-evidence' {
            return (Get-EvidenceFieldResult -FeatureName $FeatureName -Name 'smoke')
        }
        'skill-log' {
            # The harness cannot observe a Skill invocation, so this is still
            # self-reported evidence. What it can do is make an empty claim
            # visible: when the log exists, every declared skill must have at
            # least one call record. WARN only: an upgraded project that never
            # adopted record-skill must not be blocked.
            $skillText = Get-SummaryText -FeatureName $FeatureName
            if (-not $skillText) { return @{ Ok=$false; Detail='no summary.md' } }
            if (Test-InvestigationSummary -Text $skillText) { return @{ Ok=$true; Detail='investigation record: skill log not required' } }
            $loadedNames = @(Get-LoadedSkillNamesFromText -Text $skillText)
            if ($loadedNames.Count -eq 0) { return @{ Ok=$true; Detail='no loaded_skills to verify' } }
            $cfgPath = Join-Path $ProjectRoot 'scripts\harness-required.json'
            if (-not (Test-Path -LiteralPath $cfgPath)) { return @{ Ok=$true; Detail='skillEvidence config missing; log check skipped' } }
            $rel = ''
            try {
                $cfg = (Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
                if ($cfg.PSObject.Properties['skillEvidence'] -and $cfg.skillEvidence.log) { $rel = [string]$cfg.skillEvidence.log }
            } catch { }
            if (-not $rel) { return @{ Ok=$true; Detail='skillEvidence.log not configured' } }
            $full = Join-Path $ProjectRoot ($rel -replace '/', '\')
            if (-not (Test-Path -LiteralPath $full)) {
                return @{ Ok=$true; Warn=$true; Detail=('no record-skill log at ' + $rel + '; call scripts\record-skill.ps1 -Skill <name> when a skill is used (guidance, not a block)') }
            }
            $recorded = @(Get-RecordedSkillNames -LogPath $full -FeatureName $FeatureName)
            $missing = @($loadedNames | Where-Object { $recorded -notcontains $_ })
            if ($missing.Count -gt 0) {
                return @{ Ok=$true; Warn=$true; Detail=('loaded_skills has no record-skill call record for: ' + ($missing -join ', ') + '; run scripts\record-skill.ps1 -Skill <name> as each skill is used (guidance, not a block)') }
            }
            return @{ Ok=$true; Detail='record-skill log covers every declared skill' }
        }
        'red-lines' {
            # An uncommitted change is judged here, not from an older commit's
            # record. This is why stage 4/7 can be trusted before a commit.
            $scan = Invoke-IncrementalRedLineScan -ProjectRoot $ProjectRoot -Strict:$StrictWorktree
            if ($null -ne $scan.Ok) { return $scan }
            # Clean tree: fall back to the last pre-commit scan. A legacy project
            # carries hundreds of historical violations, so a full scan would
            # always FAIL; the record is the only usable evidence.
            $log = Join-Path $ProjectRoot '.harness\metrics\gate.jsonl'
            if (-not (Test-Path -LiteralPath $log)) {
                return @{ Ok=$true; Warn=$true; Detail='no uncommitted changes and no scan record yet; commit through the hook once to produce one' }
            }
            $last = @(Get-Content -LiteralPath $log -Tail 200 -ErrorAction SilentlyContinue |
                      Where-Object { $_ -match '"event"\s*:\s*"scan"' }) | Select-Object -Last 1
            if (-not $last) {
                return @{ Ok=$true; Warn=$true; Detail='no scan event in gate.jsonl yet; commit through the hook once to produce one' }
            }
            if ($last -match '"blocked"\s*:\s*1') {
                return @{ Ok=$false; Detail='the last scan was blocked: fix red lines first' }
            }
            # A passing scan from an older commit proves nothing about this one.
            # post-commit records scanned:0 when --no-verify skipped the gate; if
            # such a commit exists after the scan, stage 7 must not open on it.
            $lastCommit = @(Get-Content -LiteralPath $log -Tail 200 -ErrorAction SilentlyContinue |
                            Where-Object { $_ -match '"event"\s*:\s*"commit"' }) | Select-Object -Last 1
            if ($lastCommit -and $lastCommit -match '"scanned"\s*:\s*0') {
                return @{ Ok=$false; Detail='the last commit bypassed the gate (--no-verify): commit through the hook once' }
            }
            return @{ Ok=$true; Detail='the last scan passed (new lines only)' }
        }
        'gate-proven' {
            # Hooks live in the COMMON git dir. In a linked worktree
            # --absolute-git-dir points at .git/worktrees/<name>, while git
            # actually runs <main>/.git/hooks. --git-path hooks answers with the
            # effective directory and also honours core.hooksPath.
            $hooksDir = $null
            try { $hooksDir = (& git -C $ProjectRoot rev-parse --git-path hooks 2>$null | Select-Object -First 1) } catch { $hooksDir = $null }
            if ($hooksDir) {
                $hooksDir = ([string]$hooksDir).Trim()
                if (-not [System.IO.Path]::IsPathRooted($hooksDir)) {
                    $hooksDir = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $hooksDir))
                }
            }
            if (-not $hooksDir) { $hooksDir = Join-Path $ProjectRoot '.git\hooks' }
            $pre   = Join-Path $hooksDir 'pre-commit'
            $merge = Join-Path $hooksDir 'pre-merge-commit'
            if (-not (Test-Path -LiteralPath $pre)) { return @{ Ok=$false; Detail='no pre-commit hook' } }
            # The install marker matters: a hook that merely mentions
            # red-line-scan in a comment proves a string, not a gate. The marker
            # is written by install-git-hooks.ps1 into every hook it owns.
            $marker = 'harness pre-commit gate'
            $preBody = Get-Content -LiteralPath $pre -Raw -Encoding UTF8
            if ($preBody -notmatch 'red-line-scan' -or $preBody -notmatch [regex]::Escape($marker)) {
                return @{ Ok=$false; Detail='pre-commit is not the harness gate (marker or scanner missing)' }
            }
            # The summary-order guard is part of the gate. Without it, "code
            # first, summary later" is undetectable; report the stale hook here
            # too so stage 4/7 and verify-harness never disagree.
            if (($preBody -notmatch 'LATE_SUMMARY') -or ($preBody -notmatch 'REPLAY_CONTEXT') -or ($preBody -notmatch 'ASSOC_MISS')) {
                return @{ Ok=$false; Detail='pre-commit predates the summary-order guard (re-run install-git-hooks.ps1)' }
            }
            # a merge commit never fires pre-commit; without the merge hook the
            # gate is only half installed
            if (-not (Test-Path -LiteralPath $merge)) {
                return @{ Ok=$false; Detail='no pre-merge-commit hook: merges bypass the gate' }
            }
            $mergeBody = Get-Content -LiteralPath $merge -Raw -Encoding UTF8
            if ($mergeBody -notmatch 'red-line-scan' -or $mergeBody -notmatch [regex]::Escape($marker)) {
                return @{ Ok=$false; Detail='pre-merge-commit is not the harness gate (marker or scanner missing)' }
            }
            if (($mergeBody -notmatch 'LATE_SUMMARY') -or ($mergeBody -notmatch 'REPLAY_CONTEXT') -or ($mergeBody -notmatch 'ASSOC_MISS')) {
                return @{ Ok=$false; Detail='pre-merge-commit predates the summary-order guard (re-run install-git-hooks.ps1)' }
            }
            return @{ Ok=$true; Detail='pre-commit and pre-merge-commit are harness hooks calling red-line-scan' }
        }
        'migrations-paired' {
            if (-not $FeatureName) { return @{ Ok=$true; Detail='no feature given, nothing to check' } }
            $dir    = Join-Path $changesRoot $FeatureName
            $hasMig = Test-Path -LiteralPath (Join-Path $dir 'db-migrations.sql')
            $hasRb  = Test-Path -LiteralPath (Join-Path $dir 'rollback.sql')
            if (-not $hasMig -and -not $hasRb) { return @{ Ok=$true; Detail=$M.noDdl } }
            if ($hasMig -and $hasRb) { return @{ Ok=$true; Detail=$M.paired } }
            if ($hasMig) { return @{ Ok=$false; Detail=$M.notPaired } }
            return @{ Ok=$false; Detail=$M.reverseNotPaired }
        }
        default {
            return @{ Ok=$false; Detail="criterion not implemented: $($Criterion.Id)" }
        }
    }
}

if ($ListStages) {
    foreach ($d in $stageDefs) {
        Write-Host ""
        Write-Host "Stage $($d.Key) - $($d.Name)" -ForegroundColor Cyan
        foreach ($c in $d.Criteria) {
            $tag = if ($c.Kind -eq 'AUTO') { '[AUTO ]' } else { '[HUMAN]' }
            Write-Host ("  {0} {1,-20} {2}" -f $tag, $c.Id, $c.Text)
        }
    }
    Write-Host ""
    Complete-Harness 0
}

$targets = @()
if ($All) {
    $targets = @($stageDefs)
} elseif ($Stage -ne '') {
    $one = @($stageDefs | Where-Object { $_.Key -eq $Stage })
    if ($one.Count -eq 0) { throw "Stage '$Stage' is not defined. Use -ListStages." }
    $targets = $one
} else {
    throw "Specify -Stage <n> or -All. Use -ListStages to see the definitions."
}

$anyFail = $false

foreach ($d in $targets) {
    Write-Host ""
    Write-Host "Stage $($d.Key) - $($d.Name)" -ForegroundColor Cyan
    Write-Host ("-" * 70)

    $autoFail = 0; $autoPass = 0; $humanCount = 0; $skipCount = 0; $warnCount = 0
    $stageHints = @()
    foreach ($c in $d.Criteria) {
        if ($c.Kind -eq 'HUMAN') {
            $humanCount++
            Write-Host ("  [MANUAL] {0,-20} {1}" -f $c.Id, $c.Text) -ForegroundColor DarkGray
            continue
        }
        $r = Test-Criterion -Criterion $c -FeatureName $Feature -ProjectRoot $rootPath -StrictWorktree:$StrictWorktree
        # A documented skip is visible and non-blocking (WARN); an undocumented
        # skip is still a FAIL from Test-Criterion.
        if ($r.Warn) {
            $warnCount++
            Write-Host ("  [WARN]   {0,-20} {1}" -f $c.Id, $r.Detail) -ForegroundColor Yellow
            continue
        }
        # A declared row that is not filled in yet: report the gap, do not block.
        if ($r.Ran -eq $false -and $r.Found -eq $true) {
            $skipCount++
            Write-Host ("  [SKIP]   {0,-20} {1}" -f $c.Id, $r.Detail) -ForegroundColor Yellow
            continue
        }
        if ($r.Ok) {
            $autoPass++
            Write-Host ("  [PASS]   {0,-20} {1}" -f $c.Id, $r.Detail) -ForegroundColor Green
        } else {
            $autoFail++
            Write-Host ("  [FAIL]   {0,-20} {1}" -f $c.Id, $r.Detail) -ForegroundColor Red
            if ($c.Id -eq 'summary-exists') { $stageHints += 'no-summary' }
        }
    }

    # "no summary.md" used to be a dead end: the agent saw a FAIL row and started
    # coding anyway. The failure text is the only message it is guaranteed to
    # read, so name the skill and the exact four steps here.
    if ($stageHints -contains 'no-summary') {
        $featLabel = if ($Feature) { $Feature } else { '<feature>' }
        Write-Host "  [HINT]   the change record is missing; load skill 'request-analysis' first, then:" -ForegroundColor Yellow
        Write-Host ("           1) copy .harness/changes/_template/summary.md to .harness/changes/{0}/summary.md" -f $featLabel) -ForegroundColor Yellow
        Write-Host "           2) fill requirement / impact / tasks with real content (placeholders do not count)" -ForegroundColor Yellow
        # A summary with only the three sections still fails check-summary: the
        # flow / loaded_skills / touched_modules fields are mandatory at -Stage
        # initial. Naming them here is what makes step 3 pass on the first try.
        Write-Host "           2b) also fill flow (L1/L2/L3), loaded_skills and touched_modules (write none when empty)" -ForegroundColor Yellow
        Write-Host ("           3) run scripts\check-summary.ps1 -Feature {0} -Stage initial" -f $featLabel) -ForegroundColor Yellow
        Write-Host "           4) commit that record on its own, then start coding" -ForegroundColor Yellow
        # Step 5 removes the "which command now?" guesswork that made the first
        # OPEN take four invocations.
        Write-Host ("           5) re-run this command: scripts\stage-gate.ps1 -Stage 1 -Feature {0}" -f $featLabel) -ForegroundColor Yellow
    }

    Write-Host ("-" * 70)
    if ($autoFail -gt 0) {
        $anyFail = $true
        Write-Host ("  RESULT: NOT READY  (auto pass={0} fail={1} warn={2} skip={3}, manual={4})" -f $autoPass, $autoFail, $warnCount, $skipCount, $humanCount) -ForegroundColor Red
        Write-Host ("  Cannot move past stage {0} until the FAIL rows are fixed." -f $d.Key) -ForegroundColor Red
    } else {
        Write-Host ("  RESULT: READY  (auto pass={0} warn={1} skip={2}, manual={3} to confirm yourself)" -f $autoPass, $warnCount, $skipCount, $humanCount) -ForegroundColor Green
        # One paste-ready line: the agent must echo it before touching code, so a
        # skipped stage 0 becomes visible in the conversation instead of silent.
        if ($Feature -and ($d.Key -eq '1' -or $d.Key -eq '3')) {
            $flowVal = '?'
            $smText = Get-SummaryText -FeatureName $Feature
            if ($smText) {
                # The template writes "flow: L2 (standard)" inside a labelled
                # bullet and backticks, so match anywhere in the line.
                $fm = [regex]::Match($smText, 'flow:\s*`?([A-Za-z][A-Za-z0-9]*)')
                if ($fm.Success) { $flowVal = $fm.Groups[1].Value }
            }
            $nextStage = if ($d.Key -eq '1') { '2' } else { '4' }
            Write-Host ("  DECLARE: record=.harness/changes/{0}/summary.md | flow={1} | next=scripts\stage-gate.ps1 -Stage {2} -Feature {0}" -f $Feature, $flowVal, $nextStage) -ForegroundColor Cyan
        }
    }
}

Write-Host ""
if ($anyFail) { Write-Host "Gate result: BLOCKED" -ForegroundColor Red; Complete-Harness 1 }
Write-Host "Gate result: OPEN" -ForegroundColor Green
Complete-Harness 0
