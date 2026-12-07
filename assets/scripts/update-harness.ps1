<#
  update-harness.ps1 -- upgrade an installed harness without reinstalling

  WHY
    Re-running step 0 uses Copy-Missing: it never overwrites, so an existing
    project keeps old gate scripts forever. An upgrade needs explicit rules:
    replace package-owned machinery, never touch project assets or history.

  WHAT IT DOES (prints a plan unless -Apply is given)
    scripts/*.ps1, *.py    ADD or UPDATE (the old file is backed up first)
    scripts/*.json         ADD if missing; otherwise MANUAL (project config)
    .harness/rules         ADD missing only (project-owned); a differing file is
                           MANUAL, except the red-line summary whose R5/R6 check
                           cells MERGE while project rows are kept
    .harness/wiki          ADD missing only; differing files are MANUAL
    .harness/modules       ADD missing only; differing files are MANUAL
    .harness/skills        README differing -> MANUAL (project-owned index);
                           installed skill bodies -> MANUAL, or MERGE with
                           -MergeSkills: the new template skeleton plus the
                           harness:project blocks already compiled on disk
                           (frontmatter kept, project-only blocks appended).
                           Refuses with PENDING when a project block cannot be
                           placed or an unfilled slot remains. The merged length
                           is not capped. -UpdateSkills replaces
                           only uncompiled skills (still has slot markers);
                           -ForceSkills replaces any skill. Uninstalled template
                           skills are never added (the install keeps 3-5).
    .harness/changes       _template is package-owned: ADD when missing, UPDATE
                           (backup first) when it differs; _small.md is added
                           when missing; L2/L3 history is kept; old L1 summaries
                           are COMPACTed to the upgrade backup (deleted with it
                           after verification)
    AGENTS.md              known framework lines MERGE; marked harness:upgrade
                           blocks are inserted (missing) or replaced in place;
                           all other lines are kept
    .harness/rules/flow    the flow-start-command block is replaced when the
                           project already has it; when it is missing the file
                           is MANUAL (copy the block from the package by hand)
                           -- a project rules file is never rewritten
    harness-required.json  known keys MERGE (required / requiredAnyOf / sqlGate /
                           module trigger sections and other checker blocks)
    platform agents        ADD missing, MANUAL when different
    .harness/lessons.md    moved once from .harness/metrics/lessons.md;
    .harness/lessons-promoted.txt  moved once from .harness/metrics/promoted.txt
                           (both are now tracked team files)
    .gitignore             append missing .harness/metrics/ and .harness/upgrade/
                           lines on -Apply; never rewrite the rest of the file
    .harness/.installed-version   written on -Apply, with one audit line per upgrade
    post-apply             every planned ADD/UPDATE/MOVE must exist on disk, or
                           the upgrade exits 1; a missing verify-harness.ps1 is also
                           a failure (never "verification skipped" + UPDATE OK)
    post-verify            a clean run deletes .harness/upgrade/<stamp>; -KeepBackup
                           keeps it, -SkipVerify always keeps it. -PruneBackups
                           removes older backups after a clean run.

  USAGE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\update-harness.ps1 `
      -PackagePath D:\path\to\new\harness-lifecycle
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\update-harness.ps1 `
      -PackagePath D:\path\to\new\harness-lifecycle -Apply
    ... -Apply -UpdateSkills
    ... -Apply -MergeSkills                 (keep project bindings, take new package text)
    ... -Apply -UpdateSkills -ForceSkills   (also replace compiled skills)
    ... -Apply -SkipHooks -SkipVerify
    ... -Apply -KeepBackup
    ... -Apply -PruneBackups
    ... -Apply -KeepL1          (keep old L1 summary directories)
    ... -Apply -NoMergeKnown    (print AGENTS/JSON deltas only, no known-line merge)

  EXIT CODE
    0 = dry-run completed, or apply finished and verification passed
    1 = invalid input, a copy failed, hook install failed, or verify failed

  NOTE
    Pure ASCII on purpose (PS 5.1 parses .ps1 as ANSI without a BOM).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackagePath,
    [string]$Root = (Get-Location).Path,
    [switch]$Apply,
    [switch]$UpdateSkills,
    [switch]$MergeSkills,
    [switch]$ForceSkills,
    [switch]$SkipHooks,
    [switch]$SkipVerify,
    [switch]$KeepBackup,
    [switch]$PruneBackups,
    [switch]$NoMergeKnown,
    [switch]$KeepL1,
    [switch]$NoExit
)

function Complete-Harness {
    param([int]$Code)
    if ($NoExit) { throw ('__HARNESS_EXIT__' + $Code) }
    exit $Code
}

$ErrorActionPreference = 'Stop'
$MergeKnown = -not $NoMergeKnown

# One list for both the delta report and the actual merge. Two copies used to be
# maintained by hand, so adding a key could report "by hand" while the merge
# quietly did it (or vice versa). Keep this the only place to edit.
$script:MergeKeys = @('required', 'requiredAnyOf', 'sqlGate', 'sqlReview', 'summaryContent', 'summaryLegacy', 'skillEvidence', 'recordsTracked', 'harnessTracked', 'groundingStrict', 'reviewLedger', 'reviewLedgerStrict', 'deliveryStatus', 'deliveryStatusStrict', 'requireTaskStart', 'moduleTriggerSections', 'moduleEntrySections', 'moduleTriggerStrict')

# summaryContent is the section vocabulary of the package-owned summary template.
# A renamed template heading must reach an upgraded project, but project aliases
# must survive; upgrade unions these arrays instead of copying or replacing the
# whole block. Scalars and adoption flags are deliberately not in this list.
$script:SummaryContentUnionFields = @('acceptance', 'impact', 'tasks', 'assumptions')

# reviewLedger holds two kinds of keys: the Chinese vocabulary (project-owned)
# and the terminal-state policy (package-owned). An upgraded project already has
# the block, so "copy when absent" never reaches it; without this list a new
# policy key such as findingStatuses would silently never arrive, and an old
# p2FinalStatuses could keep accepting the no-issue marker on a finding row.
$script:ReviewLedgerPolicyFields = @('findingStatuses', 'p0ReviewStatuses', 'p0MergeStatuses', 'p0FinalStatuses', 'p1FinalStatuses', 'p2FinalStatuses')
# ASCII-only spelling of the JSON note key ("_" + the two Chinese characters).
# This file must stay pure ASCII: an upgraded project reads the key back as-is.
$script:ReviewLedgerNoteKey = ('_' + [char]0x8BF4 + [char]0x660E)

$rootPath = (Resolve-Path -LiteralPath $Root).Path
$pkgPath = (Resolve-Path -LiteralPath $PackagePath).Path
$assets = Join-Path $pkgPath 'assets'
# 1.30.0 and earlier shipped the same payload under templates/. Accept that name
# so a new script can still read an old package, and tell the operator when it
# happened instead of failing with "not a harness package".
if (-not (Test-Path -LiteralPath (Join-Path $assets 'scripts\stage-gate.ps1'))) {
    $legacy = Join-Path $pkgPath 'templates'
    if (Test-Path -LiteralPath (Join-Path $legacy 'scripts\stage-gate.ps1')) {
        Write-Host '[INFO] legacy package layout (templates/); reading it as assets/' -ForegroundColor Yellow
        $assets = $legacy
    }
}

# ---------------------------------------------------------------- validate
$versionFile = Join-Path $pkgPath 'VERSION'
if (-not (Test-Path -LiteralPath $versionFile)) {
    Write-Host "not a harness package (VERSION missing): $pkgPath" -ForegroundColor Red
    Complete-Harness 1
}
if (-not (Test-Path -LiteralPath (Join-Path $assets 'scripts\stage-gate.ps1'))) {
    Write-Host "not a harness package (assets\scripts missing; legacy name is templates\scripts): $pkgPath" -ForegroundColor Red
    Complete-Harness 1
}
# The checker itself must be in the package. A truncated package used to result
# in "verification skipped" and UPDATE OK; fail before touching the project.
if (-not (Test-Path -LiteralPath (Join-Path $assets 'scripts\verify-harness.ps1'))) {
    Write-Host "package is incomplete: assets\scripts\verify-harness.ps1 missing" -ForegroundColor Red
    Complete-Harness 1
}
# A project-level skill install places the package source under a platform
# skills dir. New installs use harness-lifecycle; older installs still use
# harness-bootstrap. Keep this list in step with the VERSION fallback below.
$platformSkillDirs = @(
    (Join-Path $rootPath '.trae\skills'),
    (Join-Path $rootPath '.claude\skills'),
    (Join-Path $rootPath '.agents\skills'),
    (Join-Path $rootPath '.codebuddy\skills')
)
$skillFound = $false
foreach ($skillsDir in $platformSkillDirs) {
    $legacySkill = Join-Path $skillsDir 'harness-bootstrap'
    $currentSkill = Join-Path $skillsDir 'harness-lifecycle'
    $hasLegacy = Test-Path -LiteralPath $legacySkill
    $hasCurrent = Test-Path -LiteralPath $currentSkill
    if ($hasLegacy -and $hasCurrent) {
        Write-Host ('[WARN] both harness-lifecycle and harness-bootstrap skill dirs exist under ' + $skillsDir + '; confirm the new one loads, then remove the legacy one (the upgrade does not delete it).') -ForegroundColor Yellow
    } elseif ($hasLegacy) {
        Write-Host ('[INFO] legacy harness-bootstrap skill dir found under ' + $skillsDir + '; the upgrade still works, but new installs should use harness-lifecycle.') -ForegroundColor Yellow
    }
    if ($hasLegacy -or $hasCurrent) { $skillFound = $true }
}
if ($skillFound) {
    Write-Host '[INFO] project-level harness skill found; the assets folder is package source, not project facts (scans exclude .trae/.claude).' -ForegroundColor Yellow
}

if (-not (Test-Path -LiteralPath (Join-Path $rootPath '.harness'))) {
    Write-Host "not an installed harness (.harness missing): $rootPath" -ForegroundColor Red
    Complete-Harness 1
}

$PS = if (Get-Command powershell -ErrorAction SilentlyContinue) { 'powershell' } else { 'pwsh' }

function Read-Version {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $line = Get-Content -LiteralPath $Path -TotalCount 1 -Encoding UTF8
    if ($line -match '(\d+\.\d+\.\d+)') { return $matches[1] }
    return $null
}

function Get-Hash {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

$newVersion = Read-Version $versionFile
if (-not $newVersion) {
    Write-Host "cannot read a x.y.z version from $versionFile" -ForegroundColor Red
    Complete-Harness 1
}

# The marker is new; older installs do not have it. Fall back to the skill copy
# in the project so the first upgrade can still name the old version.
$installedVersion = Read-Version (Join-Path $rootPath '.harness\.installed-version')
if (-not $installedVersion) {
    foreach ($p in @(
        (Join-Path $rootPath '.trae\skills\harness-lifecycle\VERSION'),
        (Join-Path $rootPath '.claude\skills\harness-lifecycle\VERSION'),
        (Join-Path $rootPath '.agents\skills\harness-lifecycle\VERSION'),
        (Join-Path $rootPath '.codebuddy\skills\harness-lifecycle\VERSION'),
        (Join-Path $rootPath '.trae\skills\harness-bootstrap\VERSION'),
        (Join-Path $rootPath '.claude\skills\harness-bootstrap\VERSION'),
        (Join-Path $rootPath '.agents\skills\harness-bootstrap\VERSION'),
        (Join-Path $rootPath '.codebuddy\skills\harness-bootstrap\VERSION')
    )) {
        $installedVersion = Read-Version $p
        if ($installedVersion) { break }
    }
}
if (-not $installedVersion) { $installedVersion = 'unknown' }

# --------------------------------------------------------------- plan model
$plan = New-Object System.Collections.Generic.List[object]
function Add-Plan {
    param([string]$Action, [string]$Rel, [string]$Source, [string]$Detail)
    $plan.Add([pscustomobject]@{
        Action = $Action
        Rel    = $Rel
        Source = $Source
        Detail = $Detail
    })
}

# Read a string array from a parsed JSON node. Missing / null / empty values are
# an empty list, so the delta report and the merge see the same input.
function Get-JsonStringArray {
    param($Node, [string]$Name)
    if ($null -eq $Node) { return @() }
    $prop = $Node.PSObject.Properties[$Name]
    if (-not $prop -or $null -eq $prop.Value) { return @() }
    return @($prop.Value | Where-Object { $null -ne $_ -and ([string]$_).Length -gt 0 } | ForEach-Object { [string]$_ })
}

# Merge one reviewLedger policy list. The package list is the base, but a project
# may have added its own vocabulary (localized statuses) to reviewLedger.statuses;
# replacing wholesale would reject every existing record. Keep project values
# that are declared in its own statuses and are not the no-issue marker (which
# must never be legal on a finding row). Empty project statuses means the block
# is not really configured, so the package policy wins.
function Get-MergedReviewPolicy {
    param($SrcLedger, $DstLedger, [string]$Field)
    $srcVals = @(Get-JsonStringArray $SrcLedger $Field)
    if ($srcVals.Count -eq 0) { return @() }
    $dstStatuses = @(Get-JsonStringArray $DstLedger 'statuses')
    if ($dstStatuses.Count -eq 0) { return $srcVals }
    $noIssue = ''
    if ($DstLedger.PSObject.Properties['noIssueStatus']) { $noIssue = [string]$DstLedger.noIssueStatus }
    $merged = @($srcVals)
    foreach ($v in @(Get-JsonStringArray $DstLedger $Field)) {
        if ($noIssue -and $v -eq $noIssue) { continue }
        if ($dstStatuses -notcontains $v) { continue }
        if ($merged -notcontains $v) { $merged += $v }
    }
    return $merged
}

# JSON config is project-owned, so the upgrade never rewrites it. It must still
# tell the user WHAT to merge: a new required entry or the sqlGate flag that an
# old install does not have yet is otherwise invisible.
function Get-RequiredDelta {
    param([string]$SourcePath, [string]$DestPath)
    try {
        $src = (Get-Content -LiteralPath $SourcePath -Raw -Encoding UTF8) | ConvertFrom-Json
        $dst = (Get-Content -LiteralPath $DestPath -Raw -Encoding UTF8) | ConvertFrom-Json
        $parts = @()
        $missing = @($src.required | Where-Object { @($dst.required) -notcontains $_ })
        if ($missing.Count -gt 0) { $parts += ('add required: ' + ($missing -join ', ')) }
        $removed = @($dst.required | Where-Object { @($src.required) -notcontains $_ })
        if ($removed.Count -gt 0) { $parts += ('remove required: ' + ($removed -join ', ')) }
        $srcAnyOf = @()
        if (($src.PSObject.Properties.Name -contains 'requiredAnyOf') -and $src.requiredAnyOf) {
            $srcAnyOf = @($src.requiredAnyOf)
        }
        $dstHasAnyOf = (($dst.PSObject.Properties.Name -contains 'requiredAnyOf') -and $dst.requiredAnyOf)
        if ($srcAnyOf.Count -gt 0 -and -not $dstHasAnyOf) {
            $groups = @($srcAnyOf | ForEach-Object { '[' + (@($_ ) -join ' | ') + ']' })
            $parts += ('add requiredAnyOf: ' + ($groups -join ', '))
        }
        $srcHasFlag = ($src.PSObject.Properties.Name -contains 'sqlGate')
        $dstHasFlag = ($dst.PSObject.Properties.Name -contains 'sqlGate')
        if ($srcHasFlag -and -not $dstHasFlag) {
            $parts += ('add sqlGate: ' + [string]$src.sqlGate)
        } elseif ($srcHasFlag -and $dstHasFlag -and ([bool]$src.sqlGate -ne [bool]$dst.sqlGate)) {
            $parts += ('sqlGate differs: project=' + [string]$dst.sqlGate + ' package=' + [string]$src.sqlGate)
        }
        # Configuration blocks that the checkers read. A new script with an old
        # config silently skips its new check (check-summary returns early when
        # sqlReview / summaryContent is absent), so these must be named.
        foreach ($key in @('sqlReview', 'summaryContent', 'skillEvidence', 'recordsTracked', 'reviewLedger', 'deliveryStatus', 'moduleTriggerSections', 'moduleEntrySections', 'moduleTriggerStrict')) {
            $srcHas = ($src.PSObject.Properties.Name -contains $key)
            $dstHas = ($dst.PSObject.Properties.Name -contains $key)
            if ($srcHas -and -not $dstHas) { $parts += ('add ' + $key + ' (new config block)') }
        }
        # summaryContent arrays are unioned by Merge-RequiredJson. If the block
        # already exists but predates a renamed template heading, the generic
        # "block present" check above would hide the drift; name the needles.
        if (($src.PSObject.Properties.Name -contains 'summaryContent') -and
            ($dst.PSObject.Properties.Name -contains 'summaryContent') -and
            ($null -ne $dst.summaryContent) -and
            ($dst.summaryContent -is [pscustomobject])) {
            foreach ($field in $script:SummaryContentUnionFields) {
                $srcVals = @(Get-JsonStringArray $src.summaryContent $field)
                $dstVals = @(Get-JsonStringArray $dst.summaryContent $field)
                $missing = @($srcVals | Where-Object { $dstVals -notcontains $_ })
                if ($missing.Count -gt 0) {
                    $parts += ('summaryContent.' + $field + ' + ' + ($missing -join ', '))
                }
            }
        } elseif (($src.PSObject.Properties.Name -contains 'summaryContent') -and
                  ($dst.PSObject.Properties.Name -contains 'summaryContent')) {
            # A project may disable the content checks with null (or a malformed
            # value); the merge preserves that choice instead of failing.
            $parts += 'summaryContent is null/non-object; left as-is (content checks disabled)'
        }
        # reviewLedger policy fields are replaced by the package value. A finding
        # row may not end as the no-issue marker, so name the drift before it
        # reaches an upgraded project.
        if (($src.PSObject.Properties.Name -contains 'reviewLedger') -and
            ($dst.PSObject.Properties.Name -contains 'reviewLedger') -and
            ($null -ne $dst.reviewLedger) -and
            ($dst.reviewLedger -is [pscustomobject])) {
            foreach ($field in $script:ReviewLedgerPolicyFields) {
                $mergedVals = @(Get-MergedReviewPolicy -SrcLedger $src.reviewLedger -DstLedger $dst.reviewLedger -Field $field)
                if ($mergedVals.Count -eq 0) { continue }
                $dstVals = @(Get-JsonStringArray $dst.reviewLedger $field)
                if (($mergedVals -join '|') -ne ($dstVals -join '|')) {
                    $parts += ('reviewLedger.' + $field + ': ' + ($dstVals -join ',') + ' -> ' + ($mergedVals -join ','))
                }
            }
        }
        # groundingStrict is a migration default, not a copy: a fresh install is
        # strict, but an upgraded project would go red on day one (its installed
        # skills predate the anchors), so the merge adds false and says why.
        if (($src.PSObject.Properties.Name -contains 'groundingStrict') -and
            -not ($dst.PSObject.Properties.Name -contains 'groundingStrict')) {
            $parts += 'add groundingStrict: false (upgrade keeps WARN; set true after the anchors are filled)'
        }
        # reviewLedgerStrict follows the same migration rule: an old project has no
        # review table yet, so its first check must warn instead of failing.
        if (($src.PSObject.Properties.Name -contains 'reviewLedgerStrict') -and
            -not ($dst.PSObject.Properties.Name -contains 'reviewLedgerStrict')) {
            $parts += 'add reviewLedgerStrict: false (upgrade keeps WARN; set true after the first review table is filled)'
        }
        if (($src.PSObject.Properties.Name -contains 'deliveryStatusStrict') -and
            -not ($dst.PSObject.Properties.Name -contains 'deliveryStatusStrict')) {
            $parts += 'add deliveryStatusStrict: false (upgrade keeps WARN; set true after the first delivery_status is filled)'
        }
        # requireTaskStart is a gate, not an optional feature: a project that
        # never ran harness-start would otherwise keep "code first, summary
        # later" unobservable. New keys are added as true; an existing false is
        # flipped ONCE when the old note still describes the old default (the
        # previous releases wrote false for everyone, so a bare false is not
        # evidence of a deliberate choice). A project that really wants it off
        # edits its note too, and then this branch leaves it alone.
        if (($src.PSObject.Properties.Name -contains 'requireTaskStart') -and
            -not ($dst.PSObject.Properties.Name -contains 'requireTaskStart')) {
            $parts += 'add requireTaskStart: true (task-start gate on; set false only with a stated reason)'
        } elseif (($src.PSObject.Properties.Name -contains 'requireTaskStart') -and
                  ($dst.PSObject.Properties.Name -contains 'requireTaskStart') -and
                  ($dst.requireTaskStart -eq $false) -and
                  (Test-OldTaskStartNote $dst)) {
            $parts += 'requireTaskStart: false -> true (the old default note says false; the gate is on now, set it back with a stated reason if you really want it off)'
        }
        # Documentation keys are skipped by the unknown-key report, so the note
        # that explains a new switch has to be named here or it disappears.
        foreach ($p in @($src.PSObject.Properties)) {
            if (-not $p.Name.StartsWith('_requireTaskStart') -and -not $p.Name.StartsWith('_summaryLegacy')) { continue }
            if ($dst.PSObject.Properties.Name -contains $p.Name) { continue }
            $parts += ('add ' + $p.Name + ' (config note)')
        }
        # The legacy-record cutoff itself is a new key: name it so the upgrade
        # report does not leave the reader guessing why an old summary still fails.
        if (($src.PSObject.Properties.Name -contains 'summaryLegacy') -and
            -not ($dst.PSObject.Properties.Name -contains 'summaryLegacy')) {
            $parts += 'add summaryLegacy { before: "" } (historical-record exemption is off until a cutoff date is set)'
        }
        # Old projects that followed the previous "delete the rule" opt-out may
        # have left the gate scripts behind. Without this hint the new pair
        # contract would fail their next verify with no explanation.
        $dstRules = @(Get-ChildItem -LiteralPath (Join-Path $rootPath '.harness\rules') -Filter 'SQL*.md' -File -Force -ErrorAction SilentlyContinue)
        $dstGate = @(
            (Join-Path $rootPath 'scripts\sql-review-gate.ps1'),
            (Join-Path $rootPath 'scripts\sql-review-gate.py')
        ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
        if (-not $dstHasFlag -and $dstRules.Count -eq 0 -and @($dstGate).Count -gt 0) {
            $parts += 'legacy SQL opt-out left sql-review-gate.* behind: delete it or add "sqlGate": false'
        }
        # Keys the package ships but this script does not merge are the silent
        # failure class: the new script reads them, the old project lacks them,
        # and the check quietly does nothing. One line, not one per key -- eight
        # separate lines on every upgrade is noise people learn to skip.
        $unknown = @()
        foreach ($p in @($src.PSObject.Properties.Name)) {
            if ($p.StartsWith('_')) { continue }
            if ($script:MergeKeys -contains $p) { continue }
            if ($dst.PSObject.Properties.Name -contains $p) {
                # Present but empty is the same silent skip: the checkers test
                # the value, not the key.
                $v = $dst.$p
                $isEmpty = ($null -eq $v) -or (($v -is [array]) -and (@($v).Count -eq 0))
                if (-not $isEmpty) { continue }
            }
            $unknown += $p
        }
        if ($unknown.Count -gt 0) {
            # Show them all (capped) so a newly added key is actually visible;
            # truncating at 6 is how the one that matters gets hidden.
            $cap = 12
            $shown = @($unknown | Select-Object -First $cap) -join ', '
            if ($unknown.Count -gt $cap) { $shown += (', +' + ($unknown.Count - $cap) + ' more') }
            $parts += ('add ' + $unknown.Count + ' key(s) by hand (not in the merge whitelist): ' + $shown)
        }
        return ($parts -join '; ')
    } catch {
        return ('delta unavailable: ' + $_.Exception.Message)
    }
}

# A previous release shipped requireTaskStart=false and said so in the note that
# travels with the key (both the Chinese and the English note spell the literal
# "false"). An existing bare false is therefore the OLD default, not a decision;
# a project that really wants it off writes its own note and no longer mentions
# the old default. Matching only the ASCII word keeps this script ASCII.
function Test-OldTaskStartNote {
    param($Dst)
    foreach ($p in @($Dst.PSObject.Properties)) {
        if (-not $p.Name.StartsWith('_requireTaskStart')) { continue }
        $v = [string]$p.Value
        if ($v -match '(?i)false|opt-in') { return $true }
    }
    return $false
}

# Merge only known framework lines into AGENTS.md; every other project line is
# kept. The markers are ASCII so this script stays pure ASCII.
function Replace-TableThirdCell {
    param([string]$Line, [string]$SourceLine)
    $dstCells = @($Line.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
    $srcCells = @($SourceLine.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
    if ($dstCells.Count -lt 3 -or $srcCells.Count -lt 3) { return $Line }
    return '| ' + $dstCells[0] + ' | ' + $dstCells[1] + ' | ' + $srcCells[2] + ' |'
}

# Split a markdown table row on unescaped pipes: a command cell may contain a
# literal "\|" (the red-line row pipes git diff into powershell), and a plain
# -split '\|' turns that one cell into two, which shifts every later column.
function Split-TableCells {
    param([string]$Line)
    $t = $Line.Trim()
    if ($t.StartsWith('|')) { $t = $t.Substring(1) }
    if ($t.EndsWith('|')) { $t = $t.Substring(0, $t.Length - 1) }
    return @($t -split '(?<!\\)\|' | ForEach-Object { $_.Trim() })
}

# The run-commands table may carry a module column (and a trailing note column).
# Copying the template's two-column row over a three-column one dropped the
# module cell, so a row the project had scoped to a module turned into a
# malformed one and stage-gate read the command as the module name. Only the
# command cell is framework-owned: replace the cell that holds the old scanner
# command and keep every other cell, whatever the column order is.
function Merge-CommandRow {
    param([string]$Line, [string]$SourceLine)
    $dstCells = @(Split-TableCells $Line)
    $srcCells = @(Split-TableCells $SourceLine)
    if ($dstCells.Count -lt 2 -or $srcCells.Count -lt 2) { return $SourceLine }
    $newCmd = $srcCells[$srcCells.Count - 1]
    for ($i = 0; $i -lt $dstCells.Count; $i++) {
        if ($dstCells[$i] -match 'red-line-scan\.ps1') {
            $dstCells[$i] = $newCmd
            return '| ' + ($dstCells -join ' | ') + ' |'
        }
    }
    return $SourceLine
}

function Merge-AgentsKnown {
    param([string]$Dst, [string]$Src)
    $srcLines = [System.IO.File]::ReadAllLines($Src, [System.Text.Encoding]::UTF8)
    $dstLines = [System.IO.File]::ReadAllLines($Dst, [System.Text.Encoding]::UTF8)
    $srcRed = @($srcLines | Where-Object { $_ -match 'red-line-scan\.ps1' -and $_ -match 'DiffFromStdin' })[0]
    $srcR5 = @($srcLines | Where-Object { $_ -match '^\| R5 ' })[0]
    $srcR6 = @($srcLines | Where-Object { $_ -match '^\| R6 ' })[0]
    $srcSummary = @($srcLines | Where-Object { $_ -match 'check-summary\.ps1' -and $_ -match '_small\.md' -and $_ -match 'Stage initial' })[0]
    $srcSql = @($srcLines | Where-Object { $_ -match 'sql_review' -and $_ -match '\.harness/rules/SQL' })[0]
    $srcTask = @($srcLines | Where-Object { $_ -match 'lesson_id' -and $_ -match 'pre-commit' -and $_ -match 'check-summary\.ps1' })[0]
    # The record-association discipline line carries this ASCII anchor; matching
    # it keeps the script ASCII while new installs get the new gate rule.
    $srcRecord = @($srcLines | Where-Object { $_ -match 'HARNESS_ALLOW_NO_RECORD' })[0]

    $out = @()
    $changed = $false
    # Pre-scan avoids a duplicate: an old file may already carry the record line
    # below the task line, and the task branch would otherwise insert it again.
    $recordSeen = (@($dstLines | Where-Object { $_ -match 'HARNESS_ALLOW_NO_RECORD' }).Count -gt 0)
    foreach ($line in $dstLines) {
        if ($srcRed -and $line -match '^\|' -and $line -match 'red-line-scan\.ps1' -and $line -match '-Files') {
            $new = Merge-CommandRow $line $srcRed
            if ($new -ne $line) { $changed = $true }
            $out += $new; continue
        }
        if ($srcR5 -and $line -match '^\| R5 ') {
            $new = Replace-TableThirdCell $line $srcR5
            if ($new -ne $line) { $changed = $true }
            $out += $new; continue
        }
        if ($srcR6 -and $line -match '^\| R6 ') {
            $new = Replace-TableThirdCell $line $srcR6
            if ($new -ne $line) { $changed = $true }
            $out += $new; continue
        }
        if ($srcSummary -and $line -match 'check-summary\.ps1' -and $line -match 'Stage initial' -and $line -match 'summary\.md') {
            if ($line -ne $srcSummary) { $changed = $true }
            $out += $srcSummary; continue
        }
        if ($srcRecord -and $line -match 'HARNESS_ALLOW_NO_RECORD') {
            if ($line -ne $srcRecord) { $changed = $true }
            $out += $srcRecord; $recordSeen = $true; continue
        }
        # Task row before SQL row: the summary-discipline line also mentions
        # sql_review and pre-commit, so a broader SQL match would swallow it.
        # All three anchors are needed: the file-index row for lessons.md also
        # mentions lesson_id, and matching that would inject the rule into a table.
        if ($srcTask -and $line -match 'lesson_id' -and $line -match 'pre-commit' -and $line -match 'check-summary\.ps1') {
            if ($line -ne $srcTask) { $changed = $true }
            $out += $srcTask
            # Older AGENTS.md files end the discipline list at this line; append
            # the new record-association rule right after it once.
            if ($srcRecord -and -not $recordSeen) {
                $out += $srcRecord; $recordSeen = $true; $changed = $true
            }
            continue
        }
        if ($srcSql -and $line -match 'sql_review:') {
            if ($line -ne $srcSql) { $changed = $true }
            $out += $srcSql; continue
        }
        $out += $line
    }
    if ($srcRecord -and -not $recordSeen) {
        Write-Host '[WARN] AGENTS.md has no task-summary anchor (lesson_id + pre-commit + check-summary.ps1); add the record-association line by hand' -ForegroundColor Yellow
    }
    if ($changed) {
        # Keep the project's line ending: rewriting an LF file as CRLF turns a
        # one-line merge into a whole-file diff.
        $raw = [System.IO.File]::ReadAllText($Dst, [System.Text.Encoding]::UTF8)
        $nl = if ($raw -match "`r`n") { "`r`n" } else { "`n" }
        [System.IO.File]::WriteAllText($Dst, (($out -join $nl) + $nl), (New-Object System.Text.UTF8Encoding($false)))
    }
    return $changed
}

# Same known-row merge for the project's coding-rules red-line summary: only
# the scripted-check cell of R5/R6 is framework-owned, the rule names are kept.
# The target is identified by its R5/R6 table rows, not by file name, so this
# script can stay pure ASCII (the real file name is Chinese).
function Test-RedlineTable {
    param([string]$Path)
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    $r5 = @($lines | Where-Object { $_ -match '^\| R5 ' }).Count
    $r6 = @($lines | Where-Object { $_ -match '^\| R6 ' }).Count
    return ($r5 -gt 0 -and $r6 -gt 0)
}

function Merge-RedlineRows {
    param([string]$Dst, [string]$Src)
    $srcLines = [System.IO.File]::ReadAllLines($Src, [System.Text.Encoding]::UTF8)
    $dstLines = [System.IO.File]::ReadAllLines($Dst, [System.Text.Encoding]::UTF8)
    $srcR5 = @($srcLines | Where-Object { $_ -match '^\| R5 ' })[0]
    $srcR6 = @($srcLines | Where-Object { $_ -match '^\| R6 ' })[0]
    $out = @()
    $changed = $false
    foreach ($line in $dstLines) {
        if ($srcR5 -and $line -match '^\| R5 ') {
            $new = Replace-TableThirdCell $line $srcR5
            if ($new -ne $line) { $changed = $true }
            $out += $new; continue
        }
        if ($srcR6 -and $line -match '^\| R6 ') {
            $new = Replace-TableThirdCell $line $srcR6
            if ($new -ne $line) { $changed = $true }
            $out += $new; continue
        }
        $out += $line
    }
    if ($changed) {
        [System.IO.File]::WriteAllText($Dst, (($out -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    return $changed
}

# ------------------------------------------------- marked upgrade blocks
# Some framework paragraphs are copied into project files verbatim but carry no
# table row to match on (the entry command in AGENTS.md, the flow entry line in
# the process rules). The package wraps them in harness:upgrade blocks with an
# id, so the upgrade can replace exactly that paragraph and keep every other
# project line. Project text is never moved: a missing block in a rules file is
# reported as MANUAL instead of being inserted into a hand-written file.
function Get-UpgradeBlocks {
    param([string[]]$Lines)
    $blocks = @()
    $open = -1
    $openId = ''
    $beginPat = '<!--\s*harness:upgrade:begin\s+id=([A-Za-z0-9][A-Za-z0-9-]*)\s*-->'
    $endPat = '<!--\s*harness:upgrade:end(?:\s+id=[A-Za-z0-9-]+)?\s*-->'
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($open -lt 0) {
            if ($Lines[$i] -match $beginPat) {
                $open = $i
                $openId = $matches[1]
            }
        } elseif ($Lines[$i] -match $endPat) {
            $blocks += [pscustomobject]@{ Id = $openId; Begin = $open; End = $i }
            $open = -1
        }
    }
    return $blocks
}

function Test-UpgradeBlockFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    return (@(Get-UpgradeBlocks $lines).Count -gt 0)
}

# Replace every block the package owns; insert a missing block after the first
# heading (and drop an unmarked older copy of the same paragraph so the upgrade
# does not leave it twice). -PlanOnly computes the same detail without writing.
function Merge-MarkedBlocks {
    param([string]$DstPath, [string]$SrcPath, [switch]$PlanOnly)
    $srcLines = [System.IO.File]::ReadAllLines($SrcPath, [System.Text.Encoding]::UTF8)
    $srcBlocks = @(Get-UpgradeBlocks $srcLines)
    if ($srcBlocks.Count -eq 0) {
        return [pscustomobject]@{ Changed = $false; Detail = '' }
    }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in [System.IO.File]::ReadAllLines($DstPath, [System.Text.Encoding]::UTF8)) { $out.Add($l) }
    $changed = $false
    $notes = @()

    foreach ($b in $srcBlocks) {
        $block = @()
        for ($k = $b.Begin; $k -le $b.End; $k++) { $block += $srcLines[$k] }

        $lines = @($out)
        $here = @(Get-UpgradeBlocks $lines | Where-Object { $_.Id -eq $b.Id }) | Select-Object -First 1
        if ($here) {
            $same = (($here.End - $here.Begin + 1) -eq $block.Count)
            if ($same) {
                for ($k = 0; $k -lt $block.Count; $k++) {
                    if ($lines[$here.Begin + $k] -ne $block[$k]) { $same = $false; break }
                }
            }
            if ($same) {
                $notes += ($b.Id + ' block current')
                continue
            }
            $newLines = @()
            if ($here.Begin -gt 0) { $newLines += $lines[0..($here.Begin - 1)] }
            $newLines += $block
            if ($here.End + 1 -lt $lines.Count) { $newLines += $lines[($here.End + 1)..($lines.Count - 1)] }
            $out = New-Object System.Collections.Generic.List[string]
            foreach ($l in $newLines) { $out.Add($l) }
            $changed = $true
            $notes += ($b.Id + ' block replaced')
            continue
        }

        # Missing block: insert after the first heading line, one blank line on
        # each side, and keep the rest of the file untouched.
        $heading = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^#\s') { $heading = $i; break }
        }
        if ($heading -lt 0) {
            # No heading at all: fall back to "after the first line" instead of
            # dropping the block above the file's own opening line.
            if ($lines.Count -gt 0) {
                $head = @($lines[0])
                $rest = if ($lines.Count -gt 1) { @($lines[1..($lines.Count - 1)]) } else { @() }
            } else {
                $head = @()
                $rest = @()
            }
        } else {
            $at = $heading + 1
            while ($at -lt $lines.Count -and $lines[$at].Trim() -eq '') { $at++ }
            $head = @($lines[0..$heading])
            $rest = if ($at -lt $lines.Count) { @($lines[$at..($lines.Count - 1)]) } else { @() }
        }
        $newLines = @($head) + @('') + @($block) + @('') + @($rest)

        # An install that predates the marker carries the same paragraph without
        # it; keeping both would duplicate the rule on every upgraded project.
        $content = @()
        for ($k = $b.Begin + 1; $k -lt $b.End; $k++) { $content += $srcLines[$k] }
        if ($content.Count -gt 0) {
            $marked = @(Get-UpgradeBlocks $newLines)
            $hit = -1
            $seen = $false
            for ($i = 0; $i -lt $newLines.Count; $i++) {
                if ($newLines[$i] -ne $content[0]) { continue }
                $inside = $false
                foreach ($mb in $marked) {
                    if ($i -ge $mb.Begin -and $i -le $mb.End) { $inside = $true; break }
                }
                if ($inside) { continue }
                $seen = $true
                if (($i + $content.Count) -gt $newLines.Count) { continue }
                $ok = $true
                for ($k = 0; $k -lt $content.Count; $k++) {
                    if ($newLines[$i + $k] -ne $content[$k]) { $ok = $false; break }
                }
                if ($ok) { $hit = $i; break }
            }
            if ($hit -ge 0) {
                $trimmed = @()
                if ($hit -gt 0) { $trimmed += $newLines[0..($hit - 1)] }
                $after = $hit + $content.Count
                if ($after -lt $newLines.Count) {
                    # Do not leave two blank lines where the old copy was.
                    if ($trimmed.Count -gt 0 -and $trimmed[$trimmed.Count - 1].Trim() -eq '' -and
                        $newLines[$after].Trim() -eq '') { $after++ }
                    $trimmed += $newLines[$after..($newLines.Count - 1)]
                }
                $newLines = $trimmed
            } elseif ($seen) {
                # De-duplication is an exact match. A hand-edited older copy is
                # close but not identical, so it stays and the file may now hold
                # the paragraph twice; that needs a human, not a guess.
                Write-Host ("[WARN] $DstPath may duplicate the old unmarked " + $b.Id + " paragraph; confirm by hand") -ForegroundColor Yellow
            }
        }

        $out = New-Object System.Collections.Generic.List[string]
        foreach ($l in $newLines) { $out.Add($l) }
        $changed = $true
        $notes += ($b.Id + ' block inserted')
    }

    if ($changed -and -not $PlanOnly) {
        $raw = [System.IO.File]::ReadAllText($DstPath, [System.Text.Encoding]::UTF8)
        $nl = if ($raw -match "`r`n") { "`r`n" } else { "`n" }
        [System.IO.File]::WriteAllText($DstPath, ((@($out) -join $nl) + $nl), (New-Object System.Text.UTF8Encoding($false)))
    }
    $detail = (@($notes) -join ', ') + '; other lines kept'
    return [pscustomobject]@{ Changed = $changed; Detail = $detail }
}

# Merge known keys into scripts/harness-required.json; keep every project-owned
# key and value that is not part of the known set.
function Merge-RequiredJson {
    # Keep the path and the parsed document in differently named variables:
    # PowerShell is case-insensitive, so a local $dst would silently overwrite
    # the $Dst parameter and WriteAllText would turn the object into a filename.
    param([string]$DstPath, [string]$SrcPath)
    $src = (Get-Content -LiteralPath $SrcPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $cfg = (Get-Content -LiteralPath $DstPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $req = @($cfg.required)
    foreach ($r in @($src.required)) {
        if ($req -notcontains $r) { $req += $r }
    }
    # The scanner moved from required to requiredAnyOf in 1.25.
    $req = @($req | Where-Object { $_ -ne 'scripts/red-line-scan.ps1' })
    if ($cfg.PSObject.Properties.Name -contains 'required') { $cfg.required = $req }
    else { $cfg | Add-Member -NotePropertyName required -NotePropertyValue $req }
    if (($src.PSObject.Properties.Name -contains 'requiredAnyOf') -and
        -not ($cfg.PSObject.Properties.Name -contains 'requiredAnyOf')) {
        $cfg | Add-Member -NotePropertyName requiredAnyOf -NotePropertyValue $src.requiredAnyOf
    }
    if (($src.PSObject.Properties.Name -contains 'sqlGate') -and
        -not ($cfg.PSObject.Properties.Name -contains 'sqlGate')) {
        $cfg | Add-Member -NotePropertyName sqlGate -NotePropertyValue $src.sqlGate
    }
    # sqlReview / summaryContent are the config behind the content checks. They
    # are new keys in 1.29-1.31; without them the new check-summary silently
    # returns early, so an upgrade would ship the script but not the gate.
    # Derived from $script:MergeKeys so the report and the merge cannot drift.
    $copyKeys = @($script:MergeKeys | Where-Object { @('required', 'requiredAnyOf', 'sqlGate', 'groundingStrict', 'reviewLedgerStrict', 'deliveryStatusStrict', 'requireTaskStart') -notcontains $_ })
    foreach ($key in $copyKeys) {
        if (($src.PSObject.Properties.Name -contains $key) -and
            -not ($cfg.PSObject.Properties.Name -contains $key)) {
            $cfg | Add-Member -NotePropertyName $key -NotePropertyValue $src.$key
        }
    }
    # summaryContent is tied to the package-owned template: a renamed default
    # heading must reach an upgraded project, while project-specific aliases
    # stay. Union the known arrays; unknown keys and every other config block
    # remain project-owned.
    # A project may set summaryContent to null/string to disable the content
    # checks; preserve that explicit choice instead of failing on Add-Member.
    if (($src.PSObject.Properties.Name -contains 'summaryContent') -and
        ($cfg.PSObject.Properties.Name -contains 'summaryContent') -and
        ($null -ne $cfg.summaryContent) -and
        ($cfg.summaryContent -is [pscustomobject])) {
        foreach ($field in $script:SummaryContentUnionFields) {
            $srcVals = @(Get-JsonStringArray $src.summaryContent $field)
            if ($srcVals.Count -eq 0) { continue }
            $dstVals = @(Get-JsonStringArray $cfg.summaryContent $field)
            $merged = @($dstVals)
            foreach ($v in $srcVals) {
                if ($merged -notcontains $v) { $merged += $v }
            }
            if ($merged.Count -eq $dstVals.Count) { continue }
            if ($cfg.summaryContent.PSObject.Properties.Name -contains $field) {
                $cfg.summaryContent.$field = $merged
            } else {
                $cfg.summaryContent | Add-Member -NotePropertyName $field -NotePropertyValue $merged
            }
        }
    }
    # Migration default: false keeps the old WARN behaviour for a project whose
    # skills were compiled before the strict check existed.
    if (($src.PSObject.Properties.Name -contains 'groundingStrict') -and
        -not ($cfg.PSObject.Properties.Name -contains 'groundingStrict')) {
        $cfg | Add-Member -NotePropertyName groundingStrict -NotePropertyValue $false
    }
    # reviewLedger: replace the package-owned policy lists (findingStatuses and
    # the per-severity terminal states). Copying only when the block is absent
    # left upgraded projects with the old P2 list that allowed "not applicable"
    # on a real finding, so the template and the gate kept disagreeing there.
    if (($src.PSObject.Properties.Name -contains 'reviewLedger') -and
        ($cfg.PSObject.Properties.Name -contains 'reviewLedger') -and
        ($null -ne $cfg.reviewLedger) -and
        ($cfg.reviewLedger -is [pscustomobject])) {
        foreach ($field in $script:ReviewLedgerPolicyFields) {
            $srcProp = $src.reviewLedger.PSObject.Properties[$field]
            if (-not $srcProp) { continue }
            $mergedVals = @(Get-MergedReviewPolicy -SrcLedger $src.reviewLedger -DstLedger $cfg.reviewLedger -Field $field)
            $dstProp = $cfg.reviewLedger.PSObject.Properties[$field]
            if ($dstProp) { $cfg.reviewLedger.$field = $mergedVals }
            else { $cfg.reviewLedger | Add-Member -NotePropertyName $field -NotePropertyValue $mergedVals }
        }
        # The explanation is package-owned prose; leaving the old one behind
        # keeps telling readers that "not applicable" is a legal finding state.
        $noteProp = $src.reviewLedger.PSObject.Properties[$script:ReviewLedgerNoteKey]
        if ($noteProp) {
            $cfg.reviewLedger | Add-Member -NotePropertyName $script:ReviewLedgerNoteKey -NotePropertyValue $noteProp.Value -Force
        }
    }
    # Same migration default for the review ledger: an upgraded project has no
    # review table yet, so strict would fail it on day one.
    if (($src.PSObject.Properties.Name -contains 'reviewLedgerStrict') -and
        -not ($cfg.PSObject.Properties.Name -contains 'reviewLedgerStrict')) {
        $cfg | Add-Member -NotePropertyName reviewLedgerStrict -NotePropertyValue $false
    }
    # Same migration default for the delivery status: old summaries have no
    # delivery_status yet, so strict would fail them on day one.
    if (($src.PSObject.Properties.Name -contains 'deliveryStatusStrict') -and
        -not ($cfg.PSObject.Properties.Name -contains 'deliveryStatusStrict')) {
        $cfg | Add-Member -NotePropertyName deliveryStatusStrict -NotePropertyValue $false
    }
    # Same migration for the task-start gate: it defaults to true, so the merge
    # writes true as well. An existing false is flipped when its note still
    # describes the old default -- otherwise every upgraded project would keep
    # the gate off forever while believing it had adopted it.
    if (($src.PSObject.Properties.Name -contains 'requireTaskStart')) {
        if (-not ($cfg.PSObject.Properties.Name -contains 'requireTaskStart')) {
            $cfg | Add-Member -NotePropertyName requireTaskStart -NotePropertyValue $true
        } elseif (($cfg.requireTaskStart -eq $false) -and (Test-OldTaskStartNote $cfg)) {
            $cfg.requireTaskStart = $true
        }
    }
    # Copy the explanatory note for the new switch (name is matched by prefix so
    # this script stays pure ASCII). An outdated note is replaced: leaving the old
    # "default false" sentence next to a true value would mislead the next reader.
    foreach ($p in @($src.PSObject.Properties)) {
        if (-not $p.Name.StartsWith('_requireTaskStart')) { continue }
        if (($cfg.PSObject.Properties.Name -contains $p.Name) -and $cfg.PSObject.Properties[$p.Name].Value -eq $p.Value) { continue }
        if ($cfg.PSObject.Properties.Name -contains $p.Name) { $cfg.PSObject.Properties.Remove($p.Name) }
        $cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value
    }
    # The legacy-record switch ships with an explanatory note. It is a pure
    # package-side default (the cutoff is empty, so nothing is exempt), so both
    # the key and its note travel together; a project that set its own cutoff
    # keeps its value because the copy above only fills a missing key.
    foreach ($p in @($src.PSObject.Properties)) {
        if (-not $p.Name.StartsWith('_summaryLegacy')) { continue }
        if ($cfg.PSObject.Properties.Name -contains $p.Name) { continue }
        $cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value
    }
    [System.IO.File]::WriteAllText($DstPath, (($cfg | ConvertTo-Json -Depth 10) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    return $true
}

# ------------------------------------------------------- scripts: machinery
# .ps1 is package-owned: replace it. *.json is project configuration (red
# lines, stage thresholds, required files), so it is never overwritten.
$srcScripts = Join-Path $assets 'scripts'
foreach ($src in Get-ChildItem -LiteralPath $srcScripts -File -Force) {
    $rel = 'scripts\' + $src.Name
    $dst = Join-Path $rootPath $rel
    if (-not (Test-Path -LiteralPath $dst)) {
        Add-Plan 'ADD' $rel $src.FullName 'new file'
        continue
    }
    $same = (Get-Hash $src.FullName) -eq (Get-Hash $dst)
    if ($same) { Add-Plan 'SAME' $rel $src.FullName ''; continue }
    if ($src.Extension -eq '.ps1' -or $src.Extension -eq '.py') {
        Add-Plan 'UPDATE' $rel $src.FullName 'package-owned script'
    } else {
        $mergeJson = ($MergeKnown -and $src.Name -eq 'harness-required.json')
        $detail = if ($mergeJson) { 'known keys merged automatically; other keys kept' } else { 'project config may be edited; merge new keys by hand' }
        if ($src.Name -eq 'harness-required.json') {
            $delta = Get-RequiredDelta $src.FullName $dst
            if ($delta) { $detail = $detail + '; ' + $delta }
        }
        $action = if ($mergeJson) { 'MERGE' } else { 'MANUAL' }
        Add-Plan $action $rel $src.FullName $detail
    }
}

# ------------------------------------------------- project assets: add only
foreach ($sub in @('rules', 'wiki', 'modules', 'maintenance')) {
    $srcDir = Join-Path $assets ('.harness\' + $sub)
    if (-not (Test-Path -LiteralPath $srcDir)) { continue }
    # -Name returns paths relative to $srcDir. Building the relative path with
    # Substring(FullName, Length) breaks when the two forms use different short
    # (8.3) names, which is exactly what happens on GitHub Actions runners.
    foreach ($relPath in Get-ChildItem -LiteralPath $srcDir -Recurse -File -Force -Name) {
        $src = Join-Path $srcDir $relPath
        $rel = '.harness\' + $sub + '\' + $relPath
        $dst = Join-Path $rootPath $rel
        if (-not (Test-Path -LiteralPath $dst)) {
            Add-Plan 'ADD' $rel $src 'new project asset'
        } elseif ((Get-Hash $src) -eq (Get-Hash $dst)) {
            Add-Plan 'SAME' $rel $src ''
        } elseif ($MergeKnown -and $sub -eq 'rules' -and (Test-UpgradeBlockFile $src)) {
            # Branch order must mirror the apply phase: an upgrade block wins
            # over the red-line row merge, otherwise the dry run promises a
            # red-line merge and the apply only replaces the block.
            # A rules file is hand-written: only an existing block may be
            # replaced. Without it the project has to copy the text itself.
            if (Test-UpgradeBlockFile $dst) {
                $mb = Merge-MarkedBlocks -DstPath $dst -SrcPath $src -PlanOnly
                $blockDetail = if ($mb.Detail) { $mb.Detail } else { 'upgrade block current; other lines kept' }
                Add-Plan 'MERGE' $rel $src $blockDetail
            } else {
                Add-Plan 'MANUAL' $rel $src 'flow-start-command block missing; copy from package'
            }
        } elseif ($MergeKnown -and $sub -eq 'rules' -and (Test-RedlineTable $src) -and
                  (Test-RedlineTable $dst)) {
            Add-Plan 'MERGE' $rel $src 'known red-line rows merged; other content kept'
        } else {
            Add-Plan 'MANUAL' $rel $src 'project-owned file differs; compare and merge by hand'
        }
    }
}

# --------------------------------------------------- skill block merge
# A compiled skill mixes package text (cross-project, replaced on upgrade) with
# project text (bindings and evidence, never replaced). The template marks the
# two sides with harness:package / harness:project blocks. Merge = new template
# skeleton + the project blocks already on disk. Legacy skills without markers
# are adopted by matching the heading of each project block; anything that
# cannot be placed is reported as PENDING instead of guessed.
function Get-MarkerBlocks {
    param([string[]]$Lines, [string]$Kind)
    $blocks = @()
    $open = -1
    $openId = ''
    $beginPat = '<!--\s*harness:' + $Kind + ':begin\s+([A-Za-z0-9][A-Za-z0-9-]*)\s*-->'
    $endPat = '<!--\s*harness:' + $Kind + ':end\s*-->'
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($open -lt 0) {
            if ($Lines[$i] -match $beginPat) {
                $open = $i
                $openId = $matches[1]
            }
        } elseif ($Lines[$i] -match $endPat) {
            $blocks += [pscustomobject]@{ Id = $openId; Begin = $open; End = $i }
            $open = -1
        }
    }
    return $blocks
}

function Get-HeadingKey {
    param([string]$Line)
    $t = $Line -replace '^#+\s*', ''
    # Drop a trailing qualifier in full-width or ASCII parentheses so that
    # "## bindings (compiled at install)" and "## bindings" match.
    $lp = [string][char]0xFF08
    $rp = [string][char]0xFF09
    $t = $t -replace ($lp + '[^' + $rp + ']*' + $rp), ''
    $t = $t -replace '\([^)]*\)', ''
    return $t.Trim()
}

function Get-SectionByHeading {
    param([string[]]$Lines, [string]$Heading)
    $want = Get-HeadingKey $Heading
    if (-not $want) { return $null }
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -notmatch '^##\s+') { continue }
        if ((Get-HeadingKey $Lines[$i]) -ne $want) { continue }
        $end = $Lines.Count
        for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
            if ($Lines[$j] -match '^#{1,2}\s+') { $end = $j; break }
        }
        return [pscustomobject]@{ Begin = $i; End = $end }
    }
    return $null
}

function Merge-SkillBlocks {
    param([string]$SourcePath, [string]$DestPath)
    $srcLines = [System.IO.File]::ReadAllLines($SourcePath, [System.Text.Encoding]::UTF8)
    $dstLines = [System.IO.File]::ReadAllLines($DestPath, [System.Text.Encoding]::UTF8)
    $dstText = [System.IO.File]::ReadAllText($DestPath, [System.Text.Encoding]::UTF8)

    $pkg = @(Get-MarkerBlocks $srcLines 'package')
    $prj = @(Get-MarkerBlocks $srcLines 'project')
    if (($pkg.Count + $prj.Count) -eq 0) {
        return [pscustomobject]@{ Status = 'MANUAL'; Detail = 'template has no package/project markers'; Text = $null; Bom = $false }
    }
    $dstPrj = @(Get-MarkerBlocks $dstLines 'project')
    $legacy = ($dstPrj.Count -eq 0)

    $missing = @()
    $kept = 0
    $adopted = @()
    $parts = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $srcLines.Count; $i++) {
        $isBegin = $false
        foreach ($b in $prj) {
            if ($b.Begin -ne $i) { continue }
            $isBegin = $true
            $parts.Add($srcLines[$b.Begin])
            $disk = @($dstPrj | Where-Object { $_.Id -eq $b.Id }) | Select-Object -First 1
            if ($disk) {
                for ($k = $disk.Begin + 1; $k -lt $disk.End; $k++) { $parts.Add($dstLines[$k]) }
                $kept++
            } else {
                # Legacy copy (or a project block that changed id): adopt the
                # section with the same heading, which is how an installed
                # skill names its bindings.
                $heading = ''
                for ($k = $b.Begin + 1; $k -lt $b.End; $k++) {
                    if ($srcLines[$k] -match '^##\s+') { $heading = $srcLines[$k]; break }
                }
                $sec = $null
                if ($heading) { $sec = Get-SectionByHeading $dstLines $heading }
                if ($sec) {
                    for ($k = $sec.Begin; $k -lt $sec.End; $k++) { $parts.Add($dstLines[$k]) }
                    $adopted += $sec
                    $kept++
                } else {
                    $missing += ($b.Id + ' (' + $heading + ')')
                    for ($k = $b.Begin + 1; $k -lt $b.End; $k++) { $parts.Add($srcLines[$k]) }
                }
            }
            $parts.Add($srcLines[$b.End])
            $i = $b.End
            break
        }
        if ($isBegin) { continue }
        $parts.Add($srcLines[$i])
    }

    # Project-only blocks (added by the team, absent from the new template) are
    # appended instead of silently dropped.
    $srcPrjIds = @($prj | ForEach-Object { $_.Id })
    $appended = 0
    foreach ($dp in $dstPrj) {
        if ($srcPrjIds -contains $dp.Id) { continue }
        $parts.Add('')
        for ($k = $dp.Begin; $k -le $dp.End; $k++) { $parts.Add($dstLines[$k]) }
        $appended++
    }

    # A pre-marker skill has no project blocks, so a team section that is not in
    # the new template would be dropped by the skeleton swap. Wrap each such
    # section as a project block instead of losing it.
    $legacyAdded = 0
    if ($legacy) {
        $srcHeadings = @()
        foreach ($line in $srcLines) {
            if ($line -match '^##\s+') { $srcHeadings += (Get-HeadingKey $line) }
        }
        for ($i = 0; $i -lt $dstLines.Count; $i++) {
            if ($dstLines[$i] -notmatch '^##\s+') { continue }
            $h = Get-HeadingKey $dstLines[$i]
            $done = $false
            foreach ($r in $adopted) {
                if ($i -ge $r.Begin -and $i -lt $r.End) { $done = $true; break }
            }
            if ($done) { continue }
            if ($srcHeadings -contains $h) { continue }
            $end = $dstLines.Count
            for ($j = $i + 1; $j -lt $dstLines.Count; $j++) {
                if ($dstLines[$j] -match '^#{1,2}\s+') { $end = $j; break }
            }
            $legacyAdded++
            $parts.Add('')
            $parts.Add('<!-- harness:project:begin legacy-' + $legacyAdded + ' -->')
            for ($k = $i; $k -lt $end; $k++) { $parts.Add($dstLines[$k]) }
            $parts.Add('<!-- harness:project:end -->')
            $i = $end - 1
        }
    }

    $outLines = @($parts)

    # The compile step rewrites description for the project; replacing the
    # frontmatter would reset those trigger words. One exception: the pre-1.31.8
    # description ended with a clause telling the model that requirements were
    # already clear, which was read as permission to skip request-analysis (and
    # with it summary.md). Keeping the disk frontmatter verbatim let that clause
    # survive every upgrade, so only the known stale sentence is migrated; any
    # other project wording is still preserved.
    $descMigrated = 0
    if ($srcLines.Count -gt 0 -and $srcLines[0].Trim() -eq '---' -and
        $dstLines.Count -gt 0 -and $dstLines[0].Trim() -eq '---') {
        $srcEnd = -1
        for ($i = 1; $i -lt $srcLines.Count; $i++) { if ($srcLines[$i].Trim() -eq '---') { $srcEnd = $i; break } }
        $dstEnd = -1
        for ($i = 1; $i -lt $dstLines.Count; $i++) { if ($dstLines[$i].Trim() -eq '---') { $dstEnd = $i; break } }
        if ($srcEnd -gt 0 -and $dstEnd -gt 0) {
            $merged = @()
            $merged += $dstLines[0..$dstEnd]
            if ($srcEnd + 1 -le $outLines.Count - 1) { $merged += $outLines[($srcEnd + 1)..($outLines.Count - 1)] }
            $outLines = $merged

            # Two sentences are built from code points: this file must stay pure
            # ASCII (PS 5.1 parses a BOM-less .ps1 as ANSI). Only the stale
            # sentence is replaced, so a project prefix such as "layering by
            # module" is kept instead of being overwritten by template wording.
            $staleDesc = -join @(
                [char]0x9700, [char]0x6C42, [char]0x5DF2, [char]0x660E, [char]0x786E, [char]0x3001,
                [char]0x9700, [char]0x8981, [char]0x5199, [char]0x6216, [char]0x6539, [char]0x4EE3,
                [char]0x7801, [char]0x65F6, [char]0x4F7F, [char]0x7528, [char]0x3002
            )
            $newClause = -join @(
                [char]0x52A8, [char]0x4EE3, [char]0x7801, [char]0x524D, [char]0x4F7F, [char]0x7528,
                [char]0xFF0C, [char]0x5148, [char]0x6309, [char]0x7B2C, ' 0 ',
                [char]0x6B65, [char]0x786E, [char]0x8BA4, [char]0x53D8, [char]0x66F4,
                [char]0x8BB0, [char]0x5F55, [char]0x5DF2, [char]0x843D, [char]0x76D8, [char]0x3002
            )
            if ($staleDesc) {
                for ($i = 0; $i -lt $outLines.Count; $i++) {
                    if ($outLines[$i] -match '^description:' -and $outLines[$i].Contains($staleDesc)) {
                        $outLines[$i] = $outLines[$i].Replace($staleDesc, $newClause)
                        $descMigrated = 1
                        break
                    }
                }
            }
        }
    }

    $nl = if ($dstText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $text = ($outLines -join $nl)
    if ($dstText.EndsWith("`n")) { $text += $nl }

    if ($text -eq $dstText) {
        return [pscustomobject]@{ Status = 'SAME'; Detail = ''; Text = $null; Bom = $false }
    }
    if ($missing.Count -gt 0) {
        return [pscustomobject]@{ Status = 'PENDING'; Detail = ('no section for project block ' + ($missing -join ', ') + '; fill it by hand'); Text = $null; Bom = $false }
    }
    $slot = [regex]::Match($text, '<!--\s*slot:([A-Za-z0-9_.-]+)')
    if ($slot.Success) {
        return [pscustomobject]@{ Status = 'PENDING'; Detail = ('unfilled slot ' + $slot.Groups[1].Value + '; compile this skill first'); Text = $null; Bom = $false }
    }

    $bytes = [System.IO.File]::ReadAllBytes($DestPath)
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $mode = if ($legacy) { 'adopted legacy skill by heading' } else { 'package blocks refreshed' }
    $detail = $mode + '; ' + $kept + ' project block(s) kept'
    if ($appended -gt 0) { $detail += ', ' + $appended + ' project-only block(s) appended' }
    if ($legacyAdded -gt 0) { $detail += ', ' + $legacyAdded + ' legacy section(s) wrapped' }
    if ($descMigrated -gt 0) { $detail += ', stale pre-1.31.8 description clause replaced' }
    return [pscustomobject]@{ Status = 'MERGE'; Detail = $detail; Text = $text; Bom = $bom }
}

# ------------------------------------------- skills: installed bodies only
# The install deliberately keeps 3-5 skills, so a missing template skill is
# NOT added here. Only files the project already has are compared; with
# -UpdateSkills they are replaced (old copies go to .harness/upgrade).
$srcSkills = Join-Path $assets '.harness\skills'
if (Test-Path -LiteralPath $srcSkills) {
    # A compiled skill can live under a directory the project chose
    # (04-sql-review instead of 14-sql-review). Matching on the declared
    # frontmatter name keeps it visible; a path-only comparison skips it and the
    # skill silently never upgrades.
    $installedByName = @{}
    $installedRoot = Join-Path $rootPath '.harness\skills'
    if (Test-Path -LiteralPath $installedRoot) {
        foreach ($cat in Get-ChildItem -LiteralPath $installedRoot -Directory -Force) {
            foreach ($sk in Get-ChildItem -LiteralPath $cat.FullName -Directory -Force) {
                $skillFile = Join-Path $sk.FullName 'SKILL.md'
                if (-not (Test-Path -LiteralPath $skillFile)) { continue }
                $name = ''
                foreach ($line in (Get-Content -LiteralPath $skillFile -TotalCount 6 -Encoding UTF8)) {
                    if ($line -match '^name:\s*(\S+)') { $name = $matches[1].Trim(); break }
                }
                if (-not $name) { continue }
                if (-not $installedByName.ContainsKey($name)) { $installedByName[$name] = @() }
                $installedByName[$name] += $sk.FullName
            }
        }
    }
    $readmeSrc = Join-Path $srcSkills 'README.md'
    $readmeRel = '.harness\skills\README.md'
    $readmeDst = Join-Path $rootPath $readmeRel
    if (Test-Path -LiteralPath $readmeSrc) {
        if (-not (Test-Path -LiteralPath $readmeDst)) {
            Add-Plan 'ADD' $readmeRel $readmeSrc 'skill index missing'
        } elseif ((Get-Hash $readmeSrc) -eq (Get-Hash $readmeDst)) {
            Add-Plan 'SAME' $readmeRel $readmeSrc ''
        } else {
            # The index lists what THIS project installed; replacing it with the
            # full template list breaks AGENTS.md and verify-grounding.
            Add-Plan 'MANUAL' $readmeRel $readmeSrc 'skill index is project-owned; merge by hand'
        }
    }
    # -Name avoids the short/long path mismatch noted above.
    foreach ($relPath in Get-ChildItem -LiteralPath $srcSkills -Recurse -File -Force -Name) {
        if ($relPath -eq 'README.md') { continue }
        $src = Join-Path $srcSkills $relPath
        $rel = '.harness\skills\' + $relPath
        $dst = Join-Path $rootPath $rel
        $matchedByName = $false
        if (-not (Test-Path -LiteralPath $dst)) {
            $tplName = (Split-Path -Leaf (Split-Path -Parent $relPath)) -replace '^\d+-', ''
            $cands = @()
            if ($installedByName.ContainsKey($tplName)) { $cands = @($installedByName[$tplName]) }
            if ($cands.Count -gt 1) {
                Add-Plan 'MANUAL' $rel $src 'several installed skills declare the same name; merge by hand'
                continue
            }
            if ($cands.Count -eq 0) { continue }
            $dst = Join-Path $cands[0] 'SKILL.md'
            # Never slice by $rootPath.Length here. On CI %TEMP% is the 8.3 form
            # (C:\Users\RUNNER~1\...) while Get-ChildItem returns long names, so
            # the two prefixes differ in length and the slice lands mid-directory
            # ("roj\.harness\..."). Anchor on the fixed layout instead.
            $relMatch = [regex]::Match($dst, '\\\.harness\\skills\\(.+)$')
            if ($relMatch.Success) {
                $rel = '.harness\skills\' + $relMatch.Groups[1].Value
            } else {
                $rel = $dst.Substring($rootPath.Length).TrimStart('\')
            }
            $matchedByName = $true
        }
        # Category indexes are project-owned like the top-level one: -ForceSkills
        # must not replace a hand-maintained list with the template index.
        if ((Split-Path -Leaf $relPath) -eq 'README.md') {
            if ((Get-Hash $src) -eq (Get-Hash $dst)) {
                Add-Plan 'SAME' $rel $src ''
            } else {
                Add-Plan 'MANUAL' $rel $src 'skill index is project-owned; merge by hand'
            }
            continue
        }
        if ((Get-Hash $src) -eq (Get-Hash $dst)) {
            Add-Plan 'SAME' $rel $src ''
        } elseif ($matchedByName -and -not $MergeSkills) {
            # Replacing or forcing a renamed copy would leave the project with a
            # skeleton in a directory whose name the template does not know.
            Add-Plan 'MANUAL' $rel $src 'installed under a different directory name; pass -MergeSkills or merge by hand'
        } elseif ($ForceSkills) {
            Add-Plan 'UPDATE' $rel $src 'installed skill replaced (-ForceSkills)'
        } elseif ($UpdateSkills) {
            # Slot markers exist only BEFORE compilation. A compiled skill has
            # its slots replaced by project facts, so replacing it with the
            # skeleton would destroy those facts and fail verify-grounding.
            $dstText = [System.IO.File]::ReadAllText($dst, [System.Text.Encoding]::UTF8)
            if ($dstText -match '<!--\s*slot:') {
                Add-Plan 'UPDATE' $rel $src 'uncompiled skill replaced (-UpdateSkills)'
            } else {
                Add-Plan 'MANUAL' $rel $src 'installed skill has no slot markers (compiled or empty); review, or pass -MergeSkills or -ForceSkills'
            }
        } elseif ($MergeSkills) {
            # New template skeleton + the project blocks already compiled on
            # disk. Refuses (MANUAL/PENDING) only when a project block has no
            # place to go; the merged length is not capped.
            $m = Merge-SkillBlocks $src $dst
            $detail = if ($matchedByName) { 'matched by frontmatter name (renamed directory); ' + $m.Detail } else { $m.Detail }
            if ($m.Status -eq 'MERGE') {
                Add-Plan 'MERGE' $rel $src $detail
            } elseif ($m.Status -eq 'SAME') {
                Add-Plan 'SAME' $rel $src ''
            } else {
                Add-Plan $m.Status $rel $src $detail
            }
        } else {
            Add-Plan 'MANUAL' $rel $src 'installed skill differs; review or re-run with -MergeSkills'
        }
    }
}

# The change template is package-owned: it carries no project facts, so a newer
# template replaces the old one. Real change records are never touched.
$srcTpl = Join-Path $assets '.harness\changes\_template'
if (Test-Path -LiteralPath $srcTpl) {
    foreach ($relPath in Get-ChildItem -LiteralPath $srcTpl -Recurse -File -Force -Name) {
        $src = Join-Path $srcTpl $relPath
        $rel = '.harness\changes\_template\' + $relPath
        $dst = Join-Path $rootPath $rel
        if (-not (Test-Path -LiteralPath $dst)) {
            Add-Plan 'ADD' $rel $src 'missing change template'
        } elseif ((Get-Hash $src) -eq (Get-Hash $dst)) {
            Add-Plan 'SAME' $rel $src ''
        } else {
            Add-Plan 'UPDATE' $rel $src 'change template replaced (old copy in backup); check stage-gate-rules.json summarySections'
        }
    }
}
# L1 rolling record: add the template only when the project has none; never
# touch an existing _small.md (it contains real records).
$srcSmall = Join-Path $assets '.harness\changes\_small.md'
if (Test-Path -LiteralPath $srcSmall) {
    $rel = '.harness\changes\_small.md'
    $dst = Join-Path $rootPath $rel
    if (-not (Test-Path -LiteralPath $dst)) {
        Add-Plan 'ADD' $rel $srcSmall 'missing L1 small-record template'
    } else {
        Add-Plan 'SKIP' $rel $srcSmall 'small-record file exists; kept'
    }
}
# Old L1 summaries were the pre-1.25 way of recording small changes. Move them
# into the upgrade backup; a verified upgrade then deletes that backup, which is
# the requested "default delete". -KeepL1 keeps them in place.
if (-not $KeepL1) {
    $changesRoot = Join-Path $rootPath '.harness\changes'
    if (Test-Path -LiteralPath $changesRoot) {
        Get-ChildItem -LiteralPath $changesRoot -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne '_template' } |
            ForEach-Object {
                $summary = Join-Path $_.FullName 'summary.md'
                if (-not (Test-Path -LiteralPath $summary)) { return }
                $text = [System.IO.File]::ReadAllText($summary, [System.Text.Encoding]::UTF8)
                if ($text -notmatch '(?m)^[ \t]*(?:[-*][ \t]+)?(?:[^\r\n:\uFF1A]*?[:\uFF1A][ \t]*`?`?)?`?`?flow:\s*`?\s*L1\b') { return }
                # Only pre-1.25 L1 skeletons are disposable. A modern record can
                # also carry flow: L1 (investigation) and real evidence, so keep
                # it when any of these signals is present: record_kind, a stage-2
                # field, or any file next to summary.md.
                $isInvestigation = ($text -match '(?im)^[ \t]*(?:[-*][ \t]+)?record_kind:\s*`?investigation\b')
                $hasStage2 = ($text -match '(?im)^[ \t]*(?:[-*][ \t]+)?(?:lesson_id|corrections|impl_corrections|sql_review|delivery_status|linked_records):')
                $extra = @(Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -ne 'summary.md' })
                $keepWhy = ''
                if ($isInvestigation) { $keepWhy = 'record_kind=investigation; kept as task history' }
                elseif ($hasStage2) { $keepWhy = 'stage-2 fields present; kept as task history' }
                elseif ($extra.Count -gt 0) { $keepWhy = 'other files present; kept as task history' }
                if ($keepWhy) {
                    Add-Plan 'KEEP' ('.harness\changes\' + $_.Name) $_.FullName $keepWhy
                } else {
                    Add-Plan 'COMPACT' ('.harness\changes\' + $_.Name) $_.FullName 'legacy L1 skeleton; moved to upgrade backup and deleted with it after verification'
                }
            }
    }
}
Add-Plan 'KEEP' '.harness\changes' '' 'L2/L3 task history is never touched; old L1 summaries are compacted'
Add-Plan 'KEEP' '.harness\metrics' '' 'gate log is never touched; lessons/promoted files are migrated to .harness/'

# Durable team files moved out of the gitignored metrics directory so every
# clone sees the same lesson ids and promotion status. Migrate the old
# .harness/metrics copies once, then metrics.ps1 uses the tracked files.
$migrations = @(
    @{ Old = '.harness\metrics\lessons.md'; New = '.harness\lessons.md'; Label = 'lessons index' },
    @{ Old = '.harness\metrics\promoted.txt'; New = '.harness\lessons-promoted.txt'; Label = 'promoted lessons' }
)
foreach ($m in $migrations) {
    $old = Join-Path $rootPath $m.Old
    $new = Join-Path $rootPath $m.New
    if (Test-Path -LiteralPath $old) {
        if (-not (Test-Path -LiteralPath $new)) {
            Add-Plan 'MOVE' $m.New $old ('migrate ' + $m.Label + ' from .harness/metrics (now tracked)')
        } else {
            Add-Plan 'MANUAL' $m.New $old ('old metrics copy of ' + $m.Label + ' exists; tracked file kept')
        }
    }
}
# A project with no old metrics copy still needs the tracked promoted list.
$srcPromoted = Join-Path $assets '.harness\lessons-promoted.txt'
$newPromoted = Join-Path $rootPath '.harness\lessons-promoted.txt'
$oldPromoted = Join-Path $rootPath '.harness\metrics\promoted.txt'
if ((Test-Path -LiteralPath $srcPromoted) -and
    -not (Test-Path -LiteralPath $newPromoted) -and
    -not (Test-Path -LiteralPath $oldPromoted)) {
    Add-Plan 'ADD' '.harness\lessons-promoted.txt' $srcPromoted 'missing promoted-lesson list'
}

# ------------------------------------------------------------- AGENTS.md
$srcAgents = Join-Path $assets 'AGENTS.md'
$dstAgents = Join-Path $rootPath 'AGENTS.md'
if (Test-Path -LiteralPath $srcAgents) {
    if (-not (Test-Path -LiteralPath $dstAgents)) {
        Add-Plan 'ADD' 'AGENTS.md' $srcAgents 'entry file missing'
    } elseif ((Get-Hash $srcAgents) -eq (Get-Hash $dstAgents)) {
        Add-Plan 'SAME' 'AGENTS.md' $srcAgents ''
    } else {
        $action = if ($MergeKnown) { 'MERGE' } else { 'MANUAL' }
        $detail = 'known framework lines merged; other lines kept'
        if ($MergeKnown) {
            # Only claim a block change when one actually happens; otherwise the
            # dry run would show a change on every already-merged project.
            $mb = Merge-MarkedBlocks -DstPath $dstAgents -SrcPath $srcAgents -PlanOnly
            if ($mb.Changed -and $mb.Detail) { $detail = $mb.Detail + '; known framework lines merged' }
        }
        Add-Plan $action 'AGENTS.md' $srcAgents $detail
    }
}

# ------------------------------------------------------- platform agents
$agentRel = $null
if (Test-Path -LiteralPath (Join-Path $rootPath '.trae')) { $agentRel = '.trae\agents' }
elseif (Test-Path -LiteralPath (Join-Path $rootPath '.claude')) { $agentRel = '.claude\agents' }
# CodeBuddy reuses Markdown agents, so an upgrade must refresh them too; leaving
# it out sent every CodeBuddy project to the MANUAL branch.
elseif (Test-Path -LiteralPath (Join-Path $rootPath '.codebuddy')) { $agentRel = '.codebuddy\agents' }
$srcAgentsDir = Join-Path $assets '.trae\agents'
if (Test-Path -LiteralPath $srcAgentsDir) {
    if ($null -eq $agentRel) {
        Add-Plan 'MANUAL' '.trae/agents' $srcAgentsDir 'no platform dir found; copy agents by hand if needed'
    } else {
        foreach ($src in Get-ChildItem -LiteralPath $srcAgentsDir -File -Force) {
            $rel = $agentRel + '\' + $src.Name
            $dst = Join-Path $rootPath $rel
            if (-not (Test-Path -LiteralPath $dst)) {
                Add-Plan 'ADD' $rel $src.FullName 'new agent'
            } elseif ((Get-Hash $src.FullName) -eq (Get-Hash $dst)) {
                Add-Plan 'SAME' $rel $src.FullName ''
            } else {
                Add-Plan 'MANUAL' $rel $src.FullName 'may be edited by you; compare and merge'
            }
        }
    }
}

# ------------------------------------------------------------- .gitignore
$dstIgnore = Join-Path $rootPath '.gitignore'
$srcIgnore = Join-Path $assets '.gitignore'
if (-not (Test-Path -LiteralPath $dstIgnore)) {
    if (Test-Path -LiteralPath $srcIgnore) { Add-Plan 'ADD' '.gitignore' $srcIgnore 'missing file' }
} else {
    $lines = @([System.IO.File]::ReadAllLines($dstIgnore, [System.Text.Encoding]::UTF8) | ForEach-Object { $_.Trim() })
    $needed = @('.harness/metrics/', '.harness/upgrade/')
    $missingIgnore = @($needed | Where-Object { $lines -notcontains $_ })
    if ($missingIgnore.Count -eq 0) { Add-Plan 'SAME' '.gitignore' $srcIgnore '' }
    else { Add-Plan 'MANUAL' '.gitignore' $srcIgnore ('add by hand: ' + ($missingIgnore -join ', ')) }
}

# -------------------------------------------------------------------- print
Write-Host ''
Write-Host "update harness: $rootPath" -ForegroundColor Cyan
Write-Host "package:        $pkgPath"
Write-Host "version:        $installedVersion -> $newVersion"
Write-Host ("mode:           " + $(if ($Apply) { 'APPLY' } else { 'DRY-RUN (add -Apply to execute)' }))
if ($SkipHooks) {
    Write-Host 'hooks:          keep existing (stale hooks keep the verify-harness gate rows failing)'
} else {
    Write-Host 'hooks:          reinstalled on -Apply (repairs hooks older than the summary-order guard)'
}
if ($ForceSkills) {
    Write-Host '[WARN] -ForceSkills resets installed skills to skeletons (slots are empty again).' -ForegroundColor Yellow
    Write-Host '       Recompile them after the reset, then run verify-harness.ps1 by hand; a verified run will fail until then.' -ForegroundColor Yellow
    Write-Host '       For the reset step itself use -SkipVerify, otherwise the backup is kept and the version is not advanced.' -ForegroundColor Yellow
}
Write-Host ('-' * 64)

$counts = @{ ADD = 0; UPDATE = 0; SAME = 0; SKIP = 0; MANUAL = 0; PENDING = 0; KEEP = 0; MERGE = 0; MOVE = 0; COMPACT = 0 }
foreach ($p in $plan) {
    if ($p.Action -eq 'SAME') { continue }
    $counts[$p.Action]++
    $color = switch ($p.Action) {
        'UPDATE' { 'Yellow' }
        'ADD'    { 'Green' }
        'MANUAL' { 'Magenta' }
        'PENDING' { 'Magenta' }
        'KEEP'   { 'DarkGray' }
        default  { 'Gray' }
    }
    Write-Host ("[{0}] {1}" -f $p.Action.PadRight(6), $p.Rel) -ForegroundColor $color
    if ($p.Detail) { Write-Host ("         " + $p.Detail) -ForegroundColor DarkGray }
}
Write-Host ('-' * 64)
Write-Host ("add={0} update={1} merge={2} move={3} compact={4} skip={5} manual={6} pending={7} keep={8} same={9}" -f `
    $counts.ADD, $counts.UPDATE, $counts.MERGE, $counts.MOVE, $counts.COMPACT,
    $counts.SKIP, $counts.MANUAL, $counts.PENDING, $counts.KEEP,
    @($plan | Where-Object { $_.Action -eq 'SAME' }).Count)

if (-not $Apply) {
    Write-Host ''
    Write-Host 'No file changed. Re-run with -Apply to execute the plan.' -ForegroundColor Yellow
    Complete-Harness 0
}

# -------------------------------------------------------------------- apply
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupRoot = Join-Path $rootPath ('.harness\upgrade\' + $stamp)
New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
$manifest = New-Object System.Collections.Generic.List[string]
$dirtyReplacements = @()

# A file with uncommitted changes may be the only copy of that change. The
# backup is then the only rollback point, so a verified upgrade must not delete
# it. Non-git projects are treated as "cannot tell" and keep the default
# delete-after-verify behaviour; use -KeepBackup there.
function Test-DirtyPath {
    param([string]$Rel)
    try {
        $inside = & git -C $rootPath rev-parse --is-inside-work-tree 2>$null
        if ($LASTEXITCODE -ne 0 -or ([string]$inside).Trim() -ne 'true') { return $false }
        $status = & git -C $rootPath status --porcelain -- $Rel 2>$null
        if ($LASTEXITCODE -ne 0) { return $true }
        return (@($status).Count -gt 0)
    } catch {
        return $false
    }
}
$failed = 0

foreach ($p in $plan) {
    if ($p.Action -eq 'ADD') {
        $dst = Join-Path $rootPath $p.Rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
        try {
            Copy-Item -LiteralPath $p.Source -Destination $dst
            # A copy that returns without an error can still leave no destination
            # (locked file, external cleanup, truncated copy). Compare the hash,
            # not just existence, before claiming the upgrade is complete.
            if (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { throw 'copy succeeded but destination is missing' }
            if ((Get-Hash $dst) -ne (Get-Hash $p.Source)) { throw 'copy hash mismatch (truncated or partial file)' }
            $manifest.Add(('ADD {0}' -f $p.Rel))
        } catch {
            Write-Host ("[FAIL] copy {0}: {1}" -f $p.Rel, $_.Exception.Message) -ForegroundColor Red
            $failed++
        }
    } elseif ($p.Action -eq 'UPDATE') {
        $dst = Join-Path $rootPath $p.Rel
        $bak = Join-Path $backupRoot $p.Rel
        if (Test-DirtyPath $p.Rel) { $dirtyReplacements += $p.Rel }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $bak) | Out-Null
        try {
            Copy-Item -LiteralPath $dst -Destination $bak
            Copy-Item -LiteralPath $p.Source -Destination $dst -Force
            if (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { throw 'update copy succeeded but destination is missing' }
            if ((Get-Hash $dst) -ne (Get-Hash $p.Source)) { throw 'update copy hash mismatch (truncated or partial file)' }
            $manifest.Add(('UPDATE {0} (old copy in backup)' -f $p.Rel))
        } catch {
            Write-Host ("[FAIL] update {0}: {1}" -f $p.Rel, $_.Exception.Message) -ForegroundColor Red
            $failed++
        }
    } elseif ($p.Action -eq 'MOVE') {
        $dst = Join-Path $rootPath $p.Rel
        try {
            if (Test-Path -LiteralPath $dst) { throw 'destination appeared after plan; refusing to overwrite' }
            Copy-Item -LiteralPath $p.Source -Destination $dst
            if (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { throw 'migrated file is missing' }
            if ((Get-Hash $dst) -ne (Get-Hash $p.Source)) { throw 'migrated file hash mismatch' }
            Remove-Item -LiteralPath $p.Source -Force
            $manifest.Add(('MOVE {0} (from .harness/metrics; old removed)' -f $p.Rel))
        } catch {
            Write-Host ("[FAIL] move {0}: {1}" -f $p.Rel, $_.Exception.Message) -ForegroundColor Red
            $failed++
        }
    } elseif ($p.Action -eq 'MERGE') {
        $dst = Join-Path $rootPath $p.Rel
        $bak = Join-Path $backupRoot $p.Rel
        try {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $bak) | Out-Null
            Copy-Item -LiteralPath $dst -Destination $bak
            if ($p.Rel -like '.harness\skills\*') {
                $m = Merge-SkillBlocks $p.Source $dst
                if ($m.Status -ne 'MERGE') { throw ('merge refused: ' + $m.Status + ' ' + $m.Detail) }
                $enc = New-Object System.Text.UTF8Encoding($m.Bom)
                [System.IO.File]::WriteAllText($dst, $m.Text, $enc)
                $manifest.Add(('MERGE {0} ({1}; old copy in backup)' -f $p.Rel, $m.Detail))
            } elseif ($p.Rel -eq 'scripts\harness-required.json') {
                Merge-RequiredJson $dst $p.Source | Out-Null
                $manifest.Add(('MERGE {0} (known keys; old copy in backup)' -f $p.Rel))
            } elseif ($p.Rel -eq 'AGENTS.md') {
                $merged = Merge-AgentsKnown $dst $p.Source
                # Marked blocks are merged after the known lines: the block text
                # is framework-owned, everything around it stays project-owned.
                $mb = Merge-MarkedBlocks $dst $p.Source
                if ($merged -or $mb.Changed) {
                    $why = if ($mb.Detail) { 'known lines; ' + $mb.Detail } else { 'known lines' }
                    $manifest.Add(('MERGE {0} ({1}; old copy in backup)' -f $p.Rel, $why))
                } else {
                    $manifest.Add(('KEEP {0} (no known lines matched)' -f $p.Rel))
                }
            } elseif (Test-UpgradeBlockFile $p.Source) {
                # A rules file that already carries the block: replace only the
                # block, never the surrounding project prose.
                $mb = Merge-MarkedBlocks $dst $p.Source
                if ($mb.Changed) { $manifest.Add(('MERGE {0} ({1}; old copy in backup)' -f $p.Rel, $mb.Detail)) }
                else { $manifest.Add(('KEEP {0} ({1})' -f $p.Rel, $mb.Detail)) }
            } elseif (Test-RedlineTable $p.Source) {
                $merged = Merge-RedlineRows $dst $p.Source
                if ($merged) { $manifest.Add(('MERGE {0} (known red-line rows; old copy in backup)' -f $p.Rel)) }
                else { $manifest.Add(('KEEP {0} (R5/R6 already current)' -f $p.Rel)) }
            } else {
                throw 'no known-key merger for ' + $p.Rel
            }
        } catch {
            Write-Host ("[FAIL] merge {0}: {1}" -f $p.Rel, $_.Exception.Message) -ForegroundColor Red
            $failed++
        }
    } elseif ($p.Action -eq 'COMPACT') {
        $name = Split-Path -Leaf $p.Source
        $bakDir = Join-Path $backupRoot ('compact\' + $name)
        try {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $bakDir) | Out-Null
            Move-Item -LiteralPath $p.Source -Destination $bakDir
            $manifest.Add(('COMPACT {0} (moved to backup)' -f $p.Rel))
        } catch {
            Write-Host ("[FAIL] compact {0}: {1}" -f $p.Rel, $_.Exception.Message) -ForegroundColor Red
            $failed++
        }
    }
}

if (-not $SkipHooks) {
    $hookScript = Join-Path $rootPath 'scripts\install-git-hooks.ps1'
    if (Test-Path -LiteralPath $hookScript) {
        Write-Host ''
        Write-Host 'reinstalling git hooks ...' -ForegroundColor Cyan
        & $PS -NoProfile -ExecutionPolicy Bypass -File $hookScript -Root $rootPath
        if ($LASTEXITCODE -ne 0) {
            Write-Host 'hook install failed' -ForegroundColor Red
            $failed++
        }
    } else {
        Write-Host 'scripts\install-git-hooks.ps1 is missing; hooks not reinstalled' -ForegroundColor Yellow
        $failed++
    }
}

$verifyRan = $false
if (-not $SkipVerify) {
    $verify = Join-Path $rootPath 'scripts\verify-harness.ps1'
    if (Test-Path -LiteralPath $verify) {
        $verifyRan = $true
        Write-Host ''
        Write-Host 'verify-harness ...' -ForegroundColor Cyan
        $verifyArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $verify, '-Root', $rootPath)
        # -SkipHooks means the old hook stays; do not fail on a check the user
        # opted out of. verify-harness reports a WARN instead.
        if ($SkipHooks) { $verifyArgs += '-IgnoreHooks' }
        & $PS @verifyArgs
        if ($LASTEXITCODE -ne 0) {
            Write-Host 'verify-harness reported failures' -ForegroundColor Red
            $failed++
        }
    } else {
        Write-Host 'scripts\verify-harness.ps1 is missing; verification cannot run: upgrade is incomplete' -ForegroundColor Red
        $failed++
    }
}

# Add only the two runtime-state lines; never rewrite the rest of .gitignore.
function Ensure-Gitignore {
    $path = Join-Path $rootPath '.gitignore'
    if (-not (Test-Path -LiteralPath $path)) { return }
    try {
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        $missing = @()
        foreach ($line in @('.harness/metrics/', '.harness/upgrade/')) {
            # Respect both an exact line and any negation under that directory:
            # "!.harness/metrics/" means the team wants that directory tracked.
            if ($text -match ('(?m)^[!]?' + [regex]::Escape($line) + '\s*$')) { continue }
            $neg = '(?m)^!' + [regex]::Escape($line.TrimEnd('/')) + '[\\/]'
            if ($text -match $neg) {
                Write-Host ("[WARN] .gitignore already negates {0}; not adding an ignore line." -f $line) -ForegroundColor Yellow
                continue
            }
            $missing += $line
        }
        if ($missing.Count -eq 0) { return }
        $append = [Environment]::NewLine + '# harness runtime state' + [Environment]::NewLine +
            ($missing -join [Environment]::NewLine) + [Environment]::NewLine
        [System.IO.File]::AppendAllText($path, $append, [System.Text.Encoding]::UTF8)
        Write-Host ("[FIX] .gitignore added: " + ($missing -join ', ')) -ForegroundColor Yellow
    } catch {
        Write-Host ("[WARN] could not update .gitignore: " + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# The manifest records the whole attempt, including hook/verify failures. It
# must be written after those checks, not before.
$manifestPath = Join-Path $backupRoot 'manifest.txt'
$manifestLines = @(
    ('harness upgrade {0} -> {1}' -f $installedVersion, $newVersion),
    ('applied: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
    ('failed: {0}' -f $failed),
    ''
) + $manifest
# UTF-8, not ASCII: the manifest carries Chinese file names (rules, skills).
[System.IO.File]::WriteAllText($manifestPath, (($manifestLines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

Write-Host ''
if ($failed -gt 0) {
    Write-Host ("UPDATE FINISHED WITH {0} FAILURE(S); see messages above" -f $failed) -ForegroundColor Red
    Write-Host ("backup kept for rollback: {0}" -f $backupRoot) -ForegroundColor Yellow
    Write-Host ("roll back with: Copy-Item '{0}\*' '{1}' -Recurse -Force" -f $backupRoot, $rootPath) -ForegroundColor Yellow
    Write-Host 'version marker was NOT advanced; fix the failures and re-run the upgrade.' -ForegroundColor Yellow
    Complete-Harness 1
}

Ensure-Gitignore
$dirtyReplacements = @($dirtyReplacements | Select-Object -Unique)
$unsafeBackup = ($dirtyReplacements.Count -gt 0)
if ($unsafeBackup) {
    Write-Host ("[WARN] backup kept: replaced files had uncommitted changes: " + ($dirtyReplacements -join ', ')) -ForegroundColor Yellow
}
if ($SkipVerify) {
    Write-Host '[WARN] verification skipped; backup kept and the version marker advanced without verification.' -ForegroundColor Yellow
}

# The marker lets the next upgrade name the version it starts from. Advance it
# only after every check passed; otherwise the next upgrade would believe this
# incomplete state is the new version. The third line is the audit trail that
# survives backup deletion.
$verifyState = if ($SkipVerify) { 'skipped' } elseif ($verifyRan) { 'PASS' } else { 'not run' }
$shouldDelete = (-not $KeepBackup -and -not $SkipVerify -and $verifyRan -and -not $unsafeBackup)
if ($KeepBackup) {
    $backupState = "kept: $backupRoot"
} elseif ($SkipVerify -or -not $verifyRan) {
    $backupState = "kept (verification not run): $backupRoot"
} elseif ($unsafeBackup) {
    $backupState = "kept (uncommitted changes: " + ($dirtyReplacements -join ', ') + ")"
} elseif ($shouldDelete) {
    try {
        Remove-Item -LiteralPath $backupRoot -Recurse -Force
        $backupState = 'deleted after verification'
        Write-Host ("backup removed after verification: {0}" -f $backupRoot) -ForegroundColor Green
    } catch {
        $backupState = "kept (delete failed): $backupRoot"
        Write-Host ("[WARN] could not remove backup {0}: {1}" -f $backupRoot, $_.Exception.Message) -ForegroundColor Yellow
    }
} else {
    $backupState = "kept: $backupRoot"
}

$marker = Join-Path $rootPath '.harness\.installed-version'
# PENDING is not a failure by design (the project has to fill a section), but an
# upgrade that leaves a skill on its old package text must not look clean: record
# the count in the audit line so a later reader can tell.
$pendingN = 0
if ($counts.ContainsKey('PENDING')) { $pendingN = [int]$counts['PENDING'] }
if ($pendingN -gt 0) {
    Write-Host ("[WARN] {0} skill(s) left PENDING: their package text was NOT refreshed. Fill the missing project section(s), then re-run with -MergeSkills." -f $pendingN) -ForegroundColor Yellow
}
$markerLines = @(
    $newVersion,
    ('updated: ' + (Get-Date -Format 'yyyy-MM-dd')),
    ("upgraded: {0} -> {1}; verify: {2}; backup: {3}; pending: {4}" -f $installedVersion, $newVersion, $verifyState, $backupState, $pendingN)
)
# Record the installed SHA256 of every package-owned script. verify-harness uses
# it to tell an edited copy from the package baseline. WARN only: an upgrade
# overwrites (and backs up) these files, but a deliberate local patch is legal.
foreach ($bf in @(Get-ChildItem -LiteralPath $srcScripts -File -Force -ErrorAction SilentlyContinue |
                  Where-Object { $_.Extension -eq '.ps1' -or $_.Extension -eq '.py' })) {
    $brel = 'scripts/' + $bf.Name
    $bdst = Join-Path $rootPath ('scripts\' + $bf.Name)
    if (Test-Path -LiteralPath $bdst) {
        $markerLines += ('baseline: ' + $brel + '=' + (Get-Hash $bdst).ToLowerInvariant())
    }
}
[System.IO.File]::WriteAllText($marker, (($markerLines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

if ($PruneBackups) {
    if ($SkipVerify -or -not $verifyRan) {
        Write-Host '[WARN] -PruneBackups ignored: verification was not run; older backups are kept.' -ForegroundColor Yellow
    } else {
        $upgradeDir = Join-Path $rootPath '.harness\upgrade'
        if (Test-Path -LiteralPath $upgradeDir) {
            Get-ChildItem -LiteralPath $upgradeDir -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object {
                    $_.Name -match '^\d{8}-\d{6}$' -and
                    $_.FullName -ne $backupRoot -and
                    -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
                } |
                ForEach-Object {
                    try { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
                    catch { Write-Host ("[WARN] could not prune {0}" -f $_.FullName) -ForegroundColor Yellow }
                }
        }
    }
}

Write-Host ("UPDATE OK: {0} -> {1}; backup: {2}" -f $installedVersion, $newVersion, $backupState) -ForegroundColor Green
Complete-Harness 0
