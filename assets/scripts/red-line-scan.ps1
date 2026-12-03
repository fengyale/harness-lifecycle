<#
  red-line-scan.ps1 -- deterministic red-line scanner (gate for hooks / CI / pre-commit)

  WHY THIS EXISTS
    Rule files, skills and reviewer agents are all "advisory" -- no matter how well
    written, they cannot stop a violating commit. This script is the other half:
    "if it does not pass, you do not get through".

  ENCODING NOTE (important on Windows PowerShell 5.1)
    This script is intentionally pure ASCII. PS 5.1 reads .ps1 files as ANSI unless
    they carry a UTF-8 BOM, so any Chinese text in a script would break parsing.
    All non-ASCII content (rule names, hints) lives in red-line-rules.json instead,
    which this script reads explicitly as UTF-8.

  USAGE  (this machine has Windows PowerShell 5.1 and no pwsh; the execution policy
          blocks unsigned scripts, so -ExecutionPolicy Bypass is REQUIRED)
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1 -Root D:\proj
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1 -Rules R1,R4
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1 -ListRules

  INCREMENTAL MODE (added lines only; this is what the git hook uses)
    powershell ... -File scripts\red-line-scan.ps1 -DiffFile .git\harness-diff.tmp
    git diff --cached -U0 --diff-filter=ACMR | powershell ... -File scripts\red-line-scan.ps1 -DiffFromStdin
    Only the added lines of the diff are scanned, so a legacy project with
    hundreds of historical violations still gets a usable gate ("block new only").

    The diff is validated before any line is judged:
      - a hunk that still carries context lines means the diff was not produced
        with -U0; the scanner FAILs and prints the correct command instead of
        reporting an existing line as if it were added;
      - the added line numbers are compared with the index blob; when they do not
        match, the diff came from the working tree while the scanner reads the
        index, so line numbers and content describe different files. The scanner
        FAILs and asks for --cached.

  WHOLE-FILE FILTER MODE (every line of the listed files is scanned)
    powershell ... -File scripts\red-line-scan.ps1 -Files a.java,b.kt
    powershell ... -File scripts\red-line-scan.ps1 -Files "src\a.java, src\b.java"
    git diff --cached --name-only --diff-filter=ACM | powershell ... -FilesFromStdin
    Under -File the comma list arrives as one string and is split here, so the
    comma form and a PowerShell array behave the same.
    Use this for a deliberate full review of a few files, not for routine
    incremental checks: historical violations in those files will be reported.
    An explicit list fails closed: missing paths are reported as [WARN] and the
    paths that do exist are still scanned, but a list that resolves to 0
    scannable files exits 1 -- "0 files scanned" is not a pass.

  EXIT CODE
    0 = clean (or a diff with no added line), 1 = violations found, a diff whose
    mode does not match the index, or an explicit file list that resolved to 0
    scannable files

  NOTE
    Dirs named .harness / .trae are excluded by default: the specification docs
    themselves contain counter-examples such as BigDecimal or RuntimeException.
#>
[CmdletBinding()]
param(
    [string]$Root = (Get-Location).Path,
    [string]$RulesFile,
    [string[]]$Files,
    [switch]$FilesFromStdin,
    [switch]$DiffFromStdin,
    [string]$DiffFile,
    [string[]]$Include = @('*.java', '*.kt', '*.cs', '*.ts', '*.tsx', '*.js', '*.vue', '*.xml', '*.sql'),
    [string[]]$ExcludeDir = @('.git', 'node_modules', 'target', 'dist', 'build', 'out', 'coverage', '.harness', '.trae', '.idea'),
    [string[]]$Rules,
    [switch]$ListRules,
    [switch]$Quiet,
    [switch]$NoExit
)

function Complete-Harness {
    param([int]$Code)
    if ($NoExit) { throw ('__HARNESS_EXIT__' + $Code) }
    exit $Code
}

$ErrorActionPreference = 'Stop'

# ---- locate the rule table -------------------------------------------------
if (-not $RulesFile) {
    $RulesFile = Join-Path $PSScriptRoot 'red-line-rules.json'
}
if (-not (Test-Path -LiteralPath $RulesFile)) {
    throw "Rule file not found: $RulesFile"
}

$raw = Get-Content -LiteralPath $RulesFile -Raw -Encoding UTF8
$config = $raw | ConvertFrom-Json

# IMPORTANT: PowerShell variable names are case-insensitive, so do NOT name this
# $rules -- that would silently overwrite the -Rules parameter.
$ruleSet = @($config.rules)

if (-not $ruleSet -or $ruleSet.Count -eq 0) { throw "No rules defined in $RulesFile" }

if ($ListRules) {
    $ruleSet | Select-Object id, name, include, hint | Format-Table -AutoSize -Wrap
    Complete-Harness 0
}

if ($Rules) {
    # "-File script.ps1 -Rules R1,R4" binds as one string, so split it here
    $Rules = @($Rules | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    $ruleSet = @($ruleSet | Where-Object { $Rules -contains $_.id })
    if ($ruleSet.Count -eq 0) { throw "No rule matched: $($Rules -join ', ')" }
}

$rootPath = (Resolve-Path -LiteralPath $Root).Path

# Capture git through .NET, never through the PowerShell pipeline. The pipeline
# decodes native stdout with [Console]::OutputEncoding, which is GBK on a zh-CN
# host when an IDE (not a UTF-8 terminal) starts the pre-commit hook. Chinese
# text then turns to mojibake, so a rule that depends on a Chinese keyword (for
# example R1's amount words) silently stops matching and the gate lets the
# commit through. StandardOutputEncoding pins the decode to UTF-8, which is what
# git writes to a blob.
$gitExe = (Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $gitExe) { $gitExe = 'git' }

# ---- helpers --------------------------------------------------------------
function Get-RelPath {
    param([string]$Full)
    if ($Full.StartsWith($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Full.Substring($rootPath.Length).TrimStart('\', '/')
    }
    return $Full
}

function Test-Selected {
    param([System.IO.FileInfo]$File)
    $name = $File.Name
    $extOk = $false
    foreach ($p in $Include) { if ($name -like $p) { $extOk = $true; break } }
    if (-not $extOk) { return $false }

    $rel = Get-RelPath $File.FullName
    $parts = $rel -split '[\\/]'
    foreach ($d in $parts) { if ($ExcludeDir -contains $d) { return $false } }
    # .NET writes generated sources into bin/ and obj/. Those .cs files were not
    # written by the project, so a *.cs rule would flag generated code. Other
    # languages keep their existing bin/obj behaviour.
    if ($File.Extension.ToLower() -eq '.cs' -and ($parts | Where-Object { $_ -eq 'bin' -or $_ -eq 'obj' })) { return $false }
    return $true
}

# ---- collect files --------------------------------------------------------
function Read-StdinUtf8 {
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding($false)))
    return $reader.ReadToEnd()
}

# Parse a git diff into path -> set(new line numbers), path -> line text, and a
# context-line counter. ONLY a body line that starts with "+" is an added line:
# the old parser trusted the @@ header range, so a normal (non -U0) diff made it
# judge context lines as added and report an existing violation on the wrong
# line. The header is now used only to seed the new-side counter.
function Get-AddedLines {
    param([string]$DiffText)
    $map = @{}
    $text = @{}
    $cur = $null
    $newLine = 0
    $contextLines = 0
    $inHunk = $false
    foreach ($rawLine in ($DiffText -split "`n")) {
        $line = $rawLine.TrimEnd([char]13)
        if ($line -match '^diff --git ') { $cur = $null; $inHunk = $false; continue }
        if ($line -match '^\+\+\+ "b/(.+)"') {
            $cur = $matches[1].Trim()
            $map[$cur] = New-Object System.Collections.Generic.HashSet[int]
            $text[$cur] = @{}
            $inHunk = $false
            continue
        }
        if ($line -match '^\+\+\+ b/(.+)') {
            $cur = $matches[1].Trim()
            $map[$cur] = New-Object System.Collections.Generic.HashSet[int]
            $text[$cur] = @{}
            $inHunk = $false
            continue
        }
        if ($line -match '^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@') {
            if (-not $cur) { continue }
            $newLine = [int]$matches[1]
            $inHunk = $true
            continue
        }
        if (-not $inHunk -or -not $cur) { continue }
        if ($line.StartsWith('+')) {
            [void]$map[$cur].Add($newLine)
            $text[$cur][$newLine] = $line.Substring(1)
            $newLine++
        } elseif ($line.StartsWith('-')) {
            # old side only; the new-side line counter does not move
        } elseif ($line.StartsWith(' ')) {
            $contextLines++
            $newLine++
        }
    }
    return [pscustomobject]@{ Added = $map; Text = $text; ContextLines = $contextLines }
}

# In diff mode read the INDEX blob: hooks diff the index, so the working tree may
# already differ (git add -p). Line numbers must match the index or they mislead.
function Get-IndexText {
    param([string]$Rel)
    $gitRel = $Rel -replace '\\', '/'
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $gitExe
        $psi.Arguments = '-C "' + $rootPath + '" show ":' + $gitRel + '"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        # Close stdin: outside a repo `git show :path` can fall into an
        # interactive/no-index path and block on an inherited pipe.
        $psi.RedirectStandardInput = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { }
        $blob = $proc.StandardOutput.ReadToEnd()
        $null = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()
        if ($proc.ExitCode -eq 0) { return $blob }
    } catch {
        # git missing or not startable: caller falls back to the working tree
    }
    return $null
}

# A worktree diff (git diff) has the same shape as a staged diff (git diff
# --cached), but its line numbers describe the working tree while Get-IndexText
# reads the index. Comparing every added line with the index blob at the same
# number catches that mix-up before it is reported as a violation. Returns $null
# when consistent, otherwise a human-readable reason.
function Test-DiffMatchesIndex {
    param($Parsed)
    foreach ($rel in @($Parsed.Added.Keys)) {
        $blob = Get-IndexText $rel
        if ($null -eq $blob) { continue }  # deleted / renamed / intent-to-add
        $blobLines = @($blob -split "`n")
        foreach ($n in @($Parsed.Added[$rel])) {
            $actual = ''
            if ($n -ge 1 -and $n -le $blobLines.Count) { $actual = $blobLines[$n - 1].TrimEnd([char]13) }
            $expected = [string]$Parsed.Text[$rel][$n]
            if ($actual -ne $expected) {
                return ('diff line ' + $n + ' of ' + $rel + ' does not match the index blob')
            }
        }
    }
    return $null
}

function Get-ScanText {
    param([string]$Rel, [string]$Full)
    if ($useIndex) {
        $blob = Get-IndexText $Rel
        if ($null -ne $blob) { return $blob }
        # git missing or the path cannot be read from the index: fall back below
    }
    return [System.IO.File]::ReadAllText($Full)
}

$addedLines = $null
$useIndex = $false
$scanMode = 'whole-file'
$scannedAdded = 0
$rerunCommand = 'powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1 -Root . -Files <comma list>'
$addedLineLabel = 'n/a (whole-file mode)'

if ($DiffFromStdin -or $DiffFile) {
    $diffText = if ($DiffFile) {
        [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $DiffFile).Path, [System.Text.Encoding]::UTF8)
    } else {
        Read-StdinUtf8
    }
    $parsed = Get-AddedLines $diffText
    $addedLines = $parsed.Added
    $useIndex = $true
    $scanMode = 'diff:index'
    $rerunCommand = 'git diff --cached -U0 --diff-filter=ACMR --no-color | powershell -NoProfile -ExecutionPolicy Bypass -File scripts\red-line-scan.ps1 -Root . -DiffFromStdin'
    foreach ($set in @($addedLines.Values)) { $scannedAdded += $set.Count }
    $addedLineLabel = [string]$scannedAdded + ' (only added lines are judged)'

    $modeError = $null
    if ($parsed.ContextLines -gt 0) {
        $modeError = 'the diff still carries context lines (it was not produced with -U0)'
    } else {
        $modeError = Test-DiffMatchesIndex $parsed
    }
    if ($modeError) {
        Write-Host ('[FAIL] red-line scan: wrong diff mode -- ' + $modeError) -ForegroundColor Red
        Write-Host '  scan mode   : diff:index'
        Write-Host ('  added lines : ' + $scannedAdded + ' parsed, 0 scanned')
        Write-Host ('  rerun       : ' + $rerunCommand)
        Write-Host '  note        : -U0 removes context lines; --cached makes line numbers and content come from the same side.'
        Complete-Harness 1
    }

    if ($addedLines.Count -eq 0) {
        if (-not $Quiet) { Write-Host "[OK] red-line scan passed: no added line in diff" -ForegroundColor Green }
        Complete-Harness 0
    }
    $Files = @($addedLines.Keys)
}

if ($FilesFromStdin) {
    $stdin = Read-StdinUtf8
    $Files = @($stdin -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}

# "-File script.ps1 -Files a.java,b.java" binds the list as ONE string (the
# shell does not split commas), so normalize every element here: commas,
# whitespace, surrounding single/double quotes. Both the comma form and a
# PowerShell array then behave the same. Diff mode already produced exact
# paths from the diff, so it is left untouched.
if (-not $useIndex) {
    $Files = @($Files | ForEach-Object {
        foreach ($piece in ($_ -split ',')) {
            $v = $piece.Trim().Trim([char]0x27, [char]0x22)
            if ($v -ne '') { $v }
        }
    })
}

# Explicit enumeration = the caller named the files (-Files, even as an empty
# string, or -FilesFromStdin). Diff mode is excluded on purpose: its file set
# comes from the staged diff, and a docs-only commit legitimately scans 0
# source files. An explicit list that resolves to nothing, however, must not
# degrade into a full scan or a green "0 files scanned".
$explicitList = $PSBoundParameters.ContainsKey('Files') -or $FilesFromStdin

$allFiles = @()
$missingPaths = New-Object System.Collections.Generic.List[string]

if ($explicitList -or $Files.Count -gt 0) {
    # Whole-file filter. Missing paths are skipped so a commit can still carry
    # deletions and renames, but they are reported (explicit mode) instead of
    # silently shrinking the scan surface.
    foreach ($f in @($Files)) {
        $p = $f
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $rootPath $p }
        if (-not (Test-Path -LiteralPath $p)) { if ($explicitList) { $missingPaths.Add($f) }; continue }
        $item = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
        if (-not $item -or $item.PSIsContainer) { if ($explicitList) { $missingPaths.Add($f) }; continue }
        # Keep the caller's relative path: in diff mode those keys are what the
        # added-line map uses. Recomputing them with Substring breaks when the
        # root is an 8.3 short name (CI: C:\Users\RUNNER~1\...) while Get-Item
        # returns the long path, so every line looked unadded and the gate
        # silently passed.
        $relGiven = if ([System.IO.Path]::IsPathRooted([string]$f)) {
            Get-RelPath $item.FullName
        } else {
            (([string]$f) -replace '\\', '/') -replace '^\./', ''
        }
        if (Test-Selected $item) { $allFiles += [pscustomobject]@{ Item = $item; Rel = $relGiven } }
    }
} else {
    $allFiles = @(Get-ChildItem -LiteralPath $rootPath -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { Test-Selected $_ } |
        ForEach-Object { [pscustomobject]@{ Item = $_; Rel = (Get-RelPath $_.FullName) } })
}

if ($explicitList -and $missingPaths.Count -gt 0 -and -not $Quiet) {
    Write-Host ("[WARN] red-line scan skipped " + $missingPaths.Count + " missing path(s): " + ($missingPaths -join ', ')) -ForegroundColor Yellow
}

if ($explicitList -and $allFiles.Count -eq 0) {
    Write-Host "[FAIL] red-line scan: 0 files scanned from the explicit file list; a list that scans nothing is not a pass" -ForegroundColor Red
    Complete-Harness 1
}

# ---- scan -----------------------------------------------------------------
$violations = New-Object System.Collections.Generic.List[object]

function Add-Violation {
    param($Rule, [string]$Path, [int]$Line, [string]$Snippet)
    if ($Snippet.Length -gt 120) { $Snippet = $Snippet.Substring(0, 120) + '...' }
    $violations.Add([pscustomobject]@{
        Rule    = $Rule.id
        Name    = $Rule.name
        Path    = $Path
        Line    = $Line
        Snippet = $Snippet
        Hint    = $Rule.hint
    })
}

foreach ($entry in $allFiles) {
    $file = $entry.Item
    $rel = $entry.Rel

    # diff mode: only files touched by this change, and only their added lines
    $addedForFile = $null
    if ($addedLines) {
        $key = $rel -replace '\\', '/'
        if ($addedLines.ContainsKey($key)) { $addedForFile = $addedLines[$key] }
        if (-not $addedForFile) { continue }
    }

    $applicable = @()
    foreach ($rule in $ruleSet) {
        $ok = $false
        if (-not $rule.include -or $rule.include.Count -eq 0) { $ok = $true }
        else {
            foreach ($p in $rule.include) { if ($file.Name -like $p) { $ok = $true; break } }
        }
        # optional path filter: narrow a rule such as "no ${} in SQL" to mapper XML only
        if ($ok -and $rule.includePath) {
            $pathOk = $false
            $relSlash = $rel -replace '\\', '/'
            foreach ($p in $rule.includePath) { if ($relSlash -like $p) { $pathOk = $true; break } }
            if (-not $pathOk) { $ok = $false }
        }
        if ($ok) { $applicable += $rule }
    }
    if ($applicable.Count -eq 0) { continue }

    $lineRules  = @($applicable | Where-Object { -not $_.multiline })
    $multiRules = @($applicable | Where-Object { $_.multiline })

    $scanText = $null
    if ($lineRules.Count -gt 0 -or $multiRules.Count -gt 0) {
        $scanText = Get-ScanText $rel $file.FullName
    }

    if ($lineRules.Count -gt 0) {
        $lineNo = 0
        foreach ($line in ($scanText -split "`n")) {
            $lineNo++
            $line = $line.TrimEnd("`r")
            if ($addedForFile -and -not $addedForFile.Contains($lineNo)) { continue }
            foreach ($rule in $lineRules) {
                if ($line -notmatch $rule.pattern) { continue }
                if ($rule.requireAlso -and ($line -notmatch $rule.requireAlso)) { continue }
                Add-Violation $rule $rel $lineNo $line.Trim()
            }
        }
    }

    if ($multiRules.Count -gt 0) {
        $text = $scanText
        foreach ($rule in $multiRules) {
            foreach ($m in [regex]::Matches($text, $rule.pattern)) {
                if ($rule.requireAlso -and ($m.Value -notmatch $rule.requireAlso)) { continue }
                $startLine = ($text.Substring(0, $m.Index) -split "`n").Count
                if ($addedForFile) {
                    $span = ($m.Value -split "`n").Count
                    $touched = $false
                    for ($i = 0; $i -lt $span; $i++) { if ($addedForFile.Contains($startLine + $i)) { $touched = $true; break } }
                    if (-not $touched) { continue }
                }
                Add-Violation $rule $rel $startLine (($m.Value -replace '\s+', ' ').Trim())
            }
        }
    }
}

# ---- output ---------------------------------------------------------------
if ($violations.Count -eq 0) {
    if (-not $Quiet) {
        Write-Host "[OK] red-line scan passed: 0 violation ($($allFiles.Count) files scanned)" -ForegroundColor Green
    }
    Complete-Harness 0
}

Write-Host "[FAIL] red-line scan found $($violations.Count) violation(s):" -ForegroundColor Red
Write-Host ""

foreach ($group in ($violations | Group-Object Rule)) {
    $first = $group.Group[0]
    Write-Host "[$($first.Rule)] $($first.Name)  -- $($group.Count) hit(s)" -ForegroundColor Yellow
    Write-Host "     hint: $($first.Hint)"
    foreach ($v in $group.Group) {
        Write-Host "     $($v.Path):$($v.Line)"
        if (-not $Quiet) { Write-Host "         $($v.Snippet)" -ForegroundColor DarkGray }
    }
    Write-Host ""
}

# The three lines below are the task book: which mode judged the change, how
# many added lines were actually scanned, and the exact command to re-run. A
# violation on a file this task does not own is usually a staged change from
# another session -- confirm before editing it.
Write-Host ('scan mode   : ' + $scanMode)
Write-Host ('added lines : ' + $addedLineLabel)
Write-Host ('rerun       : ' + $rerunCommand)
Write-Host 'note: if a listed file is not part of this task, confirm its staged content with other sessions on this repository before committing.'
Write-Host "Red lines are zero-tolerance: STOP -> FIX -> re-verify from the affected stage." -ForegroundColor Red
Write-Host "(See AGENTS.md 'red lines' and the encoding spec's 'red line summary'.)"
Complete-Harness 1
