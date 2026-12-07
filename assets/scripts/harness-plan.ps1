<#
  harness-plan.ps1 -- one task, one context pack (read only)

  WHY
    "harness plan <requirement>" should hand the agent everything the task needs
    before it starts: which module cards to read, which skills to load, which
    gates will stop it, and which tables / interfaces are in scope. Without it
    the agent guesses, and guesses are exactly what .harness/ exists to replace.

  INPUT
    -Root <dir>              project root (default: current directory)
    -Requirement "<text>"    required; the raw request, in the user's words
    -Feature <name>          optional record name (.harness/changes/<name>/)

  OUTPUT (read only, nothing is written)
    module cards / required skills / expected gates / tables and interfaces /
    a flow-level hint. Anything that cannot be matched is listed as a choice or
    marked "not matched, confirm by hand" -- never invented.

  USAGE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\harness-plan.ps1 -Requirement "order export"
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\harness-plan.ps1 -Root D:\proj -Requirement "..." -Feature order-export
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\harness-plan.ps1 -SelfTest

  Pure ASCII on purpose: PS 5.1 parses a BOM-less .ps1 as ANSI.
#>
[CmdletBinding()]
param(
    [string]$Root = (Get-Location).Path,
    [string]$Requirement = '',
    [string]$Feature = '',
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

$CoreSkills = @('request-analysis', 'coding-skill', 'expert-reviewer')
$StopWords = @('the', 'and', 'for', 'with', 'from', 'that', 'this', 'when', 'into', 'use', 'new', 'add', 'all', 'any')
# Generic CJK grams that appear in nearly every description; keeping them turns
# "add an export feature" into a match against half the skill index.
$CnStop = @(
    (-join ([char]0x529F, [char]0x80FD)),   # feature / function
    (-join ([char]0x4F7F, [char]0x7528)),   # use
    (-join ([char]0x9700, [char]0x8981)),   # need
    (-join ([char]0x5B9E, [char]0x73B0)),   # implement
    (-join ([char]0x652F, [char]0x6301)),   # support
    (-join ([char]0x5F00, [char]0x53D1)),   # develop
    (-join ([char]0x6280, [char]0x80FD))    # skill
)
# Module matching needs its own noise list: a module card is long, so generic
# CRUD / UI words ("query", "export", "add", "show", "manage") appear in almost
# every card and drown the one module the requirement is actually about. These
# words stay meaningful for skills, so they are filtered per call, not in
# Get-Terms.
$CnModuleNoise = @(
    (-join ([char]0x67E5, [char]0x8BE2)),   # query
    (-join ([char]0x5BFC, [char]0x51FA)),   # export
    (-join ([char]0x5BFC, [char]0x5165)),   # import
    (-join ([char]0x65B0, [char]0x589E)),   # add
    (-join ([char]0x7F16, [char]0x8F91)),   # edit
    (-join ([char]0x5220, [char]0x9664)),   # delete
    (-join ([char]0x663E, [char]0x793A)),   # show
    (-join ([char]0x5217, [char]0x8868)),   # list
    (-join ([char]0x8BE6, [char]0x60C5)),   # detail
    (-join ([char]0x9875, [char]0x9762)),   # page
    (-join ([char]0x7BA1, [char]0x7406)),   # manage
    (-join ([char]0x64CD, [char]0x4F5C)),   # operate
    (-join ([char]0x8BB0, [char]0x5F55)),   # record
    (-join ([char]0x4E00, [char]0x4E2A)),   # one / a
    (-join ([char]0x8FD9, [char]0x4E2A)),   # this
    (-join ([char]0x90A3, [char]0x4E2A)),   # that
    (-join ([char]0x76F8, [char]0x5173)),   # related
    (-join ([char]0x8FDB, [char]0x884C)),   # carry out
    (-join ([char]0x53EF, [char]0x4EE5)),   # can
    (-join ([char]0x5982, [char]0x4F55)),   # how
    (-join ([char]0x662F, [char]0x5426))    # whether
)

# The structured-match section names are project data: a project may rename
# them in scripts/harness-required.json. These built-in defaults are the
# package vocabulary and are built from code points so this file stays ASCII.
$DefaultTriggerSections = @(
    (-join ([char]0x89E6, [char]0x53D1, [char]0x8BCD)),   # trigger words
    'Triggers'
)
$DefaultEntrySections = @(
    (-join ([char]0x5173, [char]0x952E, [char]0x5165, [char]0x53E3)),   # key entries
    'Key entries'
)

function New-Cn {
    param([int[]]$Codes)
    $s = ''
    foreach ($c in $Codes) { $s += [char]$c }
    return $s
}

function Read-Utf8Text {
    param([string]$PathToFile)
    try { return [System.IO.File]::ReadAllText($PathToFile, [System.Text.Encoding]::UTF8) }
    catch { return '' }
}

# Requirement -> search terms. Latin words plus CJK runs: a full run up to 6
# chars, and every 2-char gram (Chinese has no spaces, so grams are the cheapest
# segmenter that still hits "order export" style requests).
function Get-Terms {
    param([string]$Text)
    $terms = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($Text, '[A-Za-z][A-Za-z0-9_\-]{2,}')) {
        $w = $m.Value.ToLower()
        if ($StopWords -contains $w) { continue }
        [void]$terms.Add($w)
    }
    foreach ($m in [regex]::Matches($Text, '[\u4e00-\u9fff]{2,}')) {
        $run = $m.Value
        if ($run.Length -le 6 -and -not ($CnStop -contains $run)) { [void]$terms.Add($run) }
        for ($i = 0; $i -le $run.Length - 2; $i++) {
            $gram = $run.Substring($i, 2)
            if ($CnStop -contains $gram) { continue }
            [void]$terms.Add($gram)
        }
    }
    return @($terms)
}

function Get-Score {
    param([string]$Haystack, [string[]]$Terms, [string[]]$Ignore)
    if (-not $Haystack) { return 0 }
    $h = $Haystack.ToLower()
    $score = 0
    foreach ($t in @($Terms)) {
        if (-not $t) { continue }
        if ($Ignore -and ($Ignore -contains $t)) { continue }
        if ($h.Contains($t.ToLower())) { $score++ }
    }
    return $score
}

# A card may declare the words that identify its domain. Matching then reads only
# that declaration (plus the module name and key-entry identifiers), so a long
# card no longer wins just because it contains more 2-gram overlaps.
function Get-MarkedSection {
    param([string]$Text, [string[]]$Names)
    foreach ($n in @($Names)) {
        if (-not $n) { continue }
        $rx = '(?ms)^#{1,6}[ \t]*' + [regex]::Escape([string]$n) + '[^\r\n]*\r?\n(.*?)(?=^#{1,6}[ \t]*|\z)'
        $m = [regex]::Match($Text, $rx)
        if ($m.Success) { return $m.Groups[1].Value }
    }
    return ''
}

function Add-EntryToken {
    param([string]$Token, $Out, $Seen)
    $t = $Token.Trim().Trim('"', "'", '`')
    if ($t.Length -lt 3) { return }
    if ($t.Contains('<') -or $t.Contains('>')) { return }
    $leaf = $t -replace '^.*[\\/]', ''
    $leaf = $leaf -replace '\.[A-Za-z0-9]+$', ''
    foreach ($cand in @($t, $leaf)) {
        if ($cand.Length -lt 3) { continue }
        $k = $cand.ToLower()
        if ($StopWords -contains $k) { continue }
        if ($Seen.Add($k)) { $Out.Add($k) }
    }
}

function Get-TriggerWords {
    param([string]$SectionText)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $cjkSep = -join ([char]0xFF0C, [char]0x3001, [char]0xFF1B)
    $splitRx = '[,;' + $cjkSep + ']'
    $trimSet = (-join @([char]0x3002, [char]0xFF1A, [char]0xFF0C, '"', "'", '`', '.', ':', '*'))
    foreach ($line in @($SectionText -split "`r?`n")) {
        $s = $line.Trim()
        if ($s -eq '') { continue }
        if ($s.StartsWith('<!--') -or $s.StartsWith('>') -or $s.StartsWith('|') -or $s.StartsWith('```')) { continue }
        $s = $s -replace '^[-*+]\s+', ''
        $s = $s -replace '<!--.*?-->', ''
        $s = $s.Replace('`', '').Trim()
        if ($s -eq '') { continue }
        $parts = if ($s -match $splitRx) { @($s -split $splitRx) } else { @($s) }
        foreach ($p in $parts) {
            $t = $p.Trim($trimSet.ToCharArray())
            if ($t.Length -lt 2) { continue }
            if ($t.Contains('<') -or $t.Contains('>')) { continue }
            if ($t.ToLower() -match '^(todo|tbd|na|none)$') { continue }
            if ($CnModuleNoise -contains $t -or $CnStop -contains $t) { continue }
            $key = $t.ToLower()
            if ($seen.Add($key)) { $out.Add($key) }
        }
    }
    return $out.ToArray()
}

function Get-EntryTokens {
    param([string]$SectionText)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($SectionText, '`([^`\r\n]+)`')) {
        Add-EntryToken -Token $m.Groups[1].Value -Out $out -Seen $seen
    }
    foreach ($m in [regex]::Matches($SectionText, '[A-Za-z_][A-Za-z0-9_.\-]{2,}')) {
        Add-EntryToken -Token $m.Value -Out $out -Seen $seen
    }
    return $out.ToArray()
}

function Get-TableCandidates {
    param([string]$PathToFile, [string[]]$Terms)
    $hits = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $PathToFile)) { return $hits.ToArray() }
    foreach ($line in @([System.IO.File]::ReadAllLines($PathToFile, [System.Text.Encoding]::UTF8))) {
        $cand = $null
        $m = [regex]::Match($line, '^###\s+`?([A-Za-z0-9_.\-]+)`?')
        if ($m.Success) { $cand = $m.Groups[1].Value }
        if (-not $cand) {
            $m2 = [regex]::Match($line, '^\|\s*`([A-Za-z0-9_.\-]+)`\s*\|')
            if ($m2.Success) { $cand = $m2.Groups[1].Value }
        }
        if (-not $cand) { continue }
        if ($cand -eq 'Column' -or $cand -eq '---') { continue }
        if ($cand -match '[<>]') { continue }
        # A single shared word is noise: a simple CRUD requirement picked up
        # unrelated skills (redis-cache, rule-engine, slow-sql) and tables. Require
        # two matched terms; the index/table still gets a chance to be reviewed.
        if ((Get-Score -Haystack $line -Terms $Terms) -ge 2 -and -not ($hits -contains $cand)) {
            [void]$hits.Add($cand)
        }
    }
    return $hits.ToArray()
}

function Get-InterfaceCandidates {
    param([string]$PathToFile, [string[]]$Terms)
    $hits = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $PathToFile)) { return $hits.ToArray() }
    foreach ($line in @([System.IO.File]::ReadAllLines($PathToFile, [System.Text.Encoding]::UTF8))) {
        $m = [regex]::Match($line, '^\s*[-*]\s+\*\*(GET|POST|PUT|DELETE|PATCH)\*\*\s+`([^`]+)`')
        if (-not $m.Success) { continue }
        if ($m.Groups[2].Value -match '[<>]') { continue }
        if ((Get-Score -Haystack $line -Terms $Terms) -lt 2) { continue }
        $entry = ('{0} {1}' -f $m.Groups[1].Value, $m.Groups[2].Value)
        if (-not ($hits -contains $entry)) { [void]$hits.Add($entry) }
    }
    return $hits.ToArray()
}

function Invoke-Plan {
    param([string]$RootPath, [string]$Text, [string]$FeatureName)

    $terms = @(Get-Terms -Text $Text)
    $lines = New-Object System.Collections.Generic.List[string]
    $notes = New-Object System.Collections.Generic.List[string]

    $cnNoMatch = New-Cn @(0x672A, 0x5339, 0x914D, 0xFF0C, 0x9700, 0x4EBA, 0x5DE5, 0x786E, 0x8BA4)

    # ---------------------------------------------------------- module cards
    # Section names come from the project config; the built-in defaults keep an
    # old project working without the new keys.
    $triggerSections = @($DefaultTriggerSections)
    $entrySections = @($DefaultEntrySections)
    $requiredPath = Join-Path (Join-Path $RootPath 'scripts') 'harness-required.json'
    if (-not (Test-Path -LiteralPath $requiredPath)) { $requiredPath = Join-Path $PSScriptRoot 'harness-required.json' }
    if (Test-Path -LiteralPath $requiredPath) {
        try {
            $cfg = (Read-Utf8Text $requiredPath) | ConvertFrom-Json
            if (($cfg.PSObject.Properties.Name -contains 'moduleTriggerSections') -and @($cfg.moduleTriggerSections).Count -gt 0) {
                $triggerSections = @($cfg.moduleTriggerSections)
            }
            if (($cfg.PSObject.Properties.Name -contains 'moduleEntrySections') -and @($cfg.moduleEntrySections).Count -gt 0) {
                $entrySections = @($cfg.moduleEntrySections)
            }
        } catch { }
    }

    $cardRows = New-Object System.Collections.Generic.List[object]
    $noTriggerCards = New-Object System.Collections.Generic.List[string]
    $reqLower = $Text.ToLower()
    $modulesDir = Join-Path $RootPath '.harness\modules'
    if (Test-Path -LiteralPath $modulesDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $modulesDir -Filter '*.md' -File -Force -ErrorAction SilentlyContinue)) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            if ($base -eq 'README' -or $base -eq '_template') { continue }
            $cardText = Read-Utf8Text $f.FullName
            $title = ''
            $tm = [regex]::Match($cardText, '(?m)^#\s+(.+)$')
            if ($tm.Success) { $title = $tm.Groups[1].Value.Trim() }
            $triggers = @(Get-TriggerWords -SectionText (Get-MarkedSection -Text $cardText -Names $triggerSections))
            if ($triggers.Count -gt 0) {
                # Structured match: only the declared trigger words, the module
                # name and the key-entry identifiers count. This removes the
                # long-card advantage and the 2-gram noise.
                $entries = @(Get-EntryTokens -SectionText (Get-MarkedSection -Text $cardText -Names $entrySections))
                $triggerHits = @($triggers | Where-Object { $reqLower.Contains($_) }).Count
                $entryHits = @($entries | Where-Object { $reqLower.Contains($_) }).Count
                $nameHit = if ($reqLower.Contains($base.ToLower())) { 2 } else { 0 }
                $score = ($triggerHits * 2) + $entryHits + $nameHit
                $cardRows.Add([pscustomobject]@{ Name = $base; File = $f.Name; Title = $title; Score = $score; Structured = $true })
            } else {
                # Legacy card: keep the old whole-card score so an upgrade does
                # not make existing module cards unusable.
                $score = Get-Score -Haystack ($base + ' ' + $title + ' ' + $cardText) -Terms $terms -Ignore $CnModuleNoise
                $cardRows.Add([pscustomobject]@{ Name = $base; File = $f.Name; Title = $title; Score = $score; Structured = $false })
                [void]$noTriggerCards.Add($base)
            }
        }
    }
    # Structured hits always rank above legacy whole-card hits; otherwise a long
    # card with many 2-gram overlaps would still lead the list.
    # .ToArray() first: PS 5.1 throws "Argument types do not match" when @() is
    # applied directly to a List[object].
    $cardHits = @($cardRows.ToArray() | Where-Object {
            if ($_.Structured) { $_.Score -gt 0 } else { $_.Score -ge 2 }
        } | Sort-Object @{ Expression = 'Structured'; Descending = $true }, @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Name' })
    $allCards = @($cardRows.ToArray() | ForEach-Object { $_.Name } | Sort-Object)

    # -------------------------------------------------------------- skills
    $skillRows = New-Object System.Collections.Generic.List[object]
    $seenSkill = New-Object 'System.Collections.Generic.HashSet[string]'
    $skillIndex = Join-Path (Join-Path (Join-Path $RootPath '.harness') 'skills') 'README.md'
    if (Test-Path -LiteralPath $skillIndex) {
        $skillText = Read-Utf8Text $skillIndex
        # Prefer the generated index block: the per-category tables repeat every
        # skill and their first column is a number, not a category.
        $bm = $skillText.IndexOf('<!-- skills-index:begin -->')
        $em = $skillText.IndexOf('<!-- skills-index:end -->')
        if ($bm -ge 0 -and $em -gt $bm) { $skillText = $skillText.Substring($bm, $em - $bm) }
        foreach ($line in @($skillText -split "`r?`n")) {
            if ($line -notmatch '^\s*\|') { continue }
            $cells = @($line.Trim().Trim('|') -split '\|')
            if ($cells.Count -lt 3) { continue }
            if ($cells[1] -notmatch '`([^`]+)`') { continue }
            $name = $matches[1].Trim()
            $desc = $cells[2].Trim()
            if ($name -eq '' -or $name -eq '---') { continue }
            if (-not $seenSkill.Add($name)) { continue }
            $score = Get-Score -Haystack ($name + ' ' + $desc) -Terms $terms
            $skillRows.Add([pscustomobject]@{ Category = $cells[0].Trim(); Name = $name; Score = $score })
        }
    }
    $skillHits = @($skillRows.ToArray() | Where-Object { $_.Score -ge 2 } | Sort-Object @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Name' })
    $matchedSkillNames = @($skillHits | ForEach-Object { $_.Name })

    # ------------------------------------------------- tables / interfaces
    $wikiDir = Join-Path $RootPath '.harness\wiki'
    $dataModelName = (New-Cn @(0x6570, 0x636E, 0x6A21, 0x578B)) + '.md'
    $apiName = (New-Cn @(0x63A5, 0x53E3, 0x534F, 0x8BAE)) + '.md'
    $tables = @()
    $interfaces = @()
    if (Test-Path -LiteralPath $wikiDir) {
        $tables = @(Get-TableCandidates -PathToFile (Join-Path $wikiDir $dataModelName) -Terms $terms)
        $interfaces = @(Get-InterfaceCandidates -PathToFile (Join-Path $wikiDir $apiName) -Terms $terms)
    }

    # ----------------------------------------------------- SQL / DDL signals
    $lower = $Text.ToLower()
    $cnSql = @(
        (New-Cn @(0x8FC1, 0x79FB)),             # migration
        (New-Cn @(0x8868, 0x7ED3, 0x6784)),     # table structure
        (New-Cn @(0x7D22, 0x5F15))              # index
    )
    $cnRelease = @((New-Cn @(0x4E0A, 0x7EBF)))  # go live
    $ddlWords = @('ddl', 'migration', 'migrate', 'schema', 'flyway', 'liquibase', 'table structure', 'alter table') + @($cnSql)
    $sqlWords = @('sql', 'query', 'select', 'insert', 'delete', 'join') + @($cnSql)
    $isDdl = $false
    foreach ($w in $ddlWords) { if ($w -and $lower.Contains($w)) { $isDdl = $true; break } }
    $isSql = $isDdl
    if (-not $isSql) { foreach ($w in $sqlWords) { if ($w -and $lower.Contains($w)) { $isSql = $true; break } } }
    $isRelease = $false
    foreach ($w in $cnRelease) { if ($w -and $lower.Contains($w)) { $isRelease = $true; break } }

    # ---------------------------------------------------------- level hint
    $strongCards = @($cardHits | Where-Object { $_.Score -ge 2 })
    $levelHint = 'L2'
    $levelWhy = 'default for a single-module functional change'
    if ($isDdl -or $isRelease) { $levelHint = 'L3'; $levelWhy = $(if ($isDdl) { 'requirement mentions SQL DDL / migration' } else { 'requirement mentions a production rollout' }) }
    elseif ($strongCards.Count -ge 2) {
        # Keyword hits are a hint, not a level. Raising the prefill to L3 on two
        # card matches let unrelated cards inflate the flow before a diff existed;
        # the diff-based suggest-flow owns the level, this only asks for review.
        $levelWhy = ('requirement mentions {0} modules ({1}); confirm touched_modules in stage 1 -- L3 waits for a diff-level trigger (DDL / config / public layer / release)' -f $strongCards.Count, ((@($strongCards) | ForEach-Object { $_.Name }) -join ', '))
    }

    # ------------------------------------------------------------ gates
    $gates = New-Object System.Collections.Generic.List[string]
    $gates.Add('stage 1   request-analysis   summary fields + real acceptance / impact / task content   (scripts\stage-gate.ps1 -Stage 1 -Feature <feature>)')
    $gates.Add('stage 3   coding-skill       build command from AGENTS.md must exist and exit 0          (scripts\stage-gate.ps1 -Stage 3)')
    $gates.Add('stage 4   pre-commit         red-line scan on the staged diff (automatic, nothing to run)')
    $gates.Add('stage 5   unit-test-write    full test command from AGENTS.md must exit 0                (scripts\stage-gate.ps1 -Stage 5)')
    $gates.Add('stage 6   expert-reviewer    review ledger: P0 fixed, P1 has a disposition              (scripts\stage-gate.ps1 -Stage 6)')
    $gates.Add('stage 10  sediment          counters + lesson + review closure                          (scripts\stage-gate.ps1 -Stage 10)')
    if ($isSql) {
        $gates.Add('+ skill   14-sql-review     sql_review in summary.md; pre-commit runs sql-review-gate')
        $gates.Add('+ stage 10 SQL check        a "pass / rewritten" conclusion must cite a real evidence file')
    }
    if ($isDdl) {
        $gates.Add('+ stage 8  deploy-verify     db-migrations.sql and rollback.sql must be a pair')
        $gates.Add('+ skill   09-db-migration   extend -> migrate -> contract, with a rollback path')
    }
    if ($isRelease) {
        $gates.Add('+ stage 8  deploy-readiness  production rollout; fill delivery_status=deployed and the deployment record')
    }

    # ------------------------------------------------------------ report
    $lines.Add('harness plan (read only, nothing was written)')
    $lines.Add(('  root        : {0}' -f $RootPath))
    $lines.Add(('  requirement : {0}' -f $Text))
    if ($FeatureName) { $lines.Add(('  feature     : {0}  ->  .harness/changes/{0}/summary.md' -f $FeatureName)) }
    else { $lines.Add('  feature     : (not set; pass -Feature to pin the record directory)') }
    $lines.Add(('  level hint  : {0} -- {1}' -f $levelHint, $levelWhy))
    $lines.Add('  level check : run scripts\suggest-flow.ps1 once the diff exists (diff based, authoritative)')
    $lines.Add('')

    $lines.Add('module cards (read these first; one card covers one place where things break):')
    if ($cardHits.Count -gt 0) {
        # A candidate list, not a decision: show the top few and point at the
        # index. The full list stays in the returned object.
        $shownCards = @($cardHits | Select-Object -First 5)
        foreach ($c in $shownCards) {
            $marker = if ($c.Structured) { ', trigger' } else { '' }
            $lines.Add(('  - {0}  (score {1}{2})  [.harness/modules/{3}]' -f $c.Name, $c.Score, $marker, $c.File))
        }
        if ($cardHits.Count -gt $shownCards.Count) {
            $lines.Add(('  ... {0} more module candidate(s) not shown; see .harness/modules/README.md' -f ($cardHits.Count - $shownCards.Count)))
        }
    } elseif ($allCards.Count -gt 0) {
        $lines.Add(('  - {0}' -f $cnNoMatch))
        $lines.Add(('  - available cards: {0}' -f ($allCards -join ', ')))
    } else {
        $lines.Add('  - no .harness/modules cards found; generate the 3-5 highest-frequency modules first')
    }
    if ($noTriggerCards.Count -gt 0) {
        $shownNo = @($noTriggerCards | Select-Object -First 5)
        $lines.Add(('  note: {0} module card(s) have no usable {1} section; whole-card matching used: {2}' -f $noTriggerCards.Count, $triggerSections[0], ($shownNo -join ', ')))
        if ($noTriggerCards.Count -gt $shownNo.Count) { $lines.Add('  ... and more; add the section to the remaining cards') }
    }
    $lines.Add('')

    $lines.Add('required skills (load only the ones whose trigger fires):')
    $listed = New-Object System.Collections.Generic.List[string]
    foreach ($s in $CoreSkills) {
        if ($skillRows.Count -gt 0) {
            $row = @($skillRows | Where-Object { $_.Name -eq $s } | Select-Object -First 1)
            if ($row.Count -gt 0) { $lines.Add(('  - {0}  [{1}]  (core)' -f $s, $row[0].Category)) }
            else { $lines.Add(('  - {0}  (core; not in .harness/skills/README.md)' -f $s)) }
        } else {
            $lines.Add(('  - {0}  (core)' -f $s))
        }
        $listed.Add($s)
    }
    # Same cap as modules: a matched-skill list is a hint. Five is more than a
    # task normally loads; the rest stays in .harness/skills/README.md.
    $matchedRows = @($skillHits | Where-Object { $listed -notcontains $_.Name })
    $shownRows = @($matchedRows | Select-Object -First 5)
    foreach ($row in $shownRows) {
        $lines.Add(('  - {0}  [{1}]  (matched)' -f $row.Name, $row.Category))
        $listed.Add($row.Name)
    }
    if ($matchedRows.Count -gt $shownRows.Count) {
        $lines.Add(('  ... {0} more matched skill(s) not shown; open .harness/skills/README.md' -f ($matchedRows.Count - $shownRows.Count)))
    }
    if ($matchedRows.Count -eq 0 -and $skillRows.Count -gt 0) {
        $lines.Add('  - no skill matched 2+ terms; open .harness/skills/README.md and pick by trigger')
    }
    if ($skillRows.Count -eq 0) {
        $lines.Add('  - no .harness/skills/README.md index; fall back to .harness/rules/ and say so')
    }
    $lines.Add('')

    $lines.Add('expected gates (stage 1/3/4/5/6/10; SQL and DDL add their own):')
    foreach ($g in $gates) { $lines.Add(('  - {0}' -f $g)) }
    $lines.Add('  - note: an L1 result from suggest-flow skips the summary gates (write .harness/changes/_small.md)')
    $lines.Add('')

    $lines.Add('tables / interfaces in scope (candidates, confirm by hand):')
    if ($tables.Count -gt 0) {
        $shownTables = @($tables | Select-Object -First 5)
        $tSuffix = if ($tables.Count -gt $shownTables.Count) { (' (+{0} more)' -f ($tables.Count - $shownTables.Count)) } else { '' }
        $lines.Add(('  tables     : {0}{1}' -f ($shownTables -join ', '), $tSuffix))
    }
    else { $lines.Add('  tables     : ' + $cnNoMatch) }
    if ($interfaces.Count -gt 0) {
        $shownInterfaces = @($interfaces | Select-Object -First 5)
        $iSuffix = if ($interfaces.Count -gt $shownInterfaces.Count) { (' (+{0} more)' -f ($interfaces.Count - $shownInterfaces.Count)) } else { '' }
        $lines.Add(('  interfaces : {0}{1}' -f ($shownInterfaces -join ', '), $iSuffix))
    }
    else { $lines.Add('  interfaces : ' + $cnNoMatch) }
    if ($tables.Count -eq 0 -and $interfaces.Count -eq 0) {
        $lines.Add(('  ({0}: .harness/wiki has no matching row; read the code, then fill the wiki)' -f $cnNoMatch))
    }

    return [pscustomobject]@{
        Report = $lines.ToArray()
        Terms = $terms
        ModuleHits = @($cardHits | ForEach-Object { $_.Name })
        AvailableCards = $allCards
        NoTriggerCards = @($noTriggerCards)
        SkillHits = $matchedSkillNames
        Tables = $tables
        Interfaces = $interfaces
        Gates = $gates.ToArray()
        LevelHint = $levelHint
        IsSql = $isSql
        IsDdl = $isDdl
        NoMatchText = $cnNoMatch
    }
}

function Invoke-PlanSelfTest {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('hb-plan-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $fails = New-Object System.Collections.Generic.List[string]
    $utf8 = New-Object System.Text.UTF8Encoding($false)

    function Assert-Case {
        param([string]$Name, [bool]$Ok)
        if ($Ok) { Write-Host ('ok: ' + $Name) }
        else { Write-Host ('[FAIL] ' + $Name) -ForegroundColor Red; $fails.Add($Name) }
    }

    $cnOrderExport = New-Cn @(0x8BA2, 0x5355, 0x5BFC, 0x51FA)
    $cnOrder = New-Cn @(0x8BA2, 0x5355)
    $cnBatch = New-Cn @(0x6279, 0x91CF)
    $cnWhen = New-Cn @(0x65F6, 0x4F7F, 0x7528)
    $cnTableHeader = New-Cn @(0x6570, 0x636E, 0x6A21, 0x578B)
    $cnApiHeader = New-Cn @(0x63A5, 0x53E3, 0x534F, 0x8BAE)

    try {
        $h = Join-Path $tmp '.harness'
        New-Item -ItemType Directory -Force -Path (Join-Path $h 'modules') | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $h 'skills') | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $h 'wiki') | Out-Null

        [System.IO.File]::WriteAllText((Join-Path $h 'modules\order.md'),
            ('# {0} (module card)' + "`n## responsibility`n" + $cnOrderExport) -f $cnOrderExport, $utf8)

        $skillLines = New-Object System.Collections.Generic.List[string]
        $skillLines.Add('# skills')
        $skillLines.Add('| category | skill | description |')
        $skillLines.Add('| --- | --- | --- |')
        $skillLines.Add(('| biz-dev | `excel-import-export` | {0} {1} {2} |' -f $cnOrderExport, $cnBatch, $cnWhen))
        for ($i = 1; $i -le 6; $i++) {
            $skillLines.Add(('| biz-dev | `skill-{0:D2}` | {1} {2} {3} |' -f $i, $cnOrderExport, $cnBatch, $cnWhen))
        }
        # Shares one term only: must not match at the >=2 threshold.
        $skillLines.Add(('| biz-dev | `med-review-skill` | {0} |' -f $cnOrder))
        [System.IO.File]::WriteAllText((Join-Path $h 'skills\README.md'), (($skillLines -join "`n") + "`n"), $utf8)

        $tableMd = ('# {0}' -f $cnTableHeader) + "`n" +
                   ('### `demo_order` ({0})' -f $cnOrderExport) + "`n" +
                   ('### `other_table` (unrelated)') + "`n" +
                   ('### `med_review_pre_tab` ({0})' -f $cnOrder) + "`n"
        [System.IO.File]::WriteAllText((Join-Path $h ('wiki\' + $cnTableHeader + '.md')), $tableMd, $utf8)

        $apiMd = ('# {0}' -f $cnApiHeader) + "`n" +
                 ('### `{0}`' -f $cnOrderExport) + "`n" +
                 ('- **GET** `/api/order/export` -- {0}' -f $cnOrderExport) + "`n" +
                 ('- **POST** `/api/unrelated` -- something else') + "`n"
        [System.IO.File]::WriteAllText((Join-Path $h ('wiki\' + $cnApiHeader + '.md')), $apiMd, $utf8)

        $plan = Invoke-Plan -RootPath $tmp -Text ($cnOrderExport + ' excel') -FeatureName 'order-export'
        $rep = @($plan.Report) -join "`n"
        Assert-Case 'plan matches the module card' ($rep -match '\[\.harness/modules/order\.md\]')
        Assert-Case 'plan matches the skill index' ($rep -match 'excel-import-export')
        Assert-Case 'plan matches the table' ($rep -match 'demo_order')
        Assert-Case 'plan matches the interface' ($rep -match '/api/order/export')
        Assert-Case 'a single shared word does not match a skill' (-not ($rep -match 'med-review-skill'))
        Assert-Case 'a single shared word does not match a table' (-not ($rep -match 'med_review_pre_tab'))
        Assert-Case 'plan lists the fixed gates' ($rep -match 'stage 1' -and $rep -match 'stage 10')
        Assert-Case 'plan shows the feature directory' ($rep -match 'order-export/summary\.md')
        Assert-Case 'plan without SQL adds no sql-review line' (-not ($rep -match '14-sql-review'))
        # The returned object keeps every hit; the report is capped so a keyword
        # sweep cannot bury the agent in a dozen "matched" rows.
        Assert-Case 'the report caps matched skills at 5' (($plan.SkillHits.Count -eq 7) -and ($rep -match 'more matched skill') -and ($rep -notmatch 'skill-05') -and ($rep -notmatch 'skill-06'))

        $plan2 = Invoke-Plan -RootPath $tmp -Text ('ddl ' + $cnOrderExport) -FeatureName ''
        $rep2 = @($plan2.Report) -join "`n"
        Assert-Case 'DDL requirement switches the hint to L3' ($plan2.LevelHint -eq 'L3')
        Assert-Case 'DDL requirement adds sql-review' ($rep2 -match '14-sql-review')
        Assert-Case 'DDL requirement adds the migration pair' ($rep2 -match 'db-migrations\.sql')
        Assert-Case 'DDL requirement adds stage 8' ($rep2 -match 'stage 8')

        # Two keyword-strong cards must not raise the prefill to L3: keyword hits
        # are a hint, and only a diff-level trigger raises the level. The old
        # prefill did raise it here, which inflated the flow before any diff.
        [System.IO.File]::WriteAllText((Join-Path $h 'modules\batch.md'),
            ('# {0} (module card)' + "`n## responsibility`n" + $cnBatch + ' ' + $cnOrderExport) -f $cnBatch, $utf8)
        $plan4 = Invoke-Plan -RootPath $tmp -Text ($cnOrderExport + ' ' + $cnBatch) -FeatureName 'order-batch'
        $rep4 = @($plan4.Report) -join "`n"
        Assert-Case 'two strong cards keep the hint at L2' ($plan4.LevelHint -eq 'L2')
        Assert-Case 'two strong cards ask for module confirmation' ($rep4 -match 'confirm touched_modules')

        # Module cards are long, so generic CRUD / UI words used to match every
        # card and push the real one out of the top-two pre-fill. A card may
        # share "query / export / add / show / manage" and still not be about
        # the requirement; only a non-generic (domain) term counts.
        $cnDict = New-Cn @(0x8BCD, 0x5178)
        $cnDictTable = New-Cn @(0x8BCD, 0x5178, 0x8868)
        $cnCost = New-Cn @(0x6210, 0x672C)
        $cnControl = New-Cn @(0x63A7, 0x5236)
        $cnSync = New-Cn @(0x540C, 0x6B65)
        $cnTask = New-Cn @(0x4EFB, 0x52A1)
        $cnQuery = New-Cn @(0x67E5, 0x8BE2)
        $cnExport = New-Cn @(0x5BFC, 0x51FA)
        $cnAdd = New-Cn @(0x65B0, 0x589E)
        $cnShow = New-Cn @(0x663E, 0x793A)
        $cnManage = New-Cn @(0x7BA1, 0x7406)
        $drift = Join-Path $tmp 'drift'
        $driftModules = Join-Path (Join-Path $drift '.harness') 'modules'
        New-Item -ItemType Directory -Force -Path $driftModules | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $driftModules 'common.md'),
            ('# {0}' -f $cnDict) + "`n" + $cnDict + ' ' + $cnDictTable + ' DictVo DictQueryCondition', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $driftModules 'cost-control-basic.md'),
            ('# {0}{1}' -f $cnCost, $cnControl) + "`n" + $cnCost + $cnControl + ' ' + $cnQuery + ' ' + $cnAdd + ' ' + $cnManage, $utf8)
        [System.IO.File]::WriteAllText((Join-Path $driftModules 'sync-data-task.md'),
            ('# {0}{1}' -f $cnSync, $cnTask) + "`n" + $cnSync + ' ' + $cnTask + ' ' + $cnQuery + ' ' + $cnExport + ' ' + $cnAdd + ' ' + $cnShow + ' ' + $cnManage, $utf8)
        $planDrift = Invoke-Plan -RootPath $drift -Text ($cnDictTable + $cnQuery + $cnExport + $cnAdd + $cnShow) -FeatureName 'dict-query'
        Assert-Case 'generic CRUD words alone do not match a module card' (-not ($planDrift.ModuleHits -contains 'sync-data-task') -and -not ($planDrift.ModuleHits -contains 'cost-control-basic'))
        Assert-Case 'the domain word still matches its module card' ((@($planDrift.ModuleHits).Count -eq 1) -and ($planDrift.ModuleHits -contains 'common'))
        $planGeneric = Invoke-Plan -RootPath $drift -Text $cnQuery -FeatureName ''
        Assert-Case 'a single generic CRUD word matches no module' (@($planGeneric.ModuleHits).Count -eq 0)

        # Structured matching: a card that declares trigger words beats a much
        # longer legacy card that only shares 2-gram fragments. This is the
        # regression for "the longest card wins" on a page-level requirement.
        $secTrigger = New-Cn @(0x89E6, 0x53D1, 0x8BCD)
        $secEntry = New-Cn @(0x5173, 0x952E, 0x5165, 0x53E3)
        $cnZiDian = New-Cn @(0x5B57, 0x5178)
        $cnStructReq = New-Cn @(0x5B57, 0x5178, 0x7BA1, 0x7406, 0x9875, 0x9762, 0x65B0, 0x589E, 0x663E, 0x793A,
            0x521B, 0x5EFA, 0x65F6, 0x95F4, 0x8303, 0x56F4, 0x67E5, 0x8BE2, 0x6761, 0x4EF6,
            0x5BFC, 0x51FA, 0x5185, 0x5BB9, 0x5305, 0x542B, 0x521B, 0x5EFA, 0x65F6, 0x95F4, 0x5B57, 0x6BB5)
        $struct = Join-Path $tmp 'struct'
        $structModules = Join-Path (Join-Path $struct '.harness') 'modules'
        New-Item -ItemType Directory -Force -Path $structModules | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $structModules 'dict-page.md'), (@(
            '# dict page',
            ('## ' + $secTrigger),
            '- ' + $cnZiDian,
            '- SYS_DICTIONARY',
            ('## ' + $secEntry),
            '| class / file | role |',
            '| --- | --- |',
            '| `DictVo` | dictionary entity |'
        ) -join "`n"), $utf8)
        [System.IO.File]::WriteAllText((Join-Path $structModules 'long-generic.md'), (@(
            '# data sync task',
            '## responsibility',
            (New-Cn @(0x521B, 0x5EFA, 0x65F6, 0x95F4, 0x8303, 0x56F4, 0x67E5, 0x8BE2, 0x6761, 0x4EF6,
                0x5185, 0x5BB9, 0x5B57, 0x6BB5, 0x5BFC, 0x51FA, 0x65B0, 0x589E, 0x663E, 0x793A, 0x7BA1, 0x7406))
        ) -join "`n"), $utf8)
        [System.IO.File]::WriteAllText((Join-Path $structModules 'push-trigger.md'), (@(
            '# message push',
            ('## ' + $secTrigger),
            '- push',
            '- message'
        ) -join "`n"), $utf8)
        $planStruct = Invoke-Plan -RootPath $struct -Text $cnStructReq -FeatureName 'dict-page'
        $repStruct = @($planStruct.Report) -join "`n"
        Assert-Case 'a declared trigger word outranks a longer legacy card' (@($planStruct.ModuleHits).Count -gt 0 -and $planStruct.ModuleHits[0] -eq 'dict-page')
        Assert-Case 'structured hits are marked in the report' ($repStruct -match 'dict-page\s+\(score\s+\d+,\s*trigger\)')
        Assert-Case 'a legacy card still matches but ranks after structured hits' (@($planStruct.ModuleHits) -contains 'long-generic' -and ([array]::IndexOf(@($planStruct.ModuleHits), 'long-generic') -gt 0))
        Assert-Case 'a card whose trigger does not appear is not matched' (-not (@($planStruct.ModuleHits) -contains 'push-trigger'))
        Assert-Case 'cards without triggers are reported for migration' (@($planStruct.NoTriggerCards) -contains 'long-generic')

        $empty = Join-Path $tmp 'empty'
        New-Item -ItemType Directory -Force -Path $empty | Out-Null
        $plan3 = Invoke-Plan -RootPath $empty -Text $cnOrderExport -FeatureName ''
        $rep3 = @($plan3.Report) -join "`n"
        Assert-Case 'empty project marks tables as not matched' ($rep3.Contains($plan3.NoMatchText))
        Assert-Case 'empty project has no invented card' (@($plan3.ModuleHits).Count -eq 0)

        # Caps: the report shows at most 5 per category; the returned object keeps
        # every hit. Removing any Select-Object -First 5 must turn these red.
        for ($i = 1; $i -le 6; $i++) {
            [System.IO.File]::WriteAllText((Join-Path $h ('modules\extra{0}.md' -f $i)),
                (('# extra {0}' -f $i) + "`n" + $cnOrderExport), $utf8)
        }
        $tableExtra = $tableMd + "`n" + ((1..6 | ForEach-Object { ('### `extra_table_{0}` ({1})' -f $_, $cnOrderExport) }) -join "`n")
        [System.IO.File]::WriteAllText((Join-Path $h ('wiki\' + $cnTableHeader + '.md')), $tableExtra, $utf8)
        $apiExtra = $apiMd + "`n" + ((1..6 | ForEach-Object { ('- **GET** `/api/extra/{0}` -- {1}' -f $_, $cnOrderExport) }) -join "`n")
        [System.IO.File]::WriteAllText((Join-Path $h ('wiki\' + $cnApiHeader + '.md')), $apiExtra, $utf8)
        $plan6 = Invoke-Plan -RootPath $tmp -Text ($cnOrderExport + ' ' + $cnBatch) -FeatureName 'caps'
        $rep6 = @($plan6.Report) -join "`n"
        Assert-Case 'module output is capped at 5' ((@($plan6.ModuleHits).Count -gt 5) -and (@([regex]::Matches($rep6, '\[\.harness/modules/')).Count -eq 5))
        Assert-Case 'table output is capped with a +N note' ($rep6 -match 'tables\s+:.*\(\+2 more\)')
        Assert-Case 'interface output is capped with a +N note' ((@($plan6.Interfaces).Count -gt 5) -and ($rep6 -match 'interfaces\s+:.*\(\+2 more\)'))
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    if ($fails.Count -gt 0) {
        Write-Host ('PLAN SELFTEST FAILED: {0} case(s)' -f $fails.Count) -ForegroundColor Red
        return 1
    }
    Write-Host 'PLAN SELFTEST OK' -ForegroundColor Green
    return 0
}

if ($SelfTest) {
    exit (Invoke-PlanSelfTest)
}

if (-not $Requirement -or $Requirement.Trim() -eq '') {
    Write-Host 'usage: harness-plan.ps1 -Requirement "<one-line request>" [-Root <dir>] [-Feature <name>]' -ForegroundColor Red
    exit 1
}

$rootPath = $Root
try { $rootPath = (Resolve-Path -LiteralPath $Root).Path }
catch {
    Write-Host ('root not found: ' + $Root) -ForegroundColor Red
    exit 1
}

$plan = Invoke-Plan -RootPath $rootPath -Text $Requirement -FeatureName $Feature
foreach ($line in @($plan.Report)) { Write-Host $line }
exit 0
