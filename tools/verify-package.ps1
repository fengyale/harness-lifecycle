<#
  verify-package.ps1 -- harness-lifecycle checks itself before every commit

  WHY
    This package installs gates into other projects but had no gate of its own.
    Without one, every audit was a full scan, the same drift was found again and
    again, and "the doc says X but the script does Y" stayed invisible. This is
    the self-hosting counterpart: the package obeys the rule it sells.

  CHECKS
    1. parse      every .ps1 under assets/scripts and tools parses (PS 5.1 parser)
    2. encoding   each .ps1 is pure ASCII, or carries a UTF-8 BOM (PS 5.1 rule)
    3. json       every JSON config parses as JSON
    3b. version  VERSION and releases.json agree on the top version
    4. structure  required files exist; must-not-exist files are absent
    5. contracts  the same rule is not written differently in two places
                  (patterns and forbidden phrases live in tools/package-contract.json)
    5b. docs      counts quoted in the READMEs, the quality table and the HTML
                  page still match the files on disk
    6. smoke      install the hooks into a temp copy, run stage 4, uninstall again
                  (skipped by -Fast; the pre-commit hook uses -Fast)

  WHY -Fast EXISTS
    The pre-commit hook must stay fast enough that nobody reaches for --no-verify.
    Static checks (1-5) catch the drift that caused most of the review loops;
    the behavioural smoke (6) runs manually and before a release.

  USAGE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\verify-package.ps1 -Fast
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\verify-package.ps1

  EXIT CODE
    0 = all checks passed, 1 = at least one FAIL

  NOTE
    Pure ASCII on purpose (PS 5.1 reads a BOM-less .ps1 as ANSI). Chinese lives in
    tools/package-contract.json and other data files, which are read as UTF-8.
#>
[CmdletBinding()]
param(
    [switch]$Fast
)

$ErrorActionPreference = 'Stop'

$packageRoot = Split-Path -Parent $PSScriptRoot
$contractPath = Join-Path $PSScriptRoot 'package-contract.json'
$results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param([string]$Check, [string]$Status, [string]$Detail)
    $results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}

$PS = if (Get-Command powershell -ErrorAction SilentlyContinue) { 'powershell' } else { 'pwsh' }

# --------------------------------------------------------------- 0 contract file
if (-not (Test-Path -LiteralPath $contractPath)) {
    Add-Result 'structure' 'FAIL' 'missing: tools\package-contract.json'
    $contract = $null
} else {
    try {
        $contract = (Get-Content -LiteralPath $contractPath -Raw -Encoding UTF8) | ConvertFrom-Json
    } catch {
        Add-Result 'json' 'FAIL' "tools\package-contract.json is not valid JSON: $($_.Exception.Message)"
        $contract = $null
    }
}

# ---------------------------------------------------------------- 1 parse
$scriptFiles = @()
foreach ($dir in @('assets\scripts', 'assets\upgrade', 'tools', 'tests')) {
    $dp = Join-Path $packageRoot $dir
    if (-not (Test-Path -LiteralPath $dp)) { continue }
    $scriptFiles += @(Get-ChildItem -LiteralPath $dp -Filter *.ps1 -File -Force)
}

$parseBad = 0
foreach ($f in $scriptFiles) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) {
        $first = @($errors)[0]
        Add-Result 'parse' 'FAIL' ("{0}:{1}: {2}" -f $f.Name, $first.Extent.StartLineNumber, $first.Message)
        $parseBad++
    }
}
if ($parseBad -eq 0) { Add-Result 'parse' 'PASS' "$($scriptFiles.Count) .ps1 file(s) parse" }

# ------------------------------------------------------------- 2 encoding
# PS 5.1 reads a .ps1 without a BOM as ANSI, so non-ASCII text in such a file is
# parsed as different bytes than the author saw. A BOM is the only legal way to
# carry non-ASCII in a .ps1; otherwise the file must be pure ASCII.
$encBad = 0
foreach ($f in $scriptFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    # Count leading BOMs: a file written twice by a BOM-adding helper ends up with
    # two, which parses in neither PS 5.1 nor pwsh but still "has a BOM".
    $bomCount = 0
    while ((($bomCount * 3) + 2) -lt $bytes.Length -and
           $bytes[$bomCount * 3] -eq 0xEF -and
           $bytes[($bomCount * 3) + 1] -eq 0xBB -and
           $bytes[($bomCount * 3) + 2] -eq 0xBF) { $bomCount++ }
    if ($bomCount -gt 1) {
        Add-Result 'encoding' 'FAIL' "$($f.Name): $bomCount UTF-8 BOMs at the start (only one is legal)"
        $encBad++
        continue
    }
    if ($bomCount -eq 1) { continue }
    $nonAscii = 0
    foreach ($b in $bytes) { if ($b -gt 127) { $nonAscii++ } }
    if ($nonAscii -gt 0) {
        Add-Result 'encoding' 'FAIL' "$($f.Name): $nonAscii non-ASCII byte(s) without a UTF-8 BOM"
        $encBad++
    }
}
if ($encBad -eq 0) { Add-Result 'encoding' 'PASS' 'ASCII without BOM, or UTF-8 with BOM' }

# ----------------------------------------------------------------- 3 json
$jsonFiles = @()
foreach ($dir in @('assets\scripts', 'tools')) {
    $dp = Join-Path $packageRoot $dir
    if (-not (Test-Path -LiteralPath $dp)) { continue }
    $jsonFiles += @(Get-ChildItem -LiteralPath $dp -Filter *.json -File -Force)
}
$jsonBad = 0
foreach ($f in $jsonFiles) {
    try {
        $null = (Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8) | ConvertFrom-Json
    } catch {
        Add-Result 'json' 'FAIL' "$($f.Name) is not valid JSON: $($_.Exception.Message)"
        $jsonBad++
    }
}
if ($jsonBad -eq 0) { Add-Result 'json' 'PASS' "$($jsonFiles.Count) JSON file(s) parse" }

# ------------------------------------------------------------- 3b version
# VERSION is the changelog source; releases.json is generated from it for the
# release tool. Two copies drift, so compare the top entries here instead of
# trusting a human to update both.
$verPath = Join-Path $packageRoot 'VERSION'
$relPath = Join-Path $packageRoot 'releases.json'
if ((Test-Path -LiteralPath $verPath) -and (Test-Path -LiteralPath $relPath)) {
    try {
        $verLine = @([System.IO.File]::ReadAllLines($verPath, [System.Text.Encoding]::UTF8) | Select-Object -First 1)[0]
        $ver = if ($verLine -match 'VERSION\s+(\d+\.\d+\.\d+)') { $matches[1] } else { $null }
        # Do not wrap in @(): PS 5.1 returns the JSON array as one Object[], and
        # @(...)[0] would then be the whole array (all versions joined by spaces).
        $rels = (Get-Content -LiteralPath $relPath -Raw -Encoding UTF8) | ConvertFrom-Json
        $top = if ($rels -and @($rels).Count -gt 0) { [string](@($rels) | Select-Object -First 1).version } else { $null }
        if (-not $ver) {
            Add-Result 'version' 'FAIL' 'VERSION has no x.y.z header'
        } elseif ($top -ne $ver) {
            Add-Result 'version' 'FAIL' "releases.json top version $top != VERSION $ver (run tools\parse-changelog.py)"
        } else {
            Add-Result 'version' 'PASS' "VERSION and releases.json both say $ver"
        }
    } catch {
        Add-Result 'version' 'FAIL' "cannot compare VERSION with releases.json: $($_.Exception.Message)"
    }
}

# ------------------------------------------------------------ 4 structure
if ($contract) {
    $miss = 0
    foreach ($rel in @($contract.requiredFiles)) {
        $full = Join-Path $packageRoot ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full)) {
            Add-Result 'structure' 'FAIL' "missing: $rel"
            $miss++
        }
    }
    foreach ($rel in @($contract.mustNotExist)) {
        $full = Join-Path $packageRoot ($rel -replace '/', '\')
        if (Test-Path -LiteralPath $full) {
            Add-Result 'structure' 'FAIL' "must not ship: $rel"
            $miss++
        }
    }
    # Agent definitions are discovered through their frontmatter. A template
    # without name/description is invisible to the platform -- that is how the
    # three subagents ended up "installed but only callable by hand". Tool names
    # must match the platform's exact (capitalized) names: lowercase names such
    # as "read, grep, glob, shell" are filtered out and leave only Skill, so a
    # delegated reviewer cannot read the repo or run git diff.
    $agentTplDir = Join-Path $packageRoot 'assets\.trae\agents'
    if (Test-Path -LiteralPath $agentTplDir) {
        foreach ($af in @(Get-ChildItem -LiteralPath $agentTplDir -Filter '*.md' -File -Force)) {
            $head = [System.IO.File]::ReadAllLines($af.FullName, [System.Text.Encoding]::UTF8)
            $hasName = $false
            $hasDesc = $false
            $toolsTokens = @()
            if ($head.Count -gt 0 -and $head[0].Trim() -eq '---') {
                for ($i = 1; $i -lt $head.Count; $i++) {
                    if ($head[$i].Trim() -eq '---') { break }
                    if ($head[$i] -match '^name:\s*\S') { $hasName = $true }
                    if ($head[$i] -match '^description:\s*\S') { $hasDesc = $true }
                    if ($head[$i] -match '^tools:\s*(.*)$') {
                        $rawTools = $matches[1].Trim()
                        if ($rawTools.Length -gt 0) {
                            foreach ($t in ($rawTools -split ',')) {
                                $tt = $t.Trim().Trim([char]34).Trim([char]39)
                                if ($tt.Length -gt 0) { $toolsTokens += $tt }
                            }
                        } else {
                            $j = $i + 1
                            while ($j -lt $head.Count -and $head[$j] -match '^\s*-\s*(.+)$') {
                                $tt = $matches[1].Trim().Trim([char]34).Trim([char]39)
                                if ($tt.Length -gt 0) { $toolsTokens += $tt }
                                $j++
                            }
                        }
                    }
                }
            }
            if (-not $hasName -or -not $hasDesc) {
                Add-Result 'structure' 'FAIL' ("agent template needs name/description frontmatter: assets/.trae/agents/" + $af.Name)
                $miss++
            } elseif (-not (($toolsTokens -ccontains 'Read') -and (($toolsTokens -ccontains 'Grep') -or ($toolsTokens -ccontains 'Glob')))) {
                Add-Result 'structure' 'FAIL' ("agent template needs platform tool names in tools: (e.g. Read, Grep, Glob, Bash): assets/.trae/agents/" + $af.Name)
                $miss++
            }
        }
    }
    if ($miss -eq 0) { Add-Result 'structure' 'PASS' 'required files present, package-only files absent' }
}

# ------------------------------------------------------- 4b template markers
# Skills are compiled per project, so a template must keep package blocks and
# project blocks separable: package blocks are replaced on upgrade, project
# blocks survive it. A slot inside a package block is the one mistake that
# silently leaks one project's bindings into the next install.
$markerBad = 0
$markerCount = 0
$tplSkills = Join-Path $packageRoot 'assets\.harness\skills'
if (Test-Path -LiteralPath $tplSkills) {
    foreach ($sf in @(Get-ChildItem -LiteralPath $tplSkills -Recurse -Filter 'SKILL.md' -File -Force)) {
        $text = [System.IO.File]::ReadAllText($sf.FullName, [System.Text.Encoding]::UTF8)
        if ($text -notmatch '<!--\s*harness:(package|project):begin') { continue }
        $markerCount++
        $rel = $sf.FullName.Substring($packageRoot.Length).TrimStart('\', '/') -replace '\\', '/'
        $lines = [System.IO.File]::ReadAllLines($sf.FullName, [System.Text.Encoding]::UTF8)
        $stack = New-Object System.Collections.Generic.List[string]
        $ids = @{}
        $inFence = $false
        $slotInPkg = 0
        $anchorInPkg = 0
        $angleInPkg = 0
        $skeletonInPkg = 0
        $prjN = 0
        $bad = 0
        foreach ($line in $lines) {
            if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
            if ($inFence) { continue }
            if ($line -match '<!--\s*harness:(package|project):begin\s+([A-Za-z0-9][A-Za-z0-9-]*)\s*-->') {
                $kind = $matches[1]
                $id = $matches[2]
                if ($kind -eq 'project') { $prjN++ }
                if ($stack.Count -gt 0) {
                    Add-Result 'markers' 'FAIL' "${rel}: nested marker $kind/$id"
                    $bad++
                }
                $key = $kind + '/' + $id
                if ($ids.ContainsKey($key)) {
                    Add-Result 'markers' 'FAIL' "${rel}: duplicate marker id $key"
                    $bad++
                } else {
                    $ids[$key] = $true
                }
                $stack.Add($key)
                continue
            }
            if ($line -match '<!--\s*harness:(package|project):end\s*-->') {
                $kind = $matches[1]
                if ($stack.Count -eq 0) {
                    Add-Result 'markers' 'FAIL' "${rel}: $kind end without begin"
                    $bad++
                } else {
                    $top = $stack[$stack.Count - 1]
                    if (-not $top.StartsWith($kind + '/')) {
                        Add-Result 'markers' 'FAIL' "${rel}: $kind end closes $top"
                        $bad++
                    }
                    $stack.RemoveAt($stack.Count - 1)
                }
                continue
            }
            if ($stack.Count -gt 0 -and $stack[$stack.Count - 1].StartsWith('package/')) {
                if ($line -match '<!--\s*slot:') { $slotInPkg++ }
                if ($line -match '^\s*-\s*\[(E0|E1|E2)\]') { $anchorInPkg++ }
                # An angle-bracket blank inside a package block has no owner: the
                # upgrade copies the block into every project verbatim, so the
                # blank survives forever and reads like an unfilled template.
                if ($line -notmatch '<!--' -and $line -match '<[^<>\r\n]+>' -and $line -notmatch '<br\s*/?>') { $angleInPkg++ }
                # An install-time note ("this file is a skeleton") is copied into
                # every project and never removed, so after compilation the skill
                # reads as unfinished and points at slot comments that are gone.
                $skeletonWord = -join @([char]0x672C, [char]0x6587, [char]0x4EF6, [char]0x662F, [char]0x9AA8, [char]0x67B6)
                if ($line.Contains($skeletonWord)) { $skeletonInPkg++ }
            }
        }
        if ($stack.Count -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $($stack.Count) block marker(s) not closed"
            $bad++
        }
        if ($slotInPkg -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $slotInPkg slot line(s) inside a package block; slots belong in a project block"
            $bad++
        }
        if ($anchorInPkg -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $anchorInPkg evidence anchor(s) inside a package block"
            $bad++
        }
        if ($angleInPkg -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $angleInPkg angle-bracket blank(s) inside a package block; upgrade copies the block into every project, so the blank never gets filled (use a neutral word instead)"
            $bad++
        }
        if ($skeletonInPkg -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $skeletonInPkg install-time skeleton note(s) inside a package block; the note is copied into every compiled skill and reads as stale after the slots are filled"
            $bad++
        }
        # A template with only package blocks has nowhere for the installer to put
        # project facts, so the skill can never be compiled for a real project.
        if ($prjN -eq 0) {
            Add-Result 'markers' 'FAIL' "${rel}: no project block (slots need a project block to live in)"
            $bad++
        }
        $markerBad += $bad
    }
}
# ------------------------------------------------- 4c upgrade block markers
# AGENTS.md and the project rules carry harness:upgrade blocks that the upgrade
# inserts or replaces verbatim. A malformed marker (unpaired, an angle-bracket
# blank, a slot) would silently stop that paragraph from being merged into every
# existing project, so the package checks its own blocks here.
$upgradeBlocks = 0
$assetsRoot = Join-Path $packageRoot 'assets'
if (Test-Path -LiteralPath $assetsRoot) {
    foreach ($uf in @(Get-ChildItem -LiteralPath $assetsRoot -Recurse -File -Filter '*.md' -Force)) {
        $uLines = [System.IO.File]::ReadAllLines($uf.FullName, [System.Text.Encoding]::UTF8)
        $hasUpgrade = $false
        foreach ($ul in $uLines) {
            if ($ul -match 'harness:upgrade:') { $hasUpgrade = $true; break }
        }
        if (-not $hasUpgrade) { continue }
        # Anchor on the fixed layout; Substring over the root breaks on 8.3 names.
        $rm = [regex]::Match($uf.FullName, '\\assets\\(.+)$')
        $rel = if ($rm.Success) { 'assets/' + ($rm.Groups[1].Value -replace '\\', '/') } else { $uf.Name }
        $stack = New-Object System.Collections.Generic.List[string]
        $uIds = @{}
        $bad = 0
        foreach ($ul in $uLines) {
            if ($ul -match '<!--\s*harness:upgrade:begin\s+id=([A-Za-z0-9][A-Za-z0-9-]*)\s*-->') {
                $id = $matches[1]
                if ($stack.Count -gt 0) {
                    Add-Result 'markers' 'FAIL' "${rel}: nested harness:upgrade block $id"
                    $bad++
                }
                if ($uIds.ContainsKey($id)) {
                    Add-Result 'markers' 'FAIL' "${rel}: duplicate harness:upgrade id $id"
                    $bad++
                } else {
                    $uIds[$id] = $true
                }
                $stack.Add($id)
                $upgradeBlocks++
                continue
            }
            if ($ul -match '<!--\s*harness:upgrade:end(?:\s+id=([A-Za-z0-9-]+))?\s*-->') {
                $endId = $matches[1]
                if ($stack.Count -eq 0) {
                    Add-Result 'markers' 'FAIL' "${rel}: harness:upgrade end without begin"
                    $bad++
                } else {
                    $top = $stack[$stack.Count - 1]
                    if ($endId -and $endId -ne $top) {
                        Add-Result 'markers' 'FAIL' "${rel}: harness:upgrade end id $endId closes $top"
                        $bad++
                    }
                    $stack.RemoveAt($stack.Count - 1)
                }
                continue
            }
            if ($stack.Count -gt 0) {
                # The block is copied into every project; a blank or a slot in it
                # would remain unfilled forever.
                if ($ul -notmatch '<!--' -and $ul -match '<[^<>\r\n]+>') {
                    Add-Result 'markers' 'FAIL' "${rel}: angle-bracket blank inside harness:upgrade block $($stack[$stack.Count - 1])"
                    $bad++
                }
                if ($ul -match '<!--\s*slot:') {
                    Add-Result 'markers' 'FAIL' "${rel}: slot marker inside harness:upgrade block $($stack[$stack.Count - 1])"
                    $bad++
                }
            }
        }
        if ($stack.Count -gt 0) {
            Add-Result 'markers' 'FAIL' "${rel}: $($stack.Count) harness:upgrade block(s) not closed"
            $bad++
        }
        $markerBad += $bad
    }
}

if ($markerCount -eq 0) {
    # The loop above skips a file without markers, so an empty template tree (or
    # a broken marker syntax) used to print "0 template skill(s)" and PASS.
    Add-Result 'markers' 'FAIL' 'no template skill carries package/project markers'
} elseif ($markerBad -eq 0) {
    Add-Result 'markers' 'PASS' "$markerCount template skill(s) carry balanced package/project blocks; $upgradeBlocks harness:upgrade block(s) well formed"
}

# ------------------------------------------------------------ 5 contracts
# Each contract pins one sentence of the same rule to the files that carry it.
# Without this, a fix in the script leaves the doc describing the old behaviour,
# and the next agent follows the doc instead of the script.
if ($contract) {
    $contractBad = 0
    foreach ($c in @($contract.contracts)) {
        $full = Join-Path $packageRoot ([string]$c.file -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full)) {
            Add-Result 'contract' 'FAIL' "$($c.id): missing $($c.file)"
            $contractBad++
            continue
        }
        $text = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8)
        $patterns = @()
        if ($c.pattern)  { $patterns = @($c.pattern) }
        if ($c.patterns) { $patterns = @($c.patterns) }
        # A typo in the key ("patern") used to make the entry pass silently:
        # every contract must assert something.
        if ($patterns.Count -eq 0 -and -not $c.forbid) {
            Add-Result 'contract' 'FAIL' "$($c.id): entry has no pattern/patterns/forbid"
            $contractBad++
            continue
        }
        foreach ($p in $patterns) {
            if (-not [regex]::IsMatch($text, [string]$p)) {
                Add-Result 'contract' 'FAIL' "$($c.id): $($c.file) no longer matches the contract"
                $contractBad++
            }
        }
        if ($c.forbid -and [regex]::IsMatch($text, [string]$c.forbid)) {
            Add-Result 'contract' 'FAIL' "$($c.id): $($c.file) still contains the retired wording"
            $contractBad++
        }
    }
    # The READMEs quote the count in the sample output; adding a contract without
    # updating them is exactly the drift this package exists to prevent.
    $contractN = @($contract.contracts).Count
    $repoRoot = Split-Path $PSScriptRoot -Parent
    foreach ($doc in @('README.md', 'README.en.md')) {
        $docPath = Join-Path $repoRoot $doc
        if (-not (Test-Path -LiteralPath $docPath)) { continue }
        $docText = Get-Content -LiteralPath $docPath -Raw -Encoding UTF8
        if ($docText -notmatch ("{0} rule/script/doc contract" -f $contractN)) {
            Add-Result 'contract' 'FAIL' "$doc quotes a stale contract count; expected '$contractN rule/script/doc contract(s)'"
            $contractBad++
        }
    }
    if ($contractBad -eq 0) { Add-Result 'contract' 'PASS' "$contractN rule/script/doc contract(s) hold" }
}

# ---------------------------------------------------------------- 5b docs
# Counts quoted in README.md, README.en.md, the quality table and the HTML
# page are derived from files on disk. Updating them by hand is what let
# "21 .ps1" and "26 contracts" survive several releases, so assert them.
# Non-ASCII file names and phrases are built from code points: this script must
# stay pure ASCII for PS 5.1.
$docsBad = 0
$repoRoot = Split-Path $PSScriptRoot -Parent
$ps1N = $scriptFiles.Count
$contractTotal = if ($contract) { @($contract.contracts).Count } else { 0 }
# Chinese phrases used by the assertions below, built from code points.
$tiao = [string][char]0x6761
$kuaWenJian = -join ([char]0x8DE8, [char]0x6587, [char]0x4EF6)
$qiYue = -join ([char]0x5951, [char]0x7EA6)

foreach ($doc in @('README.md', 'README.en.md')) {
    $docPath = Join-Path $repoRoot $doc
    if (-not (Test-Path -LiteralPath $docPath)) { continue }
    $docText = Get-Content -LiteralPath $docPath -Raw -Encoding UTF8
    if ($docText -notmatch ('(?<![\d]){0} \.ps1 file\(s\) parse' -f $ps1N)) {
        Add-Result 'docs' 'FAIL' "$doc quotes a stale .ps1 count; expected '$ps1N .ps1 file(s) parse'"
        $docsBad++
    }
    if ($contractTotal -gt 0) {
        foreach ($m in [regex]::Matches($docText, '(\d+)\s+(?:rule/script/doc contract|cross-file contracts)')) {
            if ([int]$m.Groups[1].Value -ne $contractTotal) {
                Add-Result 'docs' 'FAIL' "$doc says '$($m.Value)' but the package has $contractTotal contracts"
                $docsBad++
            }
        }
        # Chinese wording for the count, built from the code points above.
        $cnPattern = '(\d+)\s*' + $tiao + '(' + $kuaWenJian + ')?' + $qiYue
        foreach ($m in [regex]::Matches($docText, $cnPattern)) {
            if ([int]$m.Groups[1].Value -ne $contractTotal) {
                Add-Result 'docs' 'FAIL' "$doc says '$($m.Value)' but the package has $contractTotal contracts"
                $docsBad++
            }
        }
    }
}

# Quality table: skill totals plus one entry per shipped gate script.
$qgName = (-join ([char]0x8D28, [char]0x91CF, [char]0x5206, [char]0x7EA7)) + '.md'
$qgPath = Join-Path (Join-Path $repoRoot 'references') $qgName
if (Test-Path -LiteralPath $qgPath) {
    $qgText = Get-Content -LiteralPath $qgPath -Raw -Encoding UTF8
    $skillFiles = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot 'assets\.harness\skills') -Recurse -Filter 'SKILL.md' -File -Force)
    $skillLines = 0
    foreach ($sf in $skillFiles) { $skillLines += ([System.IO.File]::ReadAllLines($sf.FullName)).Count }
    $ge = [string][char]0x4E2A
    $gong = [string][char]0x5171
    $hang = [string][char]0x884C
    $mid = [string][char]0x00B7
    $expect = "$($skillFiles.Count) $ge $mid $gong $skillLines $hang"
    if ($qgText -notmatch [regex]::Escape($expect)) {
        Add-Result 'docs' 'FAIL' "references\$qgName quotes stale skill totals; expected '$expect'"
        $docsBad++
    }
    foreach ($sf in @(Get-ChildItem -LiteralPath (Join-Path $packageRoot 'assets\scripts') -File -Force)) {
        if ($sf.Extension -notin @('.ps1', '.py')) { continue }
        $base = [System.IO.Path]::GetFileNameWithoutExtension($sf.Name)
        if ($qgText -notmatch [regex]::Escape('`scripts/' + $base)) {
            Add-Result 'docs' 'FAIL' "references\$qgName has no row for scripts\$($sf.Name)"
            $docsBad++
        }
    }
}

# HTML page: every version string must be the current VERSION.
$htmlPath = Join-Path (Join-Path $repoRoot 'docs') 'usage-and-mechanism.html'
if (Test-Path -LiteralPath $htmlPath) {
    $verNow = ''
    if (Test-Path -LiteralPath $verPath) {
        $first = @([System.IO.File]::ReadAllLines($verPath, [System.Text.Encoding]::UTF8) | Select-Object -First 1)[0]
        if ($first -match 'VERSION\s+(\d+\.\d+\.\d+)') { $verNow = $matches[1] }
    }
    if ($verNow) {
        $html = Get-Content -LiteralPath $htmlPath -Raw -Encoding UTF8
        $versionHits = @([regex]::Matches($html, 'v(\d+\.\d+\.\d+)'))
        if ($versionHits.Count -eq 0) {
            Add-Result 'docs' 'FAIL' 'docs\usage-and-mechanism.html has no version marker'
            $docsBad++
        }
        foreach ($h in $versionHits) {
            if ($h.Groups[1].Value -ne $verNow) {
                Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html says $($h.Value); expected v$verNow"
                $docsBad++
                break
            }
        }
        # The header comment says "explainer for Harness Lifecycle 1.32.1" with no
        # "v", so the check above never saw it and it drifted two releases. Only
        # the "<product name> <x.y.z>" shape is asserted: body text also cites
        # "from 1.31.25 the gate refreshes ..." and those historical dates are
        # correct as written.
        $nameVer = [regex]::Match($html, '(?i)Harness Lifecycle\s+(\d+\.\d+\.\d+)')
        if ($nameVer.Success -and $nameVer.Groups[1].Value -ne $verNow) {
            Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html header says 'Harness Lifecycle $($nameVer.Groups[1].Value)'; expected $verNow"
            $docsBad++
        }
        if ($contractTotal -gt 0) {
            # The hero chip "<b>52</b> ... " quotes the contract count; the version
            # check alone let a stale "26" survive there.
            $chipPattern = '<b>(\d+)</b>\s*' + $tiao + $kuaWenJian + $qiYue
            $chips = @([regex]::Matches($html, $chipPattern))
            if ($chips.Count -eq 0) {
                Add-Result 'docs' 'FAIL' 'docs\usage-and-mechanism.html has no contract-count chip'
                $docsBad++
            }
            foreach ($c in $chips) {
                if ([int]$c.Groups[1].Value -ne $contractTotal) {
                    Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html chip says $($c.Groups[1].Value) contracts; expected $contractTotal"
                    $docsBad++
                }
            }
            # Every other "<N> tiao kua-wen-jian qi-yue" mention (the hero .stat
            # block) must match too; a stale "70" survived there because only the
            # chip was checked. Phrase chars come from the code points above.
            foreach ($m in [regex]::Matches($html, '(\d+)\s*' + $tiao + $kuaWenJian + $qiYue)) {
                if ([int]$m.Groups[1].Value -ne $contractTotal) {
                    Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html says '$($m.Value)' but the package has $contractTotal contracts"
                    $docsBad++
                }
            }
            # The short form "<N> tiao qi-yue" (no "cross-file") appears in the
            # self-check card. It was the one wording the checks above missed, so
            # "77 contracts" survived two releases next to a correct "91".
            foreach ($m in [regex]::Matches($html, '(\d+)\s*' + $tiao + $qiYue + '(?!\s*' + $kuaWenJian + ')')) {
                if ([int]$m.Groups[1].Value -ne $contractTotal) {
                    Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html says '$($m.Value)' but the package has $contractTotal contracts"
                    $docsBad++
                }
            }
            # The ".ps1" badge must match the parse count (assets + tools + tests).
            # The optional CJK counter word is built from its code point.
            $geCn = [string][char]0x4E2A
            foreach ($m in [regex]::Matches($html, '(\d+)\s*(?:' + $geCn + ' )?\.ps1')) {
                if ([int]$m.Groups[1].Value -ne $ps1N) {
                    Add-Result 'docs' 'FAIL' "docs\usage-and-mechanism.html says '$($m.Groups[1].Value) .ps1' but the package parses $($ps1N)"
                    $docsBad++
                }
            }
        }
    }
}

# The second published page (docs\overview.html) carried its own version markers
# and was never checked: it sat at v1.34.1 for a whole release while the other
# page was updated. Assert every vX.Y.Z occurrence in it, same as above.
$overviewPath = Join-Path (Join-Path $repoRoot 'docs') 'overview.html'
if (Test-Path -LiteralPath $overviewPath) {
    $ovNow = ''
    if (Test-Path -LiteralPath $verPath) {
        $ovFirst = @([System.IO.File]::ReadAllLines($verPath, [System.Text.Encoding]::UTF8) | Select-Object -First 1)[0]
        if ($ovFirst -match 'VERSION\s+(\d+\.\d+\.\d+)') { $ovNow = $matches[1] }
    }
    if ($ovNow) {
        $ov = Get-Content -LiteralPath $overviewPath -Raw -Encoding UTF8
        foreach ($h in @([regex]::Matches($ov, 'v(\d+\.\d+\.\d+)'))) {
            if ($h.Groups[1].Value -ne $ovNow) {
                Add-Result 'docs' 'FAIL' "docs\overview.html says $($h.Value); expected v$ovNow"
                $docsBad++
                break
            }
        }
    }
}

# Case-study READMEs: the "package is at vX.Y.Z" line is a frozen snapshot, so
# nothing rewrote it when the version moved (it drifted to v1.31.3 while VERSION
# was v1.31.1). Only that one sentence is asserted: the same files also carry the
# record-date version (v1.18.0), which must NOT be rewritten.
$csVer = ''
if (Test-Path -LiteralPath $verPath) {
    $csFirst = @([System.IO.File]::ReadAllLines($verPath, [System.Text.Encoding]::UTF8) | Select-Object -First 1)[0]
    if ($csFirst -match 'VERSION\s+(\d+\.\d+\.\d+)') { $csVer = $matches[1] }
}
if ($csVer) {
    # Chinese wording built from code points: this script stays pure ASCII.
    $csCn = -join ([char]0x5305, [char]0x672C, [char]0x8EAB, [char]0x5DF2, [char]0x8FED, [char]0x4EE3, [char]0x5230)
    foreach ($csDoc in @('README.md', 'README.en.md')) {
        $csPath = Join-Path (Join-Path (Join-Path $repoRoot 'docs') 'case-study') $csDoc
        if (-not (Test-Path -LiteralPath $csPath)) { continue }
        $csText = Get-Content -LiteralPath $csPath -Raw -Encoding UTF8
        $csHit = [regex]::Match($csText, [regex]::Escape($csCn) + '\s*v(\d+\.\d+\.\d+)')
        if (-not $csHit.Success) {
            $csHit = [regex]::Match($csText, 'The package itself is now v(\d+\.\d+\.\d+)')
        }
        if (-not $csHit.Success) {
            Add-Result 'docs' 'FAIL' "docs\case-study\$csDoc has no 'package is at vX.Y.Z' line"
            $docsBad++
        } elseif ($csHit.Groups[1].Value -ne $csVer) {
            Add-Result 'docs' 'FAIL' "docs\case-study\$csDoc says v$($csHit.Groups[1].Value); expected v$csVer"
            $docsBad++
        }
    }
}

if ($docsBad -eq 0) {
    Add-Result 'docs' 'PASS' 'README counts, reference numbers, page and case-study versions match the files'
}

# --------------------------------------------------------------- 6 smoke
if (-not $Fast) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('hb-self-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $smokeBad = 0
    try {
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $packageRoot 'assets\scripts') -Destination (Join-Path $tmp 'scripts') -Recurse
        New-Item -ItemType Directory -Force -Path (Join-Path $tmp '.harness\metrics') | Out-Null
        $ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $line = '{"event":"scan","ts":"' + $ts + '","blocked":0,"files":1,"hunks":1}'
        Set-Content -LiteralPath (Join-Path $tmp '.harness\metrics\gate.jsonl') -Value $line -Encoding UTF8

        & git -C $tmp init -q | Out-Null
        if ($LASTEXITCODE -ne 0) { Add-Result 'smoke' 'FAIL' 'git init failed'; $smokeBad++ }

        if ($smokeBad -eq 0) {
            & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\install-git-hooks.ps1') -Root $tmp | Out-Null
            if ($LASTEXITCODE -ne 0) { Add-Result 'smoke' 'FAIL' 'install-git-hooks.ps1 failed'; $smokeBad++ }
            foreach ($h in @('pre-commit', 'post-commit', 'pre-merge-commit')) {
                if (-not (Test-Path -LiteralPath (Join-Path $tmp ('.git\hooks\' + $h)))) {
                    Add-Result 'smoke' 'FAIL' "hook not installed: $h"
                    $smokeBad++
                }
            }
        }

        if ($smokeBad -eq 0) {
            & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\stage-gate.ps1') -Root $tmp -Stage 4 | Out-Null
            if ($LASTEXITCODE -ne 0) { Add-Result 'smoke' 'FAIL' 'stage-gate -Stage 4 is not OPEN with both hooks installed'; $smokeBad++ }
        }

        # Negative probe: the untouched summary template must be REJECTED. The
        # earlier smoke only proved a happy path, so a broken check-summary could
        # still pass the package gate.
        if ($smokeBad -eq 0) {
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp '.harness\changes\demo') | Out-Null
            Copy-Item -LiteralPath (Join-Path $packageRoot 'assets\.harness\changes\_template\summary.md') -Destination (Join-Path $tmp '.harness\changes\demo\summary.md')
            & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\check-summary.ps1') -Root $tmp -Feature demo -Stage initial | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Add-Result 'smoke' 'FAIL' 'check-summary accepted the unfilled summary template'
                $smokeBad++
            }
        }

        # Negative probe: sqlGate=true + a SQL rule with no gate runtime must be
        # a FAIL. This is the fail-open that used to leave the SQL gate silently
        # disabled when the script was deleted.
        if ($smokeBad -eq 0) {
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp '.harness\rules') | Out-Null
            # ASCII file name: this script is pure ASCII by design (PS 5.1 rule);
            # the hook/verify matcher only needs the "SQL*.md" prefix.
            Set-Content -LiteralPath (Join-Path $tmp '.harness\rules\SQL-review.md') -Value @(
                '# SQL review',
                '',
                '- evaluate tables',
                '- estimate rows',
                '- check the access path'
            ) -Encoding UTF8
            Remove-Item -LiteralPath (Join-Path $tmp 'scripts\sql-review-gate.ps1') -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Join-Path $tmp 'scripts\sql-review-gate.py') -Force -ErrorAction SilentlyContinue
            $sqlOut = & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\verify-harness.ps1') -Root $tmp 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or $sqlOut -notmatch '\[FAIL\]\s+sql-gate') {
                Add-Result 'smoke' 'FAIL' 'verify-harness did not FAIL sql-gate when the gate runtime was missing'
                $smokeBad++
            }
        }

        # Negative probe: a hollow gate (0 bytes) must not pass the runnability
        # check just because PowerShell can execute an empty script.
        if ($smokeBad -eq 0) {
            Set-Content -LiteralPath (Join-Path $tmp 'scripts\sql-review-gate.ps1') -Value '' -Encoding ASCII
            $hollowOut = & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\verify-harness.ps1') -Root $tmp 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or $hollowOut -notmatch '\[FAIL\]\s+sql-gate') {
                Add-Result 'smoke' 'FAIL' 'verify-harness accepted an empty sql-review-gate.ps1'
                $smokeBad++
            }
        }

        # Negative probe: a no-op gate with a sql_review comment passes the
        # content check but lets SQL through. The positive probe must catch it.
        if ($smokeBad -eq 0) {
            $noop = '# sql_review' + ("`n# padding line" * 200)
            Set-Content -LiteralPath (Join-Path $tmp 'scripts\sql-review-gate.ps1') -Value $noop -Encoding ASCII
            $noopOut = & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\verify-harness.ps1') -Root $tmp 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or $noopOut -notmatch '\[FAIL\]\s+sql-gate') {
                Add-Result 'smoke' 'FAIL' 'verify-harness accepted a no-op sql-review-gate.ps1'
                $smokeBad++
            }
        }

        # Negative probe: replacing the scanner with "exit 0" used to pass the
        # runnability check and silently switch every red-line gate off.
        if ($smokeBad -eq 0) {
            Set-Content -LiteralPath (Join-Path $tmp 'scripts\red-line-scan.ps1') -Value 'exit 0' -Encoding ASCII
            $scanOut = & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\verify-harness.ps1') -Root $tmp 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or $scanOut -notmatch 'scanner looks hollow') {
                Add-Result 'smoke' 'FAIL' 'verify-harness accepted a no-op red-line-scan.ps1'
                $smokeBad++
            }
        }

        if ($smokeBad -eq 0) {
            & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tmp 'scripts\uninstall-harness.ps1') -Root $tmp | Out-Null
            if ($LASTEXITCODE -ne 0) { Add-Result 'smoke' 'FAIL' 'uninstall-harness.ps1 failed'; $smokeBad++ }
            foreach ($h in @('pre-commit', 'post-commit', 'pre-merge-commit')) {
                if (Test-Path -LiteralPath (Join-Path $tmp ('.git\hooks\' + $h))) {
                    Add-Result 'smoke' 'FAIL' "hook not removed: $h"
                    $smokeBad++
                }
            }
        }

        if ($smokeBad -eq 0) { Add-Result 'smoke' 'PASS' 'install -> stage 4 -> unfilled summary rejected -> SQL missing/hollow/no-op probes -> hollow scanner probe -> uninstall, in a temp copy' }
    } catch {
        Add-Result 'smoke' 'FAIL' $_.Exception.Message
        $smokeBad++
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
} else {
    Add-Result 'smoke' 'SKIP' 'behavioural smoke skipped by -Fast (run without -Fast before a release)'
}

# --------------------------------------------------------------------- report
$fail = 0
foreach ($r in $results) {
    $color = switch ($r.Status) {
        'PASS' { 'Green' }
        'SKIP' { 'Yellow' }
        default { 'Red' }
    }
    Write-Host ("[{0}] {1,-10} {2}" -f $r.Status, $r.Check, $r.Detail) -ForegroundColor $color
    if ($r.Status -eq 'FAIL') { $fail++ }
}

Write-Host ""
if ($fail -gt 0) {
    Write-Host "package gate: BLOCKED ($fail fail(s))" -ForegroundColor Red
    exit 1
}
Write-Host 'package gate: OPEN' -ForegroundColor Green
exit 0
