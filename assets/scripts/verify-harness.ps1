<#
  verify-harness.ps1 -- mechanism-level self check for an installed harness

  WHY
    "agent says it is installed" is not evidence. This script checks the artifacts
    on disk and the gate's actual behaviour, then exits non-zero if anything is off.
    It is the mechanism counterpart of the rule "do not trust self-reports".

  CHECKS
    1. structure    required files exist
    2. frontmatter  every SKILL.md has valid name/description and name matches dir
    3. links        .trae/skills entries resolve to .harness/skills sources
    4. skills-index the skill table in .harness/skills/README.md and AGENTS.md is
                    generated from the directory (sync-skills-index.ps1 -Check)
    5. red lines    IDs identical in AGENTS.md, the spec file and red-line-rules.json
    6. gate         git pre-commit / pre-merge-commit hooks installed and call the scanner
    6b. tracked     AGENTS.md / scripts / records / flow rules are under git (WARN when
                    ignored or never added: records and history cannot be shared)
    7. runnable     red-line-scan.ps1 actually runs and returns a clean result
    8. resident     AGENTS.md stays under the size budget
    9. grounding    skill paths and evidence anchors (delegates to verify-grounding.ps1)
    10. agents      AGENTS.md contains the fixed information architecture
    11. metrics     task summaries exist (field validity is check 13)
    12. modules     .harness/modules cards have sections and evidence
    13. summary     task summaries pass scripts/check-summary.ps1 (same rules as the gates)
    14. sql-gate    sqlGate policy: rule + runnable gate + hook wiring, or explicit opt-out
    15. lessons     a lesson that repeated twice must be promoted into a check, not a note

  USAGE  (no pwsh on Windows PowerShell 5.1 boxes; Bypass is required by policy)
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-harness.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-harness.ps1 -Root D:\proj
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-harness.ps1 -Quiet
    ... -UpgradeReport            (also print the post-upgrade activation report)
    ... -SkipRunnable             (local only: check 7 prints SKIP and counts as skip,
                                   never pass; refused when CI/GITHUB_ACTIONS is set)

  EXIT CODE
    0 = all checks passed, 1 = at least one FAIL (SKIP does not change the code)

  NOTE
    Pure ASCII on purpose: PS 5.1 reads .ps1 as ANSI unless it carries a UTF-8 BOM,
    so non-ASCII text inside a script would break parsing. Chinese text lives in data
    files (JSON) which this script reads explicitly as UTF-8.
#>
[CmdletBinding()]
param(
    [string]$Root = (Get-Location).Path,
    # The resident file must stay thin ("does every turn need to read this?"),
    # but there is no meaningful fixed line count. This is only a runaway
    # backstop: exceeding it is a WARN, never a FAIL.
    [int]$MaxAgentsLines = 250,
    [switch]$Quiet,
    [switch]$IgnoreHooks,
    [switch]$UpgradeReport,
    # Local-development shortcut for the "runnable" probe (check 7): the scanner
    # is not executed. It prints SKIP, is counted as skip (never pass), and is
    # refused under CI so a release can never ship with the proof missing.
    [switch]$SkipRunnable,
    [switch]$NoExit
)

function Complete-Harness {
    param([int]$Code)
    if ($NoExit) { throw ('__HARNESS_EXIT__' + $Code) }
    exit $Code
}

$ErrorActionPreference = 'Stop'

$rootPath = (Resolve-Path -LiteralPath $Root).Path
$results  = New-Object System.Collections.Generic.List[object]

# Use the PowerShell that exists here: Windows has powershell.exe, a pwsh-only
# box has pwsh. A hardcoded name turned the delegated check into a crash.
$PS = if (Get-Command powershell -ErrorAction SilentlyContinue) { 'powershell' } else { 'pwsh' }

function Add-Result {
    param([string]$Check, [string]$Status, [string]$Detail)
    $results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}

# Markdown plumbing, not a template slot: AGENTS.md carries marker comments such
# as <!-- skills-index:begin -->. Strip single- and multi-line comments before
# any "<...>" placeholder scan, or every filled project reads as a template.
function Remove-HtmlComment {
    param([string]$Text)
    return [regex]::Replace($Text, '<!--.*?-->', '', [System.Text.RegularExpressions.RegexOptions]::Singleline)
}

function Test-RelativePath {
    param([string]$Rel, [string]$Kind)
    $full = Join-Path $rootPath $Rel
    if (Test-Path -LiteralPath $full -PathType Leaf) {
        Add-Result $Kind 'PASS' $Rel
        return $true
    }
    Add-Result $Kind 'FAIL' "missing: $Rel"
    return $false
}

# ---------------------------------------------------------------- 1 structure
# The list of required files lives in harness-required.json: this script must
# stay pure ASCII (PS 5.1 parses .ps1 as ANSI without a BOM), while the file
# names are Chinese. Edit the JSON, not this script, to trim the checklist.
# Prefer the target project's config. A package copy of verify-harness.ps1 is
# often run with -Root D:\proj; reading only $PSScriptRoot would then apply the
# package's sqlGate policy to a different project.
$requiredPath = Join-Path $rootPath 'scripts\harness-required.json'
if (-not (Test-Path -LiteralPath $requiredPath)) {
    $requiredPath = Join-Path $PSScriptRoot 'harness-required.json'
}
$required = @()
$cfg = $null
if (Test-Path -LiteralPath $requiredPath) {
    try {
        $cfg = (Get-Content -LiteralPath $requiredPath -Raw -Encoding UTF8) | ConvertFrom-Json
        $required = @($cfg.required)
    } catch {
        Add-Result 'structure' 'FAIL' 'harness-required.json is not valid JSON'
    }
} else {
    Add-Result 'structure' 'FAIL' 'missing: scripts\harness-required.json'
}

$missing = 0
foreach ($rel in $required) {
    $rel = ($rel -replace '/', '\')
    if (-not (Test-RelativePath $rel 'structure')) { $missing++ }
}
if ($missing -gt 0) { Add-Result 'structure' 'FAIL' "$missing required file(s) missing" }

# Any-of groups: at least one runtime per capability. The scanner ships as
# .ps1 + .py; a project may keep only one. Both missing is still a FAIL.
$anyGroups = @()
if ($cfg -and $cfg.requiredAnyOf) { $anyGroups = @($cfg.requiredAnyOf) }
$anyMiss = 0
foreach ($group in $anyGroups) {
    $rels = @($group | ForEach-Object { ([string]$_ -replace '/', '\') })
    $found = $false
    foreach ($rel in $rels) {
        if (Test-Path -LiteralPath (Join-Path $rootPath $rel) -PathType Leaf) { $found = $true; break }
    }
    if (-not $found) {
        Add-Result 'structure' 'FAIL' ('missing: at least one of ' + ($rels -join ' | '))
        $anyMiss++
    }
}
if ($anyGroups.Count -gt 0 -and $anyMiss -eq 0) {
    Add-Result 'structure' 'PASS' "$($anyGroups.Count) any-of group(s) satisfied"
}

# Hollow files: a required file that exists but is empty passes the "does it
# exist" check while its content is silently gone. A truncated handbook is worse
# than a missing one -- the agent trusts it and finds nothing. Rules and wiki are
# the load-bearing docs, so they must carry real content.
$hollow = 0
$scanned = 0
foreach ($hd in @('.harness\rules', '.harness\wiki')) {
    $dp = Join-Path $rootPath $hd
    if (-not (Test-Path -LiteralPath $dp)) { continue }
    foreach ($f in Get-ChildItem -LiteralPath $dp -Filter *.md -File -Force -ErrorAction SilentlyContinue) {
        $scanned++
        $n = ([System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8)).Count
        if ($n -lt 5) {
            Add-Result 'structure' 'FAIL' ('hollow file: {0}\{1} has {2} line(s)' -f $hd, $f.Name, $n)
            $hollow++
        }
    }
}
if ($hollow -eq 0 -and $scanned -gt 0) {
    Add-Result 'structure' 'PASS' "rules/wiki files carry content ($scanned file(s), >=5 lines)"
} elseif ($scanned -eq 0) {
    Add-Result 'structure' 'WARN' 'no rules/wiki file found to inspect (structure check above should have failed)'
}

# platform entry: at least one agent dir with a .md file (any platform), otherwise
# the project is expected to run in checklist mode -- legal, but must be declared.
$agentDirs = @()
if ($cfg -and $cfg.platformEntries -and $cfg.platformEntries.agentDirs) { $agentDirs = @($cfg.platformEntries.agentDirs) }
$agentOk = $false
foreach ($d in $agentDirs) {
    $p = Join-Path $rootPath ($d -replace '/', '\')
    if ((Test-Path -LiteralPath $p) -and (@(Get-ChildItem -LiteralPath $p -Filter *.md -File -ErrorAction SilentlyContinue).Count -gt 0)) {
        $agentOk = $true
        break
    }
}
if ($agentOk) {
    Add-Result 'platform' 'PASS' 'agent entry present'
} else {
    Add-Result 'platform' 'WARN' 'no agent entry: run in checklist mode (see references/platform adapters)'
}

# -------------------------------------------------------------- 2 frontmatter
$skillsRoot = Join-Path $rootPath '.harness\skills'
$skillDirs = @()
if (Test-Path -LiteralPath $skillsRoot) {
    Get-ChildItem -LiteralPath $skillsRoot -Directory -Force | ForEach-Object {
        $cat = $_.Name
        Get-ChildItem -LiteralPath $_.FullName -Directory -Force | ForEach-Object {
            $skillDirs += [pscustomobject]@{ Category = $cat; Name = $_.Name; Dir = $_.FullName }
        }
    }
}

$fmBad = 0
foreach ($s in $skillDirs) {
    $skillFile = Join-Path $s.Dir 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillFile)) {
        Add-Result 'frontmatter' 'FAIL' "no SKILL.md in $($s.Category)/$($s.Name)"
        $fmBad++
        continue
    }
    $lines = [System.IO.File]::ReadAllLines($skillFile, [System.Text.Encoding]::UTF8)
    if ($lines.Count -lt 4) { Add-Result 'frontmatter' 'FAIL' "$($s.Name): too short"; $fmBad++; continue }
    $ok = ($lines[0].Trim() -eq '---') -and
          ($lines[1] -match '^name:\s*\S') -and
          ($lines[2] -match '^description:\s*\S') -and
          ($lines[3].Trim() -eq '---')
    $declared = if ($lines[1] -match '^name:\s*(\S+)') { $matches[1].Trim() } else { '' }
    $expected = $s.Name -replace '^\d+-', ''
    if (-not $ok) { Add-Result 'frontmatter' 'FAIL' "$($s.Name): malformed frontmatter"; $fmBad++ }
    elseif ($declared -ne $expected) {
        Add-Result 'frontmatter' 'FAIL' "$($s.Name): name '$declared' != dir '$expected'"
        $fmBad++
    }
}
if ($fmBad -eq 0) {
    Add-Result 'frontmatter' 'PASS' "$($skillDirs.Count) skill(s) valid"
}

# -------------------------------------------------------------------- 3 links
# Platform-neutral: any configured discovery dir counts; an index-only setup is
# legal on platforms without auto-discovery.
$discoveryDirs = @()
if ($cfg -and $cfg.platformEntries -and $cfg.platformEntries.skillDirs) { $discoveryDirs = @($cfg.platformEntries.skillDirs) }
# Older installs carry only .trae/.claude in their project-owned config; append
# the known platform dirs so a Codex/CodeBuddy entry is still recognised without
# editing a MANUAL file.
foreach ($builtin in @('.trae/skills', '.claude/skills', '.agents/skills', '.codebuddy/skills')) {
    if ($discoveryDirs -notcontains $builtin) { $discoveryDirs += $builtin }
}

# Prefer a directory that actually holds entries: a platform tool may create an
# empty skills/ dir on first run, and that must not hide a populated sibling.
$foundRoot = $null
$emptyRoot = $null
foreach ($d in $discoveryDirs) {
    $p = Join-Path $rootPath ($d -replace '/', '\')
    if (-not (Test-Path -LiteralPath $p)) { continue }
    if (@(Get-ChildItem -LiteralPath $p -Force -Directory).Count -gt 0) { $foundRoot = $p; break }
    if (-not $emptyRoot) { $emptyRoot = $p }
}
if (-not $foundRoot) { $foundRoot = $emptyRoot }

if ($foundRoot) {
    $linkCount = 0
    $linkBad = 0
    foreach ($entry in Get-ChildItem -LiteralPath $foundRoot -Force -Directory) {
        $linkCount++
        $targetSkill = Join-Path $entry.FullName 'SKILL.md'
        if (-not (Test-Path -LiteralPath $targetSkill)) {
            $itemLink = [bool]($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            $entryEmpty = @(Get-ChildItem -LiteralPath $entry.FullName -Force -Recurse).Count -eq 0
            if ($entryEmpty -and -not $itemLink) {
                # bare dir (platform tool or stale junction): setup-links can rebuild it
                Add-Result 'links' 'FAIL' "$($entry.Name): empty entry dir; run scripts\setup-links.ps1 to rebuild (safe: dir is empty)"
            } else {
                Add-Result 'links' 'FAIL' "$($entry.Name): no SKILL.md behind it (broken entry; fix or remove it, then re-run setup-links.ps1)"
            }
            $linkBad++
        }
    }
    if ($linkBad -eq 0) {
        $rootName = Split-Path -Leaf $foundRoot
        Add-Result 'links' 'PASS' "$linkCount skill entr(y/ies) resolve under $rootName"
    }
} else {
    $indexPath = Join-Path $rootPath '.harness\skills\INDEX.md'
    if (Test-Path -LiteralPath $indexPath) {
        Add-Result 'links' 'PASS' 'index-only mode: no discovery dir, .harness\skills\INDEX.md present'
    } else {
        Add-Result 'links' 'WARN' 'no discovery dir and no .harness\skills\INDEX.md: skills will not be found'
    }
}

# ------------------------------------------------- 3b skills registration
# A skill directory that is absent from .harness/skills/README.md and has no
# platform entry is a dead file: nothing discovers it, no summary can record a
# load, and metrics would later mistake "never wired up" for "never used".
$registryBad = 0
$entryNames = @()
foreach ($d in $discoveryDirs) {
    $p = Join-Path $rootPath ($d -replace '/', '\')
    if (-not (Test-Path -LiteralPath $p)) { continue }
    foreach ($e in Get-ChildItem -LiteralPath $p -Force -Directory -ErrorAction SilentlyContinue) {
        $entryNames += $e.Name
    }
}
$indexMode = Test-Path -LiteralPath (Join-Path $skillsRoot 'INDEX.md')
# Without any discovery mechanism (no entry, no INDEX.md) the links check above
# already warns; do not turn every skill into a second failure. The index listing
# is still checked: an unlisted skill is unreadable no matter how it is found.
$entrySideApplies = $indexMode -or ($entryNames.Count -gt 0)
$registryText = ''
$registryPath = Join-Path $skillsRoot 'README.md'
if (Test-Path -LiteralPath $registryPath) {
    $registryText = [System.IO.File]::ReadAllText($registryPath, [System.Text.Encoding]::UTF8)
}
$registryMissing = ($skillDirs.Count -gt 0 -and -not $registryText)
if ($registryMissing) {
    # One failure instead of one per skill: without the index no skill is readable.
    Add-Result 'skills-registry' 'FAIL' 'missing .harness/skills/README.md: copy assets/.harness/skills/README.md and list every skill'
    $registryBad++
}
foreach ($s in $skillDirs) {
    if ($registryMissing) { continue }
    $plain = $s.Name -replace '^\d+-', ''
    $listed = $false
    if ($registryText) {
        foreach ($n in @($s.Name, $plain)) {
            if ($registryText -match ('(?i)(?<![A-Za-z0-9_-])' + [regex]::Escape($n) + '(?![A-Za-z0-9_-])')) { $listed = $true; break }
        }
    }
    $hasEntry = $indexMode
    if (-not $hasEntry -and $entrySideApplies) {
        foreach ($n in @($s.Name, $plain)) {
            if ($entryNames -contains $n) { $hasEntry = $true; break }
        }
    } elseif (-not $entrySideApplies) {
        $hasEntry = $true
    }
    $missing = @()
    if (-not $listed) { $missing += 'not listed in .harness/skills/README.md' }
    if (-not $hasEntry) { $missing += 'no platform entry (run scripts/setup-links.ps1, or add .harness/skills/INDEX.md)' }
    if ($missing.Count -gt 0) {
        Add-Result 'skills-registry' 'FAIL' "$($s.Category)/$($s.Name): $($missing -join '; ')"
        $registryBad++
    }
}
if ($registryBad -eq 0 -and $skillDirs.Count -gt 0) {
    if ($entrySideApplies) {
        Add-Result 'skills-registry' 'PASS' "$($skillDirs.Count) skill(s) listed in the index and reachable from a discovery entry"
    } else {
        Add-Result 'skills-registry' 'PASS' "$($skillDirs.Count) skill(s) listed in the index (no discovery entry yet; see the links warning)"
    }
}

# ------------------------------------------------------------ 3c skills index
# "which skills exist" used to be maintained by hand in two places, so it drifted
# as soon as a skill was added or removed. The directory is the source of truth;
# sync-skills-index.ps1 renders the table into both files and compares it here.
# A package installed before the script existed has no marker pair yet: report
# WARN instead of blocking an upgrade (the script is copied on the next run).
$syncIndexPath = Join-Path $rootPath 'scripts\sync-skills-index.ps1'
if (Test-Path -LiteralPath $syncIndexPath) {
    $siOut = & $PS -NoProfile -ExecutionPolicy Bypass -File $syncIndexPath -Root $rootPath -Check 2>&1
    $siCode = $LASTEXITCODE
    if ($siCode -eq 0) {
        Add-Result 'skills-index' 'PASS' (($siOut | Select-Object -Last 1) -join '')
    } else {
        $siFirst = @($siOut | Select-Object -First 1)
        $siText = ($siOut | Out-String)
        # Real drift wins over a missing block: an install with one file updated
        # and the other not yet must still report the drift, not hide it as WARN.
        if ($siText -match 'drift in') {
            Add-Result 'skills-index' 'FAIL' "sync-skills-index reports drift: $siFirst"
        } elseif ($siText -match 'no marker pair') {
            Add-Result 'skills-index' 'WARN' "no marker block yet (upgrade path): $siFirst"
        } else {
            Add-Result 'skills-index' 'FAIL' "sync-skills-index failed: $siFirst"
        }
    }
} else {
    Add-Result 'skills-index' 'WARN' 'missing: scripts\sync-skills-index.ps1 (skill index not verified; it is copied by the next upgrade)'
}

# ---------------------------------------------------------------- 5 red lines
$jsonPath = Join-Path $rootPath 'scripts\red-line-rules.json'
$agentsPath = Join-Path $rootPath 'AGENTS.md'

$jsonIds = @()
if (Test-Path -LiteralPath $jsonPath) {
    try {
        # separate variable: $cfg holds harness-required.json and must not be clobbered
        $rulesCfg = (Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8) | ConvertFrom-Json
        $jsonIds = @($rulesCfg.rules | ForEach-Object { $_.id })
    } catch {
        Add-Result 'red-lines' 'FAIL' "red-line-rules.json is not valid JSON"
    }
}

$agentsIds = @()
if (Test-Path -LiteralPath $agentsPath) {
    $agentsIds = @(Select-String -LiteralPath $agentsPath -Pattern '^\|\s*(R\d+)\s*\|' -Encoding UTF8 |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
}

# Third copy: the "red-line summary" table in .harness\rules\<encoding spec>.md.
# The header of this check always promised three identical lists, but only two
# were compared -- an edited spec table could drift without any signal.
# The spec file name is Chinese; PS 5.1 parses this file as ANSI, so build the
# name from code points instead of embedding UTF-8 bytes (the same idea as the
# POSIX hook matching the ASCII prefix "SQL").
$specName = ([char]0x7F16) + ([char]0x7801) + ([char]0x89C4) + ([char]0x8303) + '.md'
$specPath = Join-Path (Join-Path $rootPath '.harness\rules') $specName
$specIds = @()
$specTableMissing = $false
if (Test-Path -LiteralPath $specPath) {
    $specIds = @(Select-String -LiteralPath $specPath -Pattern '^\|\s*(R\d+)\s*\|' -Encoding UTF8 |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($specIds.Count -eq 0) { $specTableMissing = $true }
}

if ($jsonIds.Count -gt 0) {
    $onlyJson = @($jsonIds | Where-Object { $agentsIds -notcontains $_ })
    $onlyAgents = @($agentsIds | Where-Object { $jsonIds -notcontains $_ })
    $onlySpec = @($specIds | Where-Object { $jsonIds -notcontains $_ })
    $missingSpec = @($jsonIds | Where-Object { $specIds -notcontains $_ })
    if ($onlyJson.Count -eq 0 -and $onlyAgents.Count -eq 0 -and $onlySpec.Count -eq 0 -and $missingSpec.Count -eq 0) {
        Add-Result 'red-lines' 'PASS' "$($jsonIds.Count) rule id(s) identical in JSON, AGENTS.md and the rules spec"
    } else {
        $msg = @()
        if ($onlyJson.Count -gt 0)    { $msg += "only in JSON: $($onlyJson -join ',')" }
        if ($onlyAgents.Count -gt 0)  { $msg += "only in AGENTS.md: $($onlyAgents -join ',')" }
        if ($onlySpec.Count -gt 0)    { $msg += "only in the rules spec: $($onlySpec -join ',')" }
        if ($missingSpec.Count -gt 0) { $msg += "missing from the rules spec: $($missingSpec -join ',')" }
        Add-Result 'red-lines' 'FAIL' ($msg -join '; ')
    }
    if ($specTableMissing) {
        Add-Result 'red-lines' 'WARN' 'the rules spec has no red-line summary table (cannot compare the third copy)'
    }
}

# The shipped rules are Java/Spring patterns. A non-Java project that kept them
# ends up with rules it can never satisfy and rules that silently never match.
# probe-stack already writes .harness/stack.json; use it instead of guessing.
$stackPath = Join-Path $rootPath '.harness\stack.json'
if ($rulesCfg -and (Test-Path -LiteralPath $stackPath)) {
    try {
        $stackCfg = (Get-Content -LiteralPath $stackPath -Raw -Encoding UTF8) | ConvertFrom-Json
        $lang = [string]$stackCfg.language
        if ($lang -and $lang -ne 'unknown' -and $lang -ne 'java') {
            $javaRules = @($rulesCfg.rules | Where-Object { $_.stack -eq 'java' } | ForEach-Object { $_.id })
            # A rule with no stack (older installs) still counts as applicable.
            $applicable = @($rulesCfg.rules | Where-Object { $_.stack -ne 'java' })
            if ($applicable.Count -eq 0) {
                # Every rule is Java-only: the project has no red-line gate at all.
                Add-Result 'red-lines' 'FAIL' ("no red-line rule applies to a '$lang' project; rewrite the Java rules or add stack=any ones in scripts/red-line-rules.json")
            } elseif ($javaRules.Count -gt 0) {
                Add-Result 'red-lines' 'WARN' ("$($javaRules.Count) Java-specific rule(s) enabled for a '$lang' project ($($javaRules -join ', ')); rewrite or delete them in scripts/red-line-rules.json")
            }
        }
    } catch {
        Add-Result 'red-lines' 'WARN' 'cannot read .harness/stack.json; stack-aware red-line check skipped'
    }
}

# Project-owned rules can lag behind the skills that reference them by section
# number: skills upgrade, rules do not (they are project assets). A skill that
# points at "section 1.1" of an older file leads the agent nowhere, so say it.
foreach ($rs in @($cfg.requiredRuleSections)) {
    if (-not $rs -or -not $rs.file) { continue }
    $rp = Join-Path $rootPath ([string]$rs.file -replace '/', '\')
    if (-not (Test-Path -LiteralPath $rp)) { continue }
    $rt = [System.IO.File]::ReadAllText($rp, [System.Text.Encoding]::UTF8)
    $missSec = @()
    foreach ($sec in @($rs.sections)) {
        if (-not $sec) { continue }
        if ($rt -notmatch ('(?m)^#{2,3}\s*' + [regex]::Escape([string]$sec) + '(\s|$)')) { $missSec += [string]$sec }
    }
    if ($missSec.Count -gt 0) {
        Add-Result 'rules' 'WARN' ("$($rs.file) is older than the installed skills: missing section(s) " + ($missSec -join ', ') + '; merge the rules by hand (upgrade leaves project rules alone)')
    }
}

# --------------------------------------------------------------------- 6 gate
# Ask git for the EFFECTIVE hooks directory. In a linked worktree
# --absolute-git-dir is .git/worktrees/<name> (git never runs its hooks/);
# --git-path hooks returns the common directory and honours core.hooksPath.
$gitDir = $null
try { $gitDir = (& git -C $rootPath rev-parse --absolute-git-dir 2>$null | Select-Object -First 1) } catch { $gitDir = $null }
if ($gitDir) { $gitDir = ([string]$gitDir).Trim() }

$hooksDir = $null
try { $hooksDir = (& git -C $rootPath rev-parse --git-path hooks 2>$null | Select-Object -First 1) } catch { $hooksDir = $null }
if ($hooksDir) {
    $hooksDir = ([string]$hooksDir).Trim()
    if (-not [System.IO.Path]::IsPathRooted($hooksDir)) {
        $hooksDir = [System.IO.Path]::GetFullPath((Join-Path $rootPath $hooksDir))
    }
}
if (-not $hooksDir) { $hooksDir = Join-Path $rootPath '.git\hooks' }

$hookPath  = Join-Path $hooksDir 'pre-commit'
$mergePath = Join-Path $hooksDir 'pre-merge-commit'
$requireTaskStart = $false
if ($cfg -and ($cfg.PSObject.Properties.Name -contains 'requireTaskStart')) {
    $requireTaskStart = [bool]$cfg.requireTaskStart
}
if ($IgnoreHooks) {
    # update-harness -SkipHooks deliberately leaves the old hook in place; the
    # upgrade must not fail on a check the user explicitly opted out of.
    Add-Result 'gate' 'WARN' 'hook check skipped (-IgnoreHooks; reinstall with install-git-hooks.ps1)'
} elseif (-not $gitDir) {
    Add-Result 'gate' 'FAIL' 'no git repository: the gate cannot exist (run git init, then install-git-hooks)'
} elseif (Test-Path -LiteralPath $hookPath) {
    $hookBody = Get-Content -LiteralPath $hookPath -Raw -Encoding UTF8
    # the marker is what separates "our gate" from a hook that merely mentions
    # red-line-scan in a comment; stage-gate gate-proven uses the same marker
    if ($hookBody -match 'red-line-scan' -and $hookBody -match 'harness pre-commit gate') {
        # Git on Unix silently ignores a hook without the executable bit.
        $execOk = $true
        $unixHost = $false
        if (Get-Variable -Name IsLinux -ErrorAction SilentlyContinue) { $unixHost = ($IsLinux -or $IsMacOS) }
        if ($unixHost) {
            try {
                $mode = [System.IO.File]::GetUnixFileMode($hookPath)
                $execOk = (($mode -band [System.IO.UnixFileMode]::UserExecute) -ne 0)
            } catch {
                $execOk = $true
            }
        }
        if (-not $execOk) {
            Add-Result 'gate' 'FAIL' 'pre-commit hook is not executable (chmod +x .git/hooks/pre-commit)'
        } elseif (($hookBody -notmatch 'LATE_SUMMARY') -or ($hookBody -notmatch 'REPLAY_CONTEXT') -or ($hookBody -notmatch 'ASSOC_MISS') -or ($requireTaskStart -and ($hookBody -notmatch 'check-task-start'))) {
            # A hook installed before the summary-order / task-start guards
            # existed still looks like the harness gate, so report exactly one
            # FAIL instead of a PASS plus a FAIL for the same hook.
            Add-Result 'gate' 'FAIL' 'pre-commit hook predates the summary-order/task-start guard; re-run install-git-hooks.ps1'
        } else {
            Add-Result 'gate' 'PASS' 'git pre-commit hook calls red-line-scan and enforces summary order + task start'
        }
    } else {
        Add-Result 'gate' 'FAIL' 'pre-commit hook exists but is not the harness gate (marker or scanner missing; re-run install-git-hooks.ps1)'
    }
} else {
    Add-Result 'gate' 'FAIL' 'no git pre-commit hook (run scripts\install-git-hooks.ps1)'
}

$postHook = Join-Path $hooksDir 'post-commit'
if ($gitDir -and -not (Test-Path -LiteralPath $postHook)) {
    Add-Result 'gate' 'WARN' 'post-commit missing: bypass rate cannot be measured (re-run install-git-hooks.ps1)'
}

# A merge commit never fires pre-commit; git runs pre-merge-commit instead.
# Missing or foreign merge hook == merges land with no red-line scan at all,
# which is a hole in the same contract the pre-commit hook exists to enforce.
if ($gitDir) {
    if (-not (Test-Path -LiteralPath $mergePath)) {
        Add-Result 'gate' 'FAIL' 'pre-merge-commit missing: merge commits bypass the gate (re-run install-git-hooks.ps1)'
    } else {
        $mergeBody = [System.IO.File]::ReadAllText($mergePath, [System.Text.Encoding]::UTF8)
        # FAIL, not WARN: stage-gate already treats a foreign merge hook as a
        # blocked merge, so verify-harness must not call the same state PASS-ish.
        if ($mergeBody -notmatch 'red-line-scan' -or $mergeBody -notmatch 'harness pre-commit gate') {
            Add-Result 'gate' 'FAIL' 'pre-merge-commit exists but is not the harness gate: merge commits are not scanned (re-run install-git-hooks.ps1)'
        } elseif (($mergeBody -notmatch 'LATE_SUMMARY') -or ($mergeBody -notmatch 'REPLAY_CONTEXT') -or ($mergeBody -notmatch 'ASSOC_MISS')) {
            # Same body, so a stale merge hook means a half-updated installation.
            Add-Result 'gate' 'FAIL' 'pre-merge-commit predates the summary-order guard; re-run install-git-hooks.ps1'
        } else {
            Add-Result 'gate' 'PASS' 'pre-merge-commit hook is the harness gate calling red-line-scan'
        }
    }
}

# If the project opted out of the summary-order audit, say so: "all green" must
# not imply the audit ran. An ignored record directory without the declaration
# is reported too, because that configuration can never satisfy the gate.
$recordsTracked = $true
$harnessTracked = $true
if ($cfg) {
    if ($cfg.PSObject.Properties.Name -contains 'recordsTracked') {
        $recordsTracked = [bool]$cfg.recordsTracked
    }
    if (($cfg.PSObject.Properties.Name -contains 'harnessTracked') -and $cfg.harnessTracked -eq $false) {
        $harnessTracked = $false
    }
}
if (-not $recordsTracked) {
    Add-Result 'gate' 'WARN' 'recordsTracked=false: the summary-order audit is off by declaration'
} elseif (-not $harnessTracked) {
    Add-Result 'gate' 'WARN' 'recordsTracked=true but harnessTracked=false: records cannot be committed, so the summary-order gate is off. Set recordsTracked=false (and say why) or track .harness/scripts.'
} elseif (Get-Command git -ErrorAction SilentlyContinue) {
    try {
        & git -C $rootPath check-ignore -q -- '.harness/changes/__probe__' 2>$null
        if ($LASTEXITCODE -eq 0) {
            Add-Result 'gate' 'WARN' '.harness/changes is ignored by .gitignore: the summary-order audit cannot see committed records'
        } else {
            $changesDir = Join-Path $rootPath '.harness\changes'
            $diskSummaries = @()
            if (Test-Path -LiteralPath $changesDir) {
                $diskSummaries = @(Get-ChildItem -LiteralPath $changesDir -Recurse -Filter 'summary.md' -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Directory.Name -ne '_template' })
            }
            if ($diskSummaries.Count -gt 0) {
                $trackedSummaries = @(& git -C $rootPath -c core.quotepath=false ls-files -- '.harness/changes' 2>$null |
                    Where-Object { $_ -match '^\.harness/changes/[^/]+/summary\.md$' })
                if ($trackedSummaries.Count -eq 0) {
                    Add-Result 'gate' 'WARN' "$($diskSummaries.Count) record(s) exist on disk but none is tracked by git: the summary-order gate cannot fire. Commit the summaries, or set recordsTracked=false (and say why)."
                }
            }
        }
    } catch { }
}

# ------------------------------------------------------------ 6b tracked core
# A .harness / scripts tree that is git-ignored (or simply never added) still
# works on one machine, so nothing else here fails -- but its records and gate
# history never leave it, and a cross-repo linked_records pointer cannot resolve.
# WARN only: a local-only harness is legal, it just cannot be shared.
if (-not $gitDir) {
    Add-Result 'tracked' 'WARN' 'not a git work tree; tracked check skipped'
} else {
    $coreTracked = @(
        'AGENTS.md',
        'scripts/check-summary.ps1',
        'scripts/red-line-scan.ps1',
        'scripts/install-git-hooks.ps1',
        '.harness/changes/README.md',
        ('.harness/rules/' + (-join ([char]0x5F00, [char]0x53D1, [char]0x6D41, [char]0x7A0B, [char]0x89C4, [char]0x8303)) + '.md')
    )
    $untrackedCore = @()
    # native git reports "did not match any file(s) known to git" on stderr; with
    # EAP=Stop that line would abort the whole check, so relax it for the probe.
    $savedEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        foreach ($rel in $coreTracked) {
            $null = & git -C $rootPath ls-files --error-unmatch -- $rel 2>&1
            if ($LASTEXITCODE -ne 0) { $untrackedCore += $rel }
        }
    } finally {
        $ErrorActionPreference = $savedEap
    }
    if ($untrackedCore.Count -gt 0) {
        # WARN, not FAIL: a local-only harness is legal. But the failure it
        # predicts is expensive (records, lessons and gate history lost with one
        # machine), so the message carries the exact commands instead of an
        # abstract "track them". An external delete already wiped records twice
        # in one real project.
        $trackMsg = 'harness core files are not tracked; one delete or a new machine loses the records, lessons and gate history. '
        $trackMsg += 'Fix: drop the ignore rule that covers them (e.g. /scripts/ or .harness/), then run: git add AGENTS.md scripts .harness. Untracked: '
        $trackMsg += ($untrackedCore -join ', ')
        Add-Result 'tracked' 'WARN' $trackMsg
    } else {
        Add-Result 'tracked' 'PASS' 'harness core files are tracked'
    }
}

# ------------------------------------------------------- 6c installed baseline
# update-harness records a SHA256 for every package-owned script. A mismatch
# means this copy was edited in place. It is a WARN, not a FAIL: a project may
# legitimately patch a script, and FAIL would push it to delete the check. The
# message states what the next upgrade will do (overwrite + back up).
$markerPath = Join-Path $rootPath '.harness\.installed-version'
if (Test-Path -LiteralPath $markerPath) {
    $baselineCount = 0
    $baselineDrift = @()
    foreach ($line in [System.IO.File]::ReadAllLines($markerPath, [System.Text.Encoding]::UTF8)) {
        if ($line -match '^\s*baseline:\s*(\S+)=([0-9A-Fa-f]{16,})') {
            $brel = $matches[1]
            $want = $matches[2].ToLowerInvariant()
            $bfull = Join-Path $rootPath ($brel -replace '/', '\')
            if (-not (Test-Path -LiteralPath $bfull)) { continue }
            $baselineCount++
            $got = (Get-FileHash -LiteralPath $bfull -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($got -ne $want) { $baselineDrift += $brel }
        }
    }
    if ($baselineCount -gt 0) {
        if ($baselineDrift.Count -gt 0) {
            $baseMsg = ($baselineDrift -join ', ') + ' differs from the installed baseline; an upgrade will overwrite it and back it up under .harness/upgrade/<stamp>. If the edit is intentional, expect it to be replaced.'
            Add-Result 'baseline' 'WARN' $baseMsg
        } else {
            Add-Result 'baseline' 'PASS' 'package scripts match the installed baseline'
        }
    }
}

# ----------------------------------------------------------------- 7 runnable
# The scanner must actually run HERE. Prefer PowerShell, fall back to the python
# twin -- otherwise "0 FAIL" would just mean "this check never executed".
# -SkipRunnable is a local-development shortcut only: it prints SKIP, counts as
# skip (never pass), and is refused under CI so a release cannot lose the proof.
$skipRunnableNow = $false
if ($SkipRunnable) {
    # "CI=false" and "CI=0" are exported by some editors and container images;
    # only a truthy value means "this is a CI run".
    $ciFlag = (([string]$env:CI).Trim() -match '^(?i:1|true|yes)$') -or (([string]$env:GITHUB_ACTIONS).Trim() -match '^(?i:1|true)$')
    if ($ciFlag) {
        Add-Result 'runnable' 'FAIL' '-SkipRunnable is refused in CI: the scanner must really run before a release'
    } else {
        Add-Result 'runnable' 'SKIP' 'runnable check skipped by -SkipRunnable; re-run without it before a release'
    }
    $skipRunnableNow = $true
}
if (-not $skipRunnableNow) {
$scanPs = Join-Path $rootPath 'scripts\red-line-scan.ps1'
$scanPy = Join-Path $rootPath 'scripts\red-line-scan.py'
$psHost = $null
if (Get-Command powershell -ErrorAction SilentlyContinue) { $psHost = 'powershell' }
elseif (Get-Command pwsh -ErrorAction SilentlyContinue) { $psHost = 'pwsh' }
$pyHost = $null
if (Get-Command python3 -ErrorAction SilentlyContinue) { $pyHost = 'python3' }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $pyHost = 'python' }

$scanOut = $null
$scanCode = $null
# A scanner replaced by "exit 0" still runs, still exits 0 and turns the whole
# red-line gate off in one ordinary commit. The SQL gate refuses a hollow file;
# the scanner is the more valuable target, so it gets the same treatment.
$scanHollow = $false
if (Test-Path -LiteralPath $scanPs) {
    $scanText = [System.IO.File]::ReadAllText($scanPs, [System.Text.Encoding]::UTF8)
    if ($scanText.Length -lt 800 -or $scanText -notmatch 'red-line scan (found|passed)') {
        Add-Result 'runnable' 'FAIL' ("scanner looks hollow or truncated ({0} chars, no scan output line): {1}" -f $scanText.Length, $scanPs)
        $scanHollow = $true
    }
}
if (-not $scanHollow -and (Test-Path -LiteralPath $scanPs) -and $psHost) {
    if ($psHost -eq 'powershell') {
        $scanOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $scanPs -Root $rootPath 2>&1
    } else {
        $scanOut = & pwsh -NoProfile -File $scanPs -Root $rootPath 2>&1
    }
    $scanCode = $LASTEXITCODE
} elseif (-not $scanHollow -and (Test-Path -LiteralPath $scanPy) -and $pyHost) {
    $scanOut = & $pyHost $scanPy --root $rootPath 2>&1
    $scanCode = $LASTEXITCODE
}

if ($scanHollow) {
    # already reported
} elseif ($null -eq $scanCode) {
    Add-Result 'runnable' 'FAIL' 'no runnable scanner (need powershell/pwsh or python3, plus scripts/red-line-scan.*)'
} elseif ($scanCode -eq 0) {
    Add-Result 'runnable' 'PASS' 'red-line-scan runs and reports clean'
} else {
    # exit 1 = the scanner RAN and found violations. On a legacy project that is
    # expected: the gate is incremental (staged diff only). Only a run with no
    # recognisable scan output counts as "did not run".
    $ranLine = @($scanOut | Where-Object { $_ -match 'red-line scan found|red-line scan passed' } | Select-Object -First 1)
    if ($ranLine) {
        Add-Result 'runnable' 'PASS' "scanner runs; legacy violations present, incremental gate only checks new changes: $ranLine"
    } else {
        Add-Result 'runnable' 'FAIL' "scanner crashed (exit $scanCode): $(@($scanOut)[0])"
    }
}
}

# ------------------------------------------------------------ 7a lesson gate
# "Persist on the second occurrence" only holds if the second occurrence forces
# a check. metrics.ps1 owns the counting; this delegates so the numbers cannot
# drift between the report and the gate.
$metricsPath = Join-Path $rootPath 'scripts\metrics.ps1'
if (Test-Path -LiteralPath $metricsPath) {
    $lgOut = & $PS -NoProfile -ExecutionPolicy Bypass -File $metricsPath -Root $rootPath -LessonGate 2>&1
    $lgCode = $LASTEXITCODE
    if ($lgCode -eq 0) {
        Add-Result 'lessons' 'PASS' 'every repeated lesson has a registered check'
    } else {
        $firstFail = @($lgOut | Where-Object { $_ -match '\[FAIL\]' } | Select-Object -First 1)
        Add-Result 'lessons' 'FAIL' ("repeated lesson without a registered check: " + $firstFail)
    }
}

# --------------------------------------------------------------- 7b sql gate
# Three states, because "no rule" used to be indistinguishable from "the rule
# was deleted":
#   sqlGate=true   -> rule + runtime + hook wiring + a real run are all required
#   sqlGate=false  -> the project opted out; the artifacts must be gone as well
#   no sqlGate key -> legacy install: rule and gate must appear as a pair
# A runnability probe is part of the gate: a shipped script that cannot execute
# on this host is the same silent hole as a missing script.
# Rule file names are Chinese, so match the ASCII prefix "SQL" -- the same trick
# the POSIX hook uses.
$sqlGateFlag = $null
$hasSqlFlag = $false
$sqlGateInvalid = $false
if ($cfg -and $cfg.PSObject.Properties.Name -contains 'sqlGate') {
    $hasSqlFlag = $true
    if ($cfg.sqlGate -is [bool]) {
        $sqlGateFlag = [bool]$cfg.sqlGate
    } else {
        # [bool]"false" is True in PowerShell; accepting a string here would
        # silently invert the policy. A non-boolean value is a config error.
        $sqlGateInvalid = $true
    }
}

# Run the gate against a throw-away root. The empty diff must pass (0); a diff
# with SQL but no summary must FAIL (1). Exit 0 on the positive probe means the
# script is a no-op stub that would let every SQL change through.
function Invoke-SqlGateProbe {
    param([string]$GatePs, [string]$GatePy, [string]$ProbeRoot, [string]$DiffPath)
    $code = $null
    if ((Test-Path -LiteralPath $GatePs -PathType Leaf) -and $psHost) {
        if ($psHost -eq 'powershell') {
            $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $GatePs -Root $ProbeRoot -DiffFile $DiffPath 2>&1
        } else {
            $null = & pwsh -NoProfile -File $GatePs -Root $ProbeRoot -DiffFile $DiffPath 2>&1
        }
        $code = $LASTEXITCODE
    } elseif ((Test-Path -LiteralPath $GatePy -PathType Leaf) -and $pyHost) {
        $null = & $pyHost $GatePy --root $ProbeRoot --diff-file $DiffPath 2>&1
        $code = $LASTEXITCODE
    }
    return $code
}

$rulesDir = Join-Path $rootPath '.harness\rules'
$sqlRules = @()
if (Test-Path -LiteralPath $rulesDir) {
    $sqlRules = @(Get-ChildItem -LiteralPath $rulesDir -Filter 'SQL*.md' -File -Force -ErrorAction SilentlyContinue)
}
$sqlPs = Join-Path $rootPath 'scripts\sql-review-gate.ps1'
$sqlPy = Join-Path $rootPath 'scripts\sql-review-gate.py'
$sqlGateShipped = (Test-Path -LiteralPath $sqlPs -PathType Leaf) -or (Test-Path -LiteralPath $sqlPy -PathType Leaf)

if ($sqlGateInvalid) {
    Add-Result 'sql-gate' 'FAIL' 'sqlGate must be a JSON boolean (true/false); a string/null value is not accepted'
} elseif ($hasSqlFlag -and -not $sqlGateFlag) {
    if ($sqlRules.Count -gt 0 -or $sqlGateShipped) {
        Add-Result 'sql-gate' 'FAIL' 'sqlGate=false but SQL rule/gate artifacts are still present; delete them or set sqlGate=true'
    } else {
        Add-Result 'sql-gate' 'PASS' 'SQL gate disabled by project config (sqlGate=false)'
    }
} elseif ($sqlRules.Count -eq 0 -and -not $sqlGateShipped -and -not ($hasSqlFlag -and $sqlGateFlag)) {
    Add-Result 'sql-gate' 'PASS' 'no SQL rule and no SQL gate (legacy project: SQL gate intentionally off)'
} elseif ($sqlRules.Count -eq 0) {
    Add-Result 'sql-gate' 'FAIL' 'SQL gate is required/enabled but .harness/rules/SQL*.md is missing'
} elseif (-not $sqlGateShipped) {
    Add-Result 'sql-gate' 'FAIL' 'SQL rule present but scripts\sql-review-gate.ps1|.py is missing (the rule cannot be enforced)'
} else {
    $gateFile = if (Test-Path -LiteralPath $sqlPs -PathType Leaf) { $sqlPs } else { $sqlPy }
    $gateText = [System.IO.File]::ReadAllText($gateFile, [System.Text.Encoding]::UTF8)
    $gateUsable = $true
    if ($gateText.Length -lt 200 -or $gateText -notmatch 'sql_review') {
        Add-Result 'sql-gate' 'FAIL' "gate file looks hollow or truncated (no sql_review logic): $gateFile"
        $gateUsable = $false
    }

    if ($gateUsable) {
        $probeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('hb-sql-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $emptyDiff = [System.IO.Path]::GetTempFileName()
        $sqlDiff = [System.IO.Path]::GetTempFileName()
        try {
            New-Item -ItemType Directory -Path $probeRoot -Force | Out-Null
            Set-Content -LiteralPath $emptyDiff -Value '' -Encoding ASCII
            Set-Content -LiteralPath $sqlDiff -Value @(
                'diff --git a/probe.sql b/probe.sql',
                'new file mode 100644',
                'index 0000000..1111111',
                '--- /dev/null',
                '+++ b/probe.sql',
                '@@ -0,0 +1 @@',
                '+select * from t'
            ) -Encoding ASCII
            $emptyCode = Invoke-SqlGateProbe $sqlPs $sqlPy $probeRoot $emptyDiff
            $sqlCode = Invoke-SqlGateProbe $sqlPs $sqlPy $probeRoot $sqlDiff
            if ($null -eq $emptyCode -or $null -eq $sqlCode) {
                Add-Result 'sql-gate' 'FAIL' 'sql-review-gate exists but no PowerShell/Python host can run it on this machine'
            } elseif ($emptyCode -ne 0) {
                Add-Result 'sql-gate' 'FAIL' "sql-review-gate exited $emptyCode on an empty diff (the gate itself is broken)"
            } elseif ($sqlCode -ne 1) {
                Add-Result 'sql-gate' 'FAIL' "sql-review-gate exited $sqlCode on SQL without a summary (expected 1; the gate is not enforcing)"
            } else {
                Add-Result 'sql-gate' 'PASS' 'SQL rule present; gate runs and rejects SQL without a summary (empty-diff + positive probe)'
            }
        } finally {
            Remove-Item -LiteralPath $probeRoot -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $emptyDiff, $sqlDiff -Force -ErrorAction SilentlyContinue
        }
    }

    $sqlHook = $hookPath
    if (Test-Path -LiteralPath $sqlHook) {
        $sqlHookText = [System.IO.File]::ReadAllText($sqlHook, [System.Text.Encoding]::UTF8)
        if ($sqlHookText -notmatch 'sql-review-gate') {
            Add-Result 'sql-gate' 'FAIL' 'pre-commit hook does not call sql-review-gate (re-run install-git-hooks.ps1)'
        } elseif ($hasSqlFlag -and $sqlGateFlag -and $sqlHookText -notmatch 'SQL_POLICY') {
            Add-Result 'sql-gate' 'FAIL' 'pre-commit hook predates the sqlGate policy; re-run install-git-hooks.ps1'
        } elseif ($sqlHookText -notmatch 'SQL_POLICY') {
            Add-Result 'sql-gate' 'WARN' 'legacy hook does not honor sqlGate; re-run install-git-hooks.ps1 for full fail-closed'
        }
    }
}

# ------------------------------------------------------------------ 8 resident
if (Test-Path -LiteralPath $agentsPath) {
    $lineCount = ([System.IO.File]::ReadAllLines($agentsPath, [System.Text.Encoding]::UTF8)).Count
    # Thin-resident is a principle, not a number; the budget here is only a
    # runaway backstop, so exceeding it warns instead of failing.
    if ($lineCount -le $MaxAgentsLines) {
        Add-Result 'resident' 'PASS' "AGENTS.md $lineCount line(s) (backstop $MaxAgentsLines)"
    } else {
        Add-Result 'resident' 'WARN' "AGENTS.md $lineCount line(s) exceeds the runaway backstop $MaxAgentsLines; move per-turn-optional content into rules/ or skills/"
    }
}

# --------------------------------------------------------------- 9 grounding
$groundingPath = Join-Path $rootPath 'scripts\verify-grounding.ps1'
if (Test-Path -LiteralPath $groundingPath) {
    $gOut  = & $PS -NoProfile -ExecutionPolicy Bypass -File $groundingPath -Root $rootPath -Quiet 2>&1
    $gCode = $LASTEXITCODE
    if ($gCode -eq 0) {
        Add-Result 'grounding' 'PASS' (($gOut | Select-Object -Last 1) -join '')
    } else {
        $first = ($gOut | Where-Object { $_ -match 'FAIL' } | Select-Object -First 1)
        Add-Result 'grounding' 'FAIL' "verify-grounding returns $gCode : $first"
    }
} else {
    Add-Result 'grounding' 'WARN' 'missing: scripts\verify-grounding.ps1'
}

# ------------------------------------------------------ 10 agents structure
# The resident file has a fixed information architecture. Without this check the
# installer can "merge" by appending one small section and still pass -- which is
# exactly how a thin AGENTS.md happens.
$agentsSections = @()
if ($cfg -and $cfg.agentsSections) { $agentsSections = @($cfg.agentsSections) }
if ($agentsSections.Count -gt 0 -and (Test-Path -LiteralPath $agentsPath)) {
    $agentsText = [System.IO.File]::ReadAllText($agentsPath, [System.Text.Encoding]::UTF8)
    $missingSec = @()
    foreach ($sec in $agentsSections) {
        if ($agentsText -notmatch [regex]::Escape([string]$sec)) { $missingSec += $sec }
    }
    if ($missingSec.Count -eq 0) {
        Add-Result 'agents' 'PASS' "$($agentsSections.Count) required section(s) present"
    } else {
        Add-Result 'agents' 'FAIL' ("missing section(s): " + ($missingSec -join ', '))
    }
    # template residue: any "<...>" slot must be replaced by facts or TODO.
    # Matching only the ASCII example prefix let a "# <project>" title survive.
    # Comments are stripped first: the skills-index marker pair is plumbing and
    # must not make a filled AGENTS.md look like a template. Inline code is
    # stripped too: "<feature>" in a command example is a runtime substitution
    # the next task fills, not an unfilled project fact -- the resident layer
    # must point at records generically, and the named-record check below is
    # what enforces that.
    $agentsProbed = Remove-HtmlComment $agentsText
    # [^`\r\n] keeps an unmatched backtick from swallowing placeholders on later
    # lines; inline code never spans lines in this file's own templates.
    $agentsProbed = $agentsProbed -replace '`[^`\r\n]*`', ''
    if ($agentsProbed -match '<[^<>\r\n]+>') {
        Add-Result 'agents' 'FAIL' 'template placeholder left in AGENTS.md (replace every <...> with project facts or TODO)'
    }
    # Inline code is exempt above, but "<like ...>" inside backticks is the
    # template's own example marker: a filled project has replaced them all.
    # Guidance only (WARN) -- the bare-slot FAIL above already catches an
    # uncompiled file, this names the leftover examples explicitly.
    $backtickedExamples = @([regex]::Matches($agentsText, '`<([^`\r\n]{1,40})>`') | ForEach-Object { $_.Groups[1].Value })
    if ($backtickedExamples.Count -gt 0) {
        Add-Result 'agents' 'WARN' ('AGENTS.md still carries ' + $backtickedExamples.Count + ' backticked template example(s) like <' + $backtickedExamples[0] + '>; replace them with real project facts')
    }

    # depth: headings alone are "hollow". Check that the load-bearing sections
    # actually contain rows / rules, otherwise the file only looks complete.
    # A section may be a markdown heading or a bold label (the template uses a
    # bold label for the command table), so both shapes start a section.
    function Get-SectionBody {
        param([string]$Text, [string]$Name)
        $out = @()
        $inside = $false
        $level = 0
        foreach ($line in ($Text -split "`n")) {
            if ($line -match '^(#{1,6})\s') {
                $hLevel = $matches[1].Length
                if ($inside) {
                    if ($hLevel -le $level) { break }
                    $out += $line
                    continue
                }
                if ($line -match [regex]::Escape($Name)) { $inside = $true; $level = $hLevel }
                continue
            }
            if (-not $inside -and $line -match ('^\*\*' + [regex]::Escape($Name) + '\*\*')) {
                $inside = $true
                $level = 2
                continue
            }
            if ($inside) { $out += $line }
        }
        return $out
    }

    $cmdBody = Get-SectionBody $agentsText ([string]$agentsSections[1])
    $cmdRows = @($cmdBody | Where-Object { $_ -match '^\|.*`[^`]+`' })
    if ($cmdRows.Count -ge 2) {
        Add-Result 'agents' 'PASS' "$($cmdRows.Count) runnable command row(s)"
    } else {
        Add-Result 'agents' 'FAIL' "run commands section is hollow ($($cmdRows.Count) row(s) with a backticked command)"
    }

    $rlBody = Get-SectionBody $agentsText ([string]$agentsSections[2])
    $rlRows = @($rlBody | Where-Object { $_ -match '^\|\s*R\d+\s*\|' })
    if ($rlRows.Count -ge 1) {
        Add-Result 'agents' 'PASS' "$($rlRows.Count) red-line row(s)"
    } else {
        Add-Result 'agents' 'FAIL' 'red lines section has no R-numbered row'
    }

    $tsBody = Get-SectionBody $agentsText ([string]$agentsSections[0])
    $tsRows = @($tsBody | Where-Object { $_ -match '^\|\s*[^|\-]+\s*\|' })
    if ($tsRows.Count -lt 3) {
        Add-Result 'agents' 'WARN' "tech stack table has only $($tsRows.Count) row(s)"
    }

    # A concrete feature name written into the resident layer outlives the task
    # that produced it: "every task must update
    # .harness/changes/addition-charge-doctor-remind/summary.md" was a real line
    # that had to be read, disbelieved and manually corrected in every later
    # task. Placeholders and the index rows are fine; a named record dir is not.
    # This scan deliberately does NOT strip inline code: a concrete name stays a
    # concrete name inside backticks, and only the <...> placeholder scan above
    # treats code spans as runtime substitutions.
    $namedRecords = @()
    foreach ($m in [regex]::Matches($agentsText, '\.harness[\\/]changes[\\/]([A-Za-z0-9][A-Za-z0-9_.\-]*)[\\/]summary\.md')) {
        $nm = $m.Groups[1].Value
        if ($nm -eq '_template') { continue }
        if ($namedRecords -notcontains $m.Value) { $namedRecords += $m.Value }
    }
    if ($namedRecords.Count -gt 0) {
        Add-Result 'agents' 'WARN' ('AGENTS.md names a concrete task record: ' + ($namedRecords -join ', ') + ' -- the resident layer must not point at one feature; use <feature> in inline code (a backticked placeholder passes the placeholder check)')
    }
}

# Installed platform subagents. Earlier templates carried <...> project paths
# that nobody filled, so the agent kept pointing at a directory that does not
# exist. The package now uses neutral wording; an upgrade never overwrites an
# existing agent file, so a WARN is the only way to surface the stale copy.
$agentPlaceholderFiles = @()
foreach ($agentDir in @('.trae\agents', '.claude\agents', '.codebuddy\agents')) {
    $ad = Join-Path $rootPath $agentDir
    if (-not (Test-Path -LiteralPath $ad)) { continue }
    foreach ($af in @(Get-ChildItem -LiteralPath $ad -Filter '*.md' -File -Force)) {
        $lines = [System.IO.File]::ReadAllLines($af.FullName, [System.Text.Encoding]::UTF8)
        $inFence = $false
        $hit = $false
        foreach ($line in $lines) {
            if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
            if ($inFence) { continue }
            # Output templates use <feature> etc. inside inline code; those are
            # runtime substitutions, not project facts. HTML comments are
            # markdown plumbing, not slots.
            $stripped = Remove-HtmlComment ($line -replace '`[^`]*`', '')
            if ($stripped -match '<[^<>\r\n]+>') { $hit = $true; break }
        }
        if ($hit) { $agentPlaceholderFiles += ($agentDir + '\' + $af.Name) }
    }
}
if ($agentPlaceholderFiles.Count -gt 0) {
    Add-Result 'agents' 'WARN' ('installed agent definition(s) still carry <...> placeholders: ' + ($agentPlaceholderFiles -join ', ') + '; merge the current template (it uses neutral wording) or fill them')
}

# ----------------------------------------------------------------- 11 metrics
$changesRoot = Join-Path $rootPath '.harness\changes'
if (Test-Path -LiteralPath $changesRoot) {
    $sumCount = 0
    # Upgrade records are harness maintenance, not tasks: keep them out of the
    # task count (metrics.ps1 does the same) and point at the right directory.
    $upgradeRecords = @()
    Get-ChildItem -LiteralPath $changesRoot -Directory -Force | Where-Object {
        $_.Name -ne '_template' -and $_.Name -notmatch '^harness-upgrade-'
    } | ForEach-Object {
        $sf = Join-Path $_.FullName 'summary.md'
        if (-not (Test-Path -LiteralPath $sf)) { return }
        $sumCount++
    }
    $upgradeRecords = @(Get-ChildItem -LiteralPath $changesRoot -Directory -Force |
                        Where-Object { $_.Name -match '^harness-upgrade-' } |
                        ForEach-Object { $_.Name })
    if ($upgradeRecords.Count -gt 0) {
        Add-Result 'metrics' 'WARN' ("$($upgradeRecords.Count) upgrade record(s) sit under .harness/changes; move them to .harness/maintenance/ so task counts and A6 stay about real work: " + (($upgradeRecords | Select-Object -First 5) -join ', '))
    }
    # Field-level validity is judged once, by check-summary.ps1 in check 13; a
    # second regex here is exactly how the checks drifted apart before.
    if ($sumCount -eq 0) {
        Add-Result 'metrics' 'WARN' 'no task summary yet (record one real task, then run metrics.ps1)'
    } else {
        Add-Result 'metrics' 'PASS' "$sumCount summary file(s) present (fields checked by summary-fields)"
    }

    # lesson promotion signal: without this, nobody runs metrics and the
    # "same mistake twice" rule never fires. WARN only -- it asks for a decision.
    $metricsPs = Join-Path $rootPath 'scripts\metrics.ps1'
    if ((Test-Path -LiteralPath $metricsPs) -and $psHost) {
        if ($psHost -eq 'powershell') {
            $mOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $metricsPs -Root $rootPath -Json 2>&1
        } else {
            $mOut = & pwsh -NoProfile -File $metricsPs -Root $rootPath -Json 2>&1
        }
        try {
            $mJson = ($mOut -join "`n") | ConvertFrom-Json
            if ($mJson.lessons) {
                foreach ($p in $mJson.lessons.PSObject.Properties) {
                    if ([int]$p.Value -ge 2 -and @($mJson.promoted) -notcontains $p.Name) {
                        Add-Result 'lessons' 'WARN' "lesson repeated $($p.Value)x: $($p.Name) -> promote into a rule, a gate or a skill"
                    }
                }
            }
        } catch {
            Add-Result 'lessons' 'WARN' 'metrics.ps1 -Json could not be parsed (lesson promotion check skipped)'
        }
    }
}

# ------------------------------------------------------------ 11b summary fields
# metrics.ps1 can only count what is present. This check reuses the same validator
# as stage-gate and pre-commit so the three cannot drift. WARN only: historical
# summaries may predate a field, and a FAIL here would block an otherwise sound
# install. New tasks are forced to comply by the gates, not by this report.
$checkSummaryPs = Join-Path $rootPath 'scripts\check-summary.ps1'
if (Test-Path -LiteralPath $changesRoot) {
    if (-not (Test-Path -LiteralPath $checkSummaryPs)) {
        Add-Result 'summary-fields' 'WARN' 'missing: scripts\check-summary.ps1 (field validation skipped)'
    } elseif (-not $psHost) {
        Add-Result 'summary-fields' 'WARN' 'no PowerShell host: summary field validation skipped'
    } else {
        $sfCount = 0
        $sfBad = 0
        $sfFirst = ''
        Get-ChildItem -LiteralPath $changesRoot -Directory -Force | Where-Object { $_.Name -ne '_template' } | ForEach-Object {
            $sf = Join-Path $_.FullName 'summary.md'
            if (-not (Test-Path -LiteralPath $sf)) { return }
            $sfCount++
            if ($psHost -eq 'powershell') {
                $sfOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $checkSummaryPs -Root $rootPath -File $sf -Stage final 2>&1
            } else {
                $sfOut = & pwsh -NoProfile -File $checkSummaryPs -Root $rootPath -File $sf -Stage final 2>&1
            }
            if ($LASTEXITCODE -ne 0) {
                $sfBad++
                if (-not $sfFirst) {
                    $firstLine = @($sfOut | Where-Object { $_ -match '\[FAIL\]' } | Select-Object -First 1)
                    $sfFirst = "$($_.Name): $firstLine"
                }
            }
        }
        if ($sfCount -gt 0) {
            if ($sfBad -eq 0) {
                Add-Result 'summary-fields' 'PASS' "$sfCount summary file(s) pass the field check"
            } else {
                Add-Result 'summary-fields' 'WARN' "$sfBad of $sfCount summary file(s) incomplete ($sfFirst)"
            }
        }
    }
}

# ---------------------------------------------------------------- 12 modules
# Module cards hold "what breaks here". A card without evidence is a rumour, and
# a card missing sections is a stub -- both are caught here.
$modulesRoot = Join-Path $rootPath '.harness\modules'
if (-not (Test-Path -LiteralPath $modulesRoot)) {
    Add-Result 'modules' 'WARN' 'no .harness\modules directory (module pitfalls have no home)'
} else {
    $cards = @(Get-ChildItem -LiteralPath $modulesRoot -File -Filter '*.md' -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin @('README.md') -and $_.Name -notlike '_*' })
    if ($cards.Count -eq 0) {
        Add-Result 'modules' 'WARN' 'no module card yet (create 3-5 high-traffic ones)'
    } else {
        $sections = @()
        if ($cfg -and $cfg.moduleSections) { $sections = @($cfg.moduleSections) }
        $bad = 0
        $noEvidence = 0
        foreach ($c in $cards) {
            $t = [System.IO.File]::ReadAllText($c.FullName, [System.Text.Encoding]::UTF8)
            $miss = @()
            foreach ($s in $sections) {
                if ($t -notmatch ('(?m)^#{1,6}\s.*' + [regex]::Escape([string]$s))) { $miss += $s }
            }
            if ($miss.Count -gt 0) { Add-Result 'modules' 'WARN' "$($c.BaseName): missing section(s): $($miss -join ',')"; $bad++ }
            if ($t -notmatch '(?m)^\s*-\s*\[E[12]\]') { Add-Result 'modules' 'FAIL' "$($c.BaseName): no [E1]/[E2] anchor"; $noEvidence++ }
        }
        if ($cards.Count -gt 0 -and $bad -eq 0 -and $noEvidence -eq 0) {
            Add-Result 'modules' 'PASS' "$($cards.Count) module card(s) complete"
        }

        # A trigger section is optional for migration, but a card without one
        # silently falls back to whole-card matching. Surface it so a newly
        # added card cannot regress structured matching unnoticed.
        $triggerSections = @()
        if ($cfg -and ($cfg.PSObject.Properties.Name -contains 'moduleTriggerSections') -and @($cfg.moduleTriggerSections).Count -gt 0) {
            $triggerSections = @($cfg.moduleTriggerSections)
        } else {
            $triggerSections = @((-join ([char]0x89E6, [char]0x53D1, [char]0x8BCD)), 'Triggers')
        }
        $triggerStrict = $false
        if ($cfg -and ($cfg.PSObject.Properties.Name -contains 'moduleTriggerStrict') -and $cfg.moduleTriggerStrict -eq $true) {
            $triggerStrict = $true
        }
        $missingTrigger = @()
        $badTrigger = @()
        $cnSep = -join ([char]0xFF0C, [char]0x3001, [char]0xFF1B)
        $splitRx = '[,;' + $cnSep + ']'
        $trimSet = (-join @([char]0x3002, [char]0xFF1A, [char]0xFF0C, '"', "'", '`', '.', ':', '*'))
        foreach ($c in $cards) {
            $t = [System.IO.File]::ReadAllText($c.FullName, [System.Text.Encoding]::UTF8)
            $body = ''
            foreach ($sn in $triggerSections) {
                if (-not $sn) { continue }
                $rx = '(?ms)^#{1,6}[ \t]*' + [regex]::Escape([string]$sn) + '[^\r\n]*\r?\n(.*?)(?=^#{1,6}[ \t]*|\z)'
                $m = [regex]::Match($t, $rx)
                if ($m.Success) { $body = $m.Groups[1].Value; break }
            }
            # Count tokens with the same separators harness-plan uses. A line
            # like "dict / SYS_DICTIONARY" is one unusable token there, so it
            # must not pass here as "the section has text".
            $tokens = 0
            $bad = @()
            if ($body) {
                $stripped = [regex]::Replace($body, '<!--.*?-->', '', [System.Text.RegularExpressions.RegexOptions]::Singleline)
                foreach ($line in @($stripped -split "`r?`n")) {
                    $s = $line.Trim()
                    if ($s -eq '') { continue }
                    if ($s.StartsWith('#') -or $s.StartsWith('>') -or $s.StartsWith('|') -or $s.StartsWith('```')) { continue }
                    $s = $s -replace '^[-*+]\s+', ''
                    $s = $s.Trim()
                    if ($s -eq '') { continue }
                    $parts = if ($s -match $splitRx) { @($s -split $splitRx) } else { @($s) }
                    foreach ($p in $parts) {
                        $tok = $p.Trim($trimSet.ToCharArray())
                        if ($tok.Length -lt 2) { continue }
                        if ($tok.Contains('<') -or $tok.Contains('>')) { continue }
                        if ($tok -match '[/\\]' -or $tok -match '\s') { $bad += $tok; continue }
                        $tokens++
                    }
                }
            }
            if ($bad.Count -gt 0) {
                $badTrigger += ($c.BaseName + ' (' + (($bad | Select-Object -First 3) -join ', ') + ')')
            } elseif ($tokens -eq 0) {
                $missingTrigger += $c.BaseName
            }
        }
        $mtKind = if ($triggerStrict) { 'FAIL' } else { 'WARN' }
        if ($missingTrigger.Count -gt 0) {
            Add-Result 'module-triggers' $mtKind ('{0} card(s) have no usable {1} section; module matching falls back to whole-card text: {2}' -f $missingTrigger.Count, $triggerSections[0], ($missingTrigger -join ', '))
        }
        if ($badTrigger.Count -gt 0) {
            Add-Result 'module-triggers' $mtKind ('{0} card(s) contain a trigger token that plan does not split (slash or whitespace); use comma / semicolon / ideographic separators or one per line: {1}' -f $badTrigger.Count, ($badTrigger -join '; '))
        }
        if ($missingTrigger.Count -eq 0 -and $badTrigger.Count -eq 0) {
            Add-Result 'module-triggers' 'PASS' "$($cards.Count) module card(s) declare usable trigger words"
        }
    }
}

# -------------------------------------------------------------------- summary
$failCount = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
$warnCount = @($results | Where-Object { $_.Status -eq 'WARN' }).Count
$passCount = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
# SKIP is "not checked", never "passed": it is counted and printed separately so
# a skipped runnable probe cannot masquerade as a green package.
$skipCount = @($results | Where-Object { $_.Status -eq 'SKIP' }).Count

if (-not $Quiet) {
    Write-Host ""
    Write-Host "harness verification -- $rootPath" -ForegroundColor Cyan
    Write-Host ("-" * 70)
    foreach ($r in $results) {
        $color = switch ($r.Status) {
            'PASS' { 'Green' }
            'WARN' { 'Yellow' }
            'SKIP' { 'DarkGray' }
            default { 'Red' }
        }
        Write-Host ("  [{0}] {1,-12} {2}" -f $r.Status, $r.Check, $r.Detail) -ForegroundColor $color
    }
    Write-Host ("-" * 70)
}

Write-Host ("RESULT pass={0} warn={1} fail={2} skip={3}" -f $passCount, $warnCount, $failCount, $skipCount) `
    -ForegroundColor $(if ($failCount -gt 0) { 'Red' } elseif ($warnCount -gt 0 -or $skipCount -gt 0) { 'Yellow' } else { 'Green' })

# Post-upgrade activation report: "installed" and "switched on" are different
# questions, so the report is delegated instead of being re-implemented here.
# Its exit code is advisory and never changes this script's result.
if ($UpgradeReport) {
    $reportPath = Join-Path $rootPath 'scripts\upgrade-report.ps1'
    if (Test-Path -LiteralPath $reportPath -PathType Leaf) {
        Write-Host ''
        & $PS -NoProfile -ExecutionPolicy Bypass -File $reportPath -Root $rootPath
    } else {
        Write-Host ''
        Write-Host '[MISSING] scripts\upgrade-report.ps1' -ForegroundColor Yellow
    }
}

if ($failCount -gt 0) {
    Write-Host ""
    Write-Host "Fix the FAIL rows above, then re-run this script." -ForegroundColor Red
    Complete-Harness 1
}

if ($warnCount -gt 0) {
    Write-Host ""
Write-Host "No blockers. WARN rows are optional hardening (see references/ on landing strategy)." -ForegroundColor Yellow
}

Complete-Harness 0
