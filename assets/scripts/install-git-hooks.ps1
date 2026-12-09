<#
  install-git-hooks.ps1 -- install a git pre-commit gate that runs the red-line scan

  WHY THIS AND NOT ONLY .trae/hooks.json
    Tool-level hooks depend on that tool's schema (event names, match fields) and on
    you keeping the app open. A git pre-commit hook is tool-independent: it blocks the
    commit no matter whether the change came from TRAE, Claude Code, another IDE, or
    your own hands. That is what makes it a real gate.

    Recommended split:
      - git pre-commit hook  -> the reliable gate (this script)
      - .trae/hooks.json     -> fast feedback inside the editor

    The hook enforces four things at commit time: red-line scan, SQL review,
    summary field validity, and summary ORDER. An optional fifth check (task
    start) runs only when requireTaskStart is on and the commit lands a summary:
    the marker .git/harness-task-started must then exist and be current. The
    order check exists because
    "write the summary before coding" cannot be observed from file contents:
    git records commit order, not edit order. So a commit that ADDS a summary
    while also changing anything outside .harness/ is refused; the initial
    summary must land as its own commit first.

  ENCODING NOTE
    Pure ASCII on purpose (PS 5.1 reads .ps1 as ANSI without a BOM).
    The generated hook is a POSIX sh script with LF line endings, which is what
    Git for Windows expects.

  USAGE  (no pwsh here; execution policy blocks unsigned scripts)
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-git-hooks.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-git-hooks.ps1 -Root D:\proj
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Root = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'

$root = (Resolve-Path -LiteralPath $Root).Path

# Ask git for the EFFECTIVE hooks directory. In a linked worktree
# --absolute-git-dir points at .git/worktrees/<name>, whose hooks/ is never
# executed; the real one is the common <main>/.git/hooks. --git-path hooks
# answers with the directory git actually runs and honours core.hooksPath.
$repoDir = (& git -C $root rev-parse --absolute-git-dir 2>$null | Select-Object -First 1)
if (-not $repoDir -or -not (Test-Path -LiteralPath ([string]$repoDir).Trim())) {
    throw "Not a git repository at $root. Run 'git init' first, then re-run this script."
}
$hooksDir = (& git -C $root rev-parse --git-path hooks 2>$null | Select-Object -First 1)
if (-not $hooksDir) {
    throw "Cannot locate the hooks directory for $root. Check 'git rev-parse --git-path hooks'."
}
$hooksDir = ([string]$hooksDir).Trim()
if (-not [System.IO.Path]::IsPathRooted($hooksDir)) {
    $hooksDir = [System.IO.Path]::GetFullPath((Join-Path $root $hooksDir))
}
if (-not (Test-Path -LiteralPath $hooksDir)) {
    New-Item -ItemType Directory -Path $hooksDir -Force | Out-Null
}

# core.hooksPath is no longer a silent hole: the lookup above follows it, so the
# hooks land where git actually looks. State it plainly instead of warning.
$hooksOverride = (& git -C $root config --get core.hooksPath 2>$null | Select-Object -First 1)
if ($hooksOverride) {
    Write-Host "[INFO] core.hooksPath is set to '$hooksOverride'; installing into $hooksDir" -ForegroundColor DarkGray
}

$hookPath = Join-Path $hooksDir 'pre-commit'

# POSIX sh hook. LF only. Scans NEW CHANGES ONLY so that a legacy project with
# hundreds of historical violations still gets a usable gate.
$hookBody = @'
#!/bin/sh
# harness pre-commit gate: red-line scan of staged files only
# installed by scripts/install-git-hooks.ps1 -- edit that script, not this file
ROOT="$(git rev-parse --show-toplevel)"
GIT_DIR="$(git rev-parse --absolute-git-dir 2>/dev/null)"
if [ -z "$GIT_DIR" ]; then
  echo "[FAIL] cannot locate the git directory; commit refused." >&2
  exit 1
fi

if [ ! -f "$ROOT/scripts/red-line-scan.ps1" ] && [ ! -f "$ROOT/scripts/red-line-scan.py" ]; then
  echo "[FAIL] no red-line scanner in scripts/: the gate is misconfigured." >&2
  echo "       copy scripts/ into the project, then re-run install-git-hooks.ps1" >&2
  exit 1
fi

# fail-closed: --no-verify is the only explicit way past this gate, and it is
# counted as a bypass by scripts/metrics.ps1.
if command -v powershell >/dev/null 2>&1 && [ -f "$ROOT/scripts/red-line-scan.ps1" ]; then
  MODE=ps
elif command -v python3 >/dev/null 2>&1 && [ -f "$ROOT/scripts/red-line-scan.py" ]; then
  MODE=py3
elif command -v python >/dev/null 2>&1 && [ -f "$ROOT/scripts/red-line-scan.py" ]; then
  MODE=py
elif command -v pwsh >/dev/null 2>&1 && [ -f "$ROOT/scripts/red-line-scan.ps1" ]; then
  MODE=pwsh
else
  echo "[FAIL] neither PowerShell nor python found: cannot verify red lines, commit refused." >&2
  echo "       install python3, or bypass explicitly with: git commit --no-verify" >&2
  exit 1
fi

DIFF_FILE="$GIT_DIR/harness-diff.tmp"
if ! git -c core.quotepath=false diff --cached -U0 --diff-filter=ACMR --no-color > "$DIFF_FILE" 2>"$GIT_DIR/harness-diff.err"; then
  echo "[FAIL] cannot generate the staged diff; commit refused." >&2
  echo "       see $GIT_DIR/harness-diff.err" >&2
  exit 1
fi
FILES_N=$(git -c core.quotepath=false diff --cached --name-only --diff-filter=ACMR | wc -l | tr -d ' ')
HUNKS_N=$(grep -c '^@@' "$DIFF_FILE" 2>/dev/null || true)
# staged paths are reused by the summary field check below
CHANGED_FILES=$(git -c core.quotepath=false diff --cached --name-only --diff-filter=ACMR)

mkdir -p "$ROOT/.harness/metrics" 2>/dev/null

# ------------------------------------------------------------------
# Fail-closed checks that do NOT depend on the diff. They must run before
# the empty-diff early exit: a pure-deletion commit (git rm rule / gate /
# check-summary) produces no diff and used to skip every check below.
# ------------------------------------------------------------------
gate_fail() {
  printf '{"event":"scan","ts":"%s","blocked":1,"files":%s,"hunks":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$FILES_N" "$HUNKS_N" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
  echo "" >&2
  echo "harness gate blocked: $1" >&2
  echo "(--no-verify bypasses this gate; the bypass is counted by scripts/metrics.ps1.)" >&2
  rm -f "$DIFF_FILE"
  exit 1
}

# The hook executes the worktree copy of each gate. A local edit that is not
# staged must not be able to replace a real gate with a no-op. Untracked tools
# are allowed (the harness may not be committed yet); tracked tools must match
# the index. git diff --quiet handles CRLF/autocrlf correctly.
assert_tool_in_sync() {
  t="$1"
  if git cat-file -e ":$t" 2>/dev/null; then
    if ! git diff --quiet -- "$t"; then
      gate_fail "worktree copy of $t differs from the index; stage it or revert it"
    fi
  fi
}

# Task-start marker check (opt-in). scripts/harness-start.ps1 records "this task
# has a record and passed stage 1" in .git/harness-task-started; the check itself
# lives in check-task-start.ps1 so stage-gate, the hook and a manual run cannot
# drift. requireTaskStart stays false on upgraded projects (update-harness adds
# false) so an existing workflow is not interrupted until the team opts in.

# check-summary.ps1 is a required gate. A commit that deletes it from the
# tracked tree must fail even if a worktree copy is still lying around.
if git cat-file -e HEAD:scripts/check-summary.ps1 2>/dev/null && ! git cat-file -e :scripts/check-summary.ps1 2>/dev/null; then
  gate_fail 'scripts/check-summary.ps1 was deleted in this commit'
fi
if [ ! -f "$ROOT/scripts/check-summary.ps1" ]; then
  gate_fail 'scripts/check-summary.ps1 is missing'
fi

# check-task-start.ps1 is the opt-in task-start gate. A commit that deletes the
# tracked copy must fail; a project that never had it (legacy fixture, manual
# install) is not blocked, so the hook keeps working where the script is absent.
if git cat-file -e HEAD:scripts/check-task-start.ps1 2>/dev/null && ! git cat-file -e :scripts/check-task-start.ps1 2>/dev/null; then
  gate_fail 'scripts/check-task-start.ps1 was deleted in this commit'
fi

# The commit must leave at least one tracked scanner. Deleting one of two
# runtimes is allowed; deleting the last tracked one is not.
HAD_PS=0; HAD_PY=0; HAS_PS=0; HAS_PY=0
git cat-file -e HEAD:scripts/red-line-scan.ps1 2>/dev/null && HAD_PS=1
git cat-file -e HEAD:scripts/red-line-scan.py 2>/dev/null && HAD_PY=1
git cat-file -e :scripts/red-line-scan.ps1 2>/dev/null && HAS_PS=1
git cat-file -e :scripts/red-line-scan.py 2>/dev/null && HAS_PY=1
if { [ "$HAD_PS" = 1 ] || [ "$HAD_PY" = 1 ]; } && [ "$HAS_PS" = 0 ] && [ "$HAS_PY" = 0 ]; then
  gate_fail 'the commit removes the last tracked red-line scanner'
fi

# The rule table is the scanner's input; a local edit or deletion must not
# weaken the scan while the committed table still has the rule.
if git cat-file -e HEAD:scripts/red-line-rules.json 2>/dev/null && ! git cat-file -e :scripts/red-line-rules.json 2>/dev/null; then
  gate_fail 'scripts/red-line-rules.json was deleted in this commit'
fi
if [ ! -f "$ROOT/scripts/red-line-rules.json" ]; then
  gate_fail 'scripts/red-line-rules.json is missing'
fi

# All tracked gate tools must be byte-identical to the index. This is the
# worktree-vs-index trust boundary: without it, an unstaged empty script
# silently disables the red-line scan, the SQL gate or the summary check.
assert_tool_in_sync scripts/check-summary.ps1
assert_tool_in_sync scripts/check-task-start.ps1
assert_tool_in_sync scripts/red-line-rules.json
# The task-start flag and the SQL policy live in this config; a staged/unstaged
# disagreement must not be able to weaken either gate.
assert_tool_in_sync scripts/harness-required.json
assert_tool_in_sync scripts/red-line-scan.ps1
assert_tool_in_sync scripts/red-line-scan.py
assert_tool_in_sync scripts/sql-review-gate.ps1
assert_tool_in_sync scripts/sql-review-gate.py

# Task-start marker check (opt-in through scripts/harness-required.json
# requireTaskStart, default false). Only a commit that lands a change record is
# checked: harness-start creates that record, so the marker must exist before the
# summary is committed. Code commits rely on the summary-order and
# record-association checks below; harness-only / docs / L0 / merge commits are
# untouched. The flag is read from the index first, then HEAD, and passed to
# check-task-start as -Require: an unstaged edit to the worktree config cannot
# switch the gate off.
if [ -f "$ROOT/scripts/check-task-start.ps1" ]; then
  TASK_SUMMARIES=$(git -c core.quotepath=false diff --cached --name-only --no-renames --diff-filter=ACMR 2>/dev/null | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)
  if [ -n "$TASK_SUMMARIES" ]; then
    TASK_CFG=""
    if git cat-file -e :scripts/harness-required.json 2>/dev/null; then
      TASK_CFG=$(git show :scripts/harness-required.json 2>/dev/null)
    elif git cat-file -e HEAD:scripts/harness-required.json 2>/dev/null; then
      TASK_CFG=$(git show HEAD:scripts/harness-required.json 2>/dev/null)
    fi
    TASK_REQ=0
    case "$(printf '%s' "$TASK_CFG" | tr -d '[:space:]')" in
      *'"requireTaskStart":true'*) TASK_REQ=1 ;;
    esac
    TASK_PS=""
    if command -v powershell >/dev/null 2>&1; then TASK_PS=powershell
    elif command -v pwsh >/dev/null 2>&1; then TASK_PS=pwsh
    fi
    if [ -z "$TASK_PS" ] && [ "$TASK_REQ" = "1" ]; then
      gate_fail 'requireTaskStart is on but no PowerShell host can verify the task-start marker'
    fi
    for TASK_SUMMARY in $TASK_SUMMARIES; do
      TASK_FEATURE=$(printf '%s' "$TASK_SUMMARY" | sed -E 's#^\.harness/changes/([^/]+)/summary\.md$#\1#')
      TASK_START_STATUS=0
      if [ "$TASK_PS" = "powershell" ]; then
        powershell -NoProfile -ExecutionPolicy Bypass -File "$ROOT/scripts/check-task-start.ps1" -Root "$ROOT" -Require "$TASK_REQ" -Feature "$TASK_FEATURE"
        TASK_START_STATUS=$?
      elif [ "$TASK_PS" = "pwsh" ]; then
        pwsh -NoProfile -File "$ROOT/scripts/check-task-start.ps1" -Root "$ROOT" -Require "$TASK_REQ" -Feature "$TASK_FEATURE"
        TASK_START_STATUS=$?
      fi
      if [ "$TASK_START_STATUS" -ne 0 ]; then
        gate_fail 'run scripts/harness-start.ps1 before committing the summary (task-start marker missing or stale)'
      fi
    done
  fi
fi

# The rule table is the scanner's input, so a changed table must not ride along
# with source code: one `git add` could otherwise lower a rule and land the
# violation together, and the scan would read the weakened table and pass.
# Same-commit rule + code is blocked; the rule change goes in its own commit.
if git cat-file -e HEAD:scripts/red-line-rules.json 2>/dev/null && \
   ! git diff --cached --quiet HEAD -- scripts/red-line-rules.json 2>/dev/null; then
  RULE_WITH_CODE=$(git diff --cached --name-only --diff-filter=ACMR HEAD -- . 2>/dev/null | \
    grep -vE '^(scripts/|\.harness/|\.trae/|docs/)' | \
    grep -E '\.(java|kt|kts|scala|groovy|sql|xml|py|js|mjs|cjs|ts|tsx|jsx|vue|svelte|cs|go|rs|php|rb|swift|m|mm|dart|lua|c|h|cc|cpp|cxx|hpp|html|css|scss|less)$' | \
    head -n 1)
  if [ -n "$RULE_WITH_CODE" ]; then
    gate_fail "scripts/red-line-rules.json changes together with source code ($RULE_WITH_CODE); commit the rule change on its own, then commit the code"
  fi
fi

# Read sqlGate from the index first, then HEAD. Do NOT read the worktree for
# this key: an unstaged edit to false must not be able to switch the gate off.
# An untracked config is treated as legacy (rule presence decides the policy).
SQL_CFG=""
if git cat-file -e :scripts/harness-required.json 2>/dev/null; then
  SQL_CFG=$(git show :scripts/harness-required.json 2>/dev/null)
elif git cat-file -e HEAD:scripts/harness-required.json 2>/dev/null; then
  SQL_CFG=$(git show HEAD:scripts/harness-required.json 2>/dev/null)
fi
SQL_CFG_NORM=$(printf '%s' "$SQL_CFG" | tr -d '[:space:]')
SQL_POLICY=legacy
case "$SQL_CFG_NORM" in
  *'"sqlGate":true'*)  SQL_POLICY=on ;;
  *'"sqlGate":false'*) SQL_POLICY=off ;;
  *'"sqlGate"'*)       SQL_POLICY=on ;;   # unrecognized value: fail closed
esac

# Rule presence: index > HEAD > untracked worktree. If it is tracked in HEAD
# but absent from the index, this commit is deleting it -> treat as missing.
SQL_RULE=0
INDEX_RULE=$(git ls-files -- '.harness/rules/SQL*.md' 2>/dev/null | head -n 1)
HEAD_RULE=$(git ls-tree -r --name-only HEAD -- .harness/rules 2>/dev/null | grep -E 'SQL.*\.md' | head -n 1 || true)
if [ -n "$INDEX_RULE" ]; then
  SQL_RULE=1
elif [ -n "$HEAD_RULE" ]; then
  SQL_RULE=0
else
  for f in "$ROOT"/.harness/rules/SQL*.md; do
    if [ -e "$f" ]; then SQL_RULE=1; break; fi
  done
fi

# Gate presence: index or untracked worktree. A file tracked in HEAD but
# deleted in this commit does not count as available.
SQL_GATE_PS=0
SQL_GATE_PY=0
for p in scripts/sql-review-gate.ps1 scripts/sql-review-gate.py; do
  state=missing
  if git cat-file -e ":$p" 2>/dev/null; then state=index
  elif git cat-file -e "HEAD:$p" 2>/dev/null; then state=head
  elif [ -f "$ROOT/$p" ]; then state=worktree
  fi
  if [ "$state" = "index" ] || [ "$state" = "worktree" ]; then
    case "$p" in
      *.ps1) SQL_GATE_PS=1 ;;
      *.py)  SQL_GATE_PY=1 ;;
    esac
  fi
done

SQL_STATUS=0
SQL_RUN=0
if [ "$SQL_POLICY" = "off" ]; then
  if [ "$SQL_RULE" = "1" ] || [ "$SQL_GATE_PS" = "1" ] || [ "$SQL_GATE_PY" = "1" ]; then
    echo "[FAIL] sqlGate=false but SQL rule/gate artifacts are still present." >&2
    echo "       delete them, or set sqlGate=true." >&2
    SQL_STATUS=1
  fi
elif [ "$SQL_POLICY" = "on" ] && [ "$SQL_RULE" = "0" ]; then
  echo "[FAIL] sqlGate is enabled but .harness/rules/SQL*.md is missing." >&2
  echo "       restore the rule, or set sqlGate=false and remove the gate artifacts." >&2
  SQL_STATUS=1
elif [ "$SQL_RULE" = "1" ] && [ "$SQL_GATE_PS" = "0" ] && [ "$SQL_GATE_PY" = "0" ]; then
  echo "[FAIL] SQL rule present but no sql-review-gate (ps1/py) is tracked or present." >&2
  SQL_STATUS=1
elif [ "$SQL_RULE" = "0" ] && { [ "$SQL_GATE_PS" = "1" ] || [ "$SQL_GATE_PY" = "1" ]; }; then
  echo "[FAIL] sql-review-gate is present but .harness/rules/SQL*.md is missing." >&2
  echo "       restore the rule, or delete the leftover gate scripts." >&2
  SQL_STATUS=1
elif [ "$SQL_RULE" = "1" ]; then
  SQL_RUN=1
fi

if [ "$SQL_STATUS" -ne 0 ]; then
  gate_fail 'SQL gate configuration is inconsistent'
fi

# Summary ORDER guard. git cannot see when a file was created, only when it was
# committed. A commit that ADDS .harness/changes/<feature>/summary.md while also
# changing anything outside .harness/ is the shape of "code first, summary added
# afterwards"; it is refused so the initial summary must land as its own commit.
# Commits after that may freely mix summary updates and code.
# Merges, squash integrations and cherry-pick / revert / rebase replays carry
# history that already landed, so the same shape is expected there. The same
# body also runs as pre-merge-commit; git 2.54 no longer has MERGE_HEAD at that
# point, so the hook name is the reliable signal there.
# The marker LATE_SUMMARY is also checked by scripts/verify-harness.ps1 and
# scripts/stage-gate.ps1, which use it to detect a hook installed before this
# guard existed.
LATE_SUMMARY=0
# The staged new summaries are needed by the guard and by the replay check: a
# stale replay state file must not silence the gate for an unrelated commit.
NEW_SUMMARIES=$(git -c core.quotepath=false diff --cached --name-only --no-renames --diff-filter=A -- .harness/changes 2>/dev/null | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)

# True when the replayed ref itself adds every staged new summary. Without this,
# `git reset HEAD -- .` after a blocked replay leaves CHERRY_PICK_HEAD /
# MERGE_HEAD behind and exempts one unrelated commit from the order guard.
replay_adds_summaries() {
  [ -z "$NEW_SUMMARIES" ] && return 0
  added=$(git -c core.quotepath=false diff --name-only --no-renames --diff-filter=A HEAD "$1" -- .harness/changes 2>/dev/null | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)
  [ -z "$added" ] && return 1
  printf '%s\n' "$NEW_SUMMARIES" | while IFS= read -r p; do
    [ -z "$p" ] && continue
    printf '%s\n' "$added" | grep -Fxq -- "$p" || exit 1
  done
  return $?
}

REPLAY_CONTEXT=0
case "$0" in
  *pre-merge-commit) REPLAY_CONTEXT=1 ;;
esac
if [ -f "$GIT_DIR/MERGE_HEAD" ] && replay_adds_summaries "$(cat "$GIT_DIR/MERGE_HEAD" 2>/dev/null)"; then REPLAY_CONTEXT=1; fi
if [ -f "$GIT_DIR/CHERRY_PICK_HEAD" ] && replay_adds_summaries "$(cat "$GIT_DIR/CHERRY_PICK_HEAD" 2>/dev/null)"; then REPLAY_CONTEXT=1; fi
[ -f "$GIT_DIR/REVERT_HEAD" ] && REPLAY_CONTEXT=1
# SQUASH_MSG has no source commit to compare against, so a blocked squash that
# is followed by a path-level reset (git reset HEAD -- .) can still exempt one
# unrelated commit. The rule doc tells users to use reset --hard/--mixed or
# --abort after a blocked replay; MERGE_HEAD / CHERRY_PICK_HEAD do not have this
# gap because their summaries are checked against the replayed commit above.
[ -f "$GIT_DIR/SQUASH_MSG" ] && REPLAY_CONTEXT=1
[ -d "$GIT_DIR/rebase-merge" ] && REPLAY_CONTEXT=1
[ -d "$GIT_DIR/rebase-apply" ] && REPLAY_CONTEXT=1
# A stale marker left by a blocked commit must not silence the next audit.
rm -f "$GIT_DIR/harness-replay.tmp" 2>/dev/null
if [ "$REPLAY_CONTEXT" -eq 0 ]; then
  if [ -n "$NEW_SUMMARIES" ]; then
    # No --diff-filter: any index change outside .harness/ counts (add / modify /
    # delete / typechange), not just the four common states. --no-renames also
    # counts a move out of .harness/ as a change on the source side.
    OUTSIDE_CHANGES=$(git -c core.quotepath=false diff --cached --name-only --no-renames 2>/dev/null | grep -v '^\.harness/' || true)
    if [ -n "$OUTSIDE_CHANGES" ]; then
      echo "[FAIL] a new summary.md is committed together with changes outside .harness/:" >&2
      printf '%s\n' "$NEW_SUMMARIES" | while IFS= read -r p; do
        if [ -n "$p" ]; then echo "       new summary: $p" >&2; fi
      done
      echo "       commit order is the only evidence git has, so land the summary first:" >&2
      echo "         1) git add .harness/changes/<feature>/summary.md" >&2
      echo "         2) git commit -m 'docs(<feature>): initial summary'" >&2
      echo "         3) then stage and commit the code" >&2
      LATE_SUMMARY=1
    fi
  fi
fi

# Record association. "Write the summary first" only helps when a code commit
# can be traced back to a record. A source change is accepted when one of these
# holds: HEAD already has .harness/changes/<feature>/summary.md, this commit
# stages a summary, or it stages a _small.md row (L1).
#
# The feature name comes from HARNESS_TASK, then from .git/harness-current-task
# (written by check-summary.ps1 when a task starts), then from the record tree
# when exactly one change directory exists. The branch name is NOT used: a
# branch is only a label, and main/dev carry no task identity. A commit that
# cannot be attributed is recorded in gate.jsonl instead of vanishing.
# HARNESS_ALLOW_NO_RECORD=1 is the explicit exception for L0 / one-off imports.
ASSOC_MISS=0
SRC_EXT_RE='\.(java|kt|kts|scala|groovy|sql|xml|py|js|mjs|cjs|ts|tsx|jsx|vue|svelte|cs|go|rs|php|rb|swift|m|mm|dart|lua|c|h|cc|cpp|cxx|hpp|html|css|scss|less|json|yml|yaml|properties|toml|ini)$'
SRC_EXCL_RE='^(\.harness|\.trae|\.claude|scripts|docs|node_modules|dist|build|target)/'
SOURCE_CHANGES=$(git -c core.quotepath=false diff --cached --name-only --no-renames 2>/dev/null | grep -E "$SRC_EXT_RE" | grep -Ev "$SRC_EXCL_RE" || true)
if [ -n "$SOURCE_CHANGES" ] && [ "$REPLAY_CONTEXT" -eq 0 ] && [ "${HARNESS_ALLOW_NO_RECORD:-0}" != "1" ]; then
  if git cat-file -e HEAD:.harness/changes 2>/dev/null; then
    TASK_NAME="${HARNESS_TASK:-}"
    if [ -z "$TASK_NAME" ]; then
      PTR=$(git rev-parse --git-path harness-current-task 2>/dev/null | head -n 1)
      if [ -n "$PTR" ] && [ -f "$PTR" ]; then
        TASK_NAME=$(head -n 1 "$PTR" 2>/dev/null | tr -d '\r' | sed 's/[[:space:]]*$//')
      fi
    fi
    SLOT_N=0
    if [ -z "$TASK_NAME" ]; then
      SLOTS=$(git ls-tree -d --name-only HEAD:.harness/changes 2>/dev/null | grep -v '^_template$' || true)
      SLOT_N=$(printf '%s\n' "$SLOTS" | grep -c . || true)
      if [ "${SLOT_N:-0}" -eq 1 ]; then TASK_NAME=$(printf '%s\n' "$SLOTS" | head -n 1); fi
    fi
    if [ -n "$TASK_NAME" ]; then
      HAS_RECORD=0
      git cat-file -e "HEAD:.harness/changes/$TASK_NAME/summary.md" 2>/dev/null && HAS_RECORD=1
      STAGED_SUMMARY=$(git -c core.quotepath=false diff --cached --name-only --no-renames -- .harness/changes 2>/dev/null | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)
      [ -n "$STAGED_SUMMARY" ] && HAS_RECORD=1
      git -c core.quotepath=false diff --cached --name-only -- .harness/changes/_small.md 2>/dev/null | grep -q . && HAS_RECORD=1
      if [ "$HAS_RECORD" -eq 0 ]; then
        echo "[FAIL] source changes are not traceable to a change record (feature: $TASK_NAME):" >&2
        echo "       fix it with one of:" >&2
        echo "         1) L2/L3: copy .harness/changes/_template/summary.md, run check-summary -Stage initial, commit it first" >&2
        echo "         2) L1: append one row to .harness/changes/_small.md and include it in this commit" >&2
        echo "         3) declare the right feature: HARNESS_TASK=<name>; L0 / one-off: HARNESS_ALLOW_NO_RECORD=1" >&2
        ASSOC_MISS=1
      fi
    else
      # No pointer and more than one record: the gate cannot prove which record
      # this code belongs to. Passing silently is what hid the gap before, so
      # leave an event metrics.ps1 can count.
      printf '{"event":"assoc_skip","ts":"%s","reason":"no-pointer","records":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${SLOT_N:-0}" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
    fi
  else
    # HEAD has no .harness/changes. Two cases look identical here and must not:
    #   1) first adoption -- the harness is on disk but not committed yet: legal
    #   2) .harness is in .gitignore -- a record can never reach HEAD, so this
    #      gate would stay off forever while every commit still printed "passed"
    if [ -d "$ROOT/.harness" ]; then
      if git check-ignore -q -- .harness/changes 2>/dev/null; then
        echo "[WARN] .harness/changes is ignored by .gitignore: the change-record gate cannot see any record." >&2
        echo "       remove that ignore rule, or set recordsTracked=false to turn the gate off on purpose." >&2
        printf '{"event":"assoc_skip","ts":"%s","reason":"ignored"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
      else
        STAGED_REC=$(git -c core.quotepath=false diff --cached --name-only -- .harness/changes 2>/dev/null | grep -E '^\.harness/changes/([^/]+/summary\.md|_small\.md)$' | grep -v '^\.harness/changes/_template/' || true)
        if [ -z "$STAGED_REC" ]; then
          echo "[WARN] .harness/changes exists on disk but no record is in HEAD or this commit: the change-record gate is off." >&2
          echo "       commit the summary (or _small.md), or set recordsTracked=false to turn it off on purpose." >&2
        fi
        printf '{"event":"assoc_skip","ts":"%s","reason":"not-committed"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
      fi
    fi
  fi
fi

# L1 size claim. A row in _small.md says "this change is small": one file, at
# most 30 changed lines. Nothing used to verify the claim, so a 200-line change
# could label itself L1 and pass every gate. The size is only knowable after the
# code exists, so the check lives here, at commit time: it never slows the small
# path (one command, one row) and it catches the mislabelled one. Splitting one
# big task into many small commits still passes; the per-commit limit is the
# deliberate trade-off written down in the rules doc, section 1.1.
L1_OVERSIZE=0
if [ "$REPLAY_CONTEXT" -eq 0 ] && git -c core.quotepath=false diff --cached --name-only --no-renames -- .harness/changes/_small.md 2>/dev/null | grep -q .; then
  if [ -n "$SOURCE_CHANGES" ]; then
    L1_FILES=$(printf '%s\n' "$SOURCE_CHANGES" | grep -c . || true)
    L1_LINES=$(git -c core.quotepath=false diff --cached --numstat --no-renames 2>/dev/null | awk 'NF >= 3 { a=$1; d=$2; if (a=="-") a=0; if (d=="-") d=0; print a" "d" "$3 }' | while read -r a d p; do
      printf '%s\n' "$p" | grep -Eq "$SRC_EXT_RE" || continue
      printf '%s\n' "$p" | grep -Eq "$SRC_EXCL_RE" && continue
      echo $((a + d))
    done | awk '{ s += $1 } END { print s + 0 }')
    if [ "${L1_FILES:-0}" -gt 1 ] || [ "${L1_LINES:-0}" -gt 30 ]; then
      L1_OVERSIZE=1
      echo "[FAIL] this commit declares L1 (it stages .harness/changes/_small.md) but changes $L1_FILES source file(s) / $L1_LINES line(s). L1 means 1 file and <= 30 lines." >&2
      echo "       L2/L3: copy .harness/changes/_template/summary.md, fill the content sections, run check-summary -Stage initial, commit it on its own first." >&2
      echo "       if it really is one file and <= 30 lines, split the change into separate commits." >&2
    fi
  fi
fi

if [ ! -s "$DIFF_FILE" ]; then
  # Fail closed: an empty diff must not be able to hide an order violation
  if [ "$LATE_SUMMARY" -ne 0 ]; then
    gate_fail 'a new summary.md must be committed on its own'
  fi
  if [ "$ASSOC_MISS" -ne 0 ]; then
    gate_fail 'source changes need a change record'
  fi
  printf '{"event":"scan","ts":"%s","blocked":0,"files":%s,"hunks":0}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$FILES_N" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
  git write-tree > "$GIT_DIR/harness-gate-ok" 2>/dev/null
  if [ "$REPLAY_CONTEXT" -eq 1 ]; then git write-tree > "$GIT_DIR/harness-replay.tmp" 2>/dev/null; fi
  rm -f "$DIFF_FILE"
  exit 0
fi

if [ "$MODE" = "ps" ]; then
  powershell -NoProfile -ExecutionPolicy Bypass -File "$ROOT/scripts/red-line-scan.ps1" -Root "$ROOT" -DiffFile "$DIFF_FILE"
  STATUS=$?
elif [ "$MODE" = "pwsh" ]; then
  pwsh -NoProfile -File "$ROOT/scripts/red-line-scan.ps1" -Root "$ROOT" -DiffFile "$DIFF_FILE"
  STATUS=$?
elif [ "$MODE" = "py3" ]; then
  python3 "$ROOT/scripts/red-line-scan.py" --root "$ROOT" --diff-file "$DIFF_FILE"
  STATUS=$?
else
  python "$ROOT/scripts/red-line-scan.py" --root "$ROOT" --diff-file "$DIFF_FILE"
  STATUS=$?
fi

# SQL gate run. The policy/presence checks above decided SQL_RUN; only the
# actual enforcement is deferred until the added lines are known.
if [ "$SQL_RUN" = "1" ]; then
  # Pick the runtime independently of MODE: the red-line scanner may only have
  # PowerShell while the SQL gate ships a .py, and vice versa.
  if [ "$SQL_GATE_PS" = "1" ] && [ -f "$ROOT/scripts/sql-review-gate.ps1" ] && command -v powershell >/dev/null 2>&1; then
    powershell -NoProfile -ExecutionPolicy Bypass -File "$ROOT/scripts/sql-review-gate.ps1" -Root "$ROOT" -DiffFile "$DIFF_FILE"
    SQL_STATUS=$?
  elif [ "$SQL_GATE_PS" = "1" ] && [ -f "$ROOT/scripts/sql-review-gate.ps1" ] && command -v pwsh >/dev/null 2>&1; then
    pwsh -NoProfile -File "$ROOT/scripts/sql-review-gate.ps1" -Root "$ROOT" -DiffFile "$DIFF_FILE"
    SQL_STATUS=$?
  elif [ "$SQL_GATE_PY" = "1" ] && [ -f "$ROOT/scripts/sql-review-gate.py" ] && command -v python3 >/dev/null 2>&1; then
    python3 "$ROOT/scripts/sql-review-gate.py" --root "$ROOT" --diff-file "$DIFF_FILE"
    SQL_STATUS=$?
  elif [ "$SQL_GATE_PY" = "1" ] && [ -f "$ROOT/scripts/sql-review-gate.py" ] && command -v python >/dev/null 2>&1; then
    python "$ROOT/scripts/sql-review-gate.py" --root "$ROOT" --diff-file "$DIFF_FILE"
    SQL_STATUS=$?
  else
    echo "[FAIL] SQL gate is present but no runnable sql-review-gate (ps1/py) is available on this machine." >&2
    echo "       install PowerShell or python, or set sqlGate=false and remove the SQL artifacts." >&2
    SQL_STATUS=1
  fi
fi

# Summary field check: only summaries that are part of THIS commit are checked,
# so an old unfinished task never blocks an unrelated commit. The template is
# skipped on purpose (it ships placeholders). A missing check-summary.ps1 is a
# misconfiguration (FAIL); only a missing PowerShell host is a WARN, because the
# script is shipped and required but the runtime is a machine limitation.
#
# Stage=initial on purpose. The hook fires on every commit, including WIP ones;
# demanding lesson_id / sql_review at that point turns the gate into a nuisance
# and invites --no-verify (which pollutes the bypass rate). Close-out fields are
# enforced where closing actually happens: stage-gate stage 10 (-Stage final).
#
# The staged blob is read with `git show :path`, not the working tree: editing a
# good file after `git add` used to satisfy the gate while the bad version was
# what actually got committed.
SUMMARY_STATUS=0
SUMMARY_LIST=$(printf '%s\n' "$CHANGED_FILES" | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)
if [ -n "$SUMMARY_LIST" ]; then
  if [ ! -f "$ROOT/scripts/check-summary.ps1" ]; then
    echo "[FAIL] summary field check is misconfigured: scripts/check-summary.ps1 is missing." >&2
    SUMMARY_STATUS=1
  elif command -v powershell >/dev/null 2>&1; then
    SUMMARY_TMP="$GIT_DIR/harness-summary-check.tmp"
    while IFS= read -r s; do
      [ -z "$s" ] && continue
      if ! git show ":$s" > "$SUMMARY_TMP" 2>/dev/null; then
        echo "[FAIL] cannot read staged summary: $s" >&2
        SUMMARY_STATUS=1
        continue
      fi
      powershell -NoProfile -ExecutionPolicy Bypass -File "$ROOT/scripts/check-summary.ps1" -Root "$ROOT" -File "$SUMMARY_TMP" -Stage initial
      if [ $? -ne 0 ]; then SUMMARY_STATUS=1; fi
    done <<EOF
$SUMMARY_LIST
EOF
    rm -f "$SUMMARY_TMP"
  elif command -v pwsh >/dev/null 2>&1; then
    SUMMARY_TMP="$GIT_DIR/harness-summary-check.tmp"
    while IFS= read -r s; do
      [ -z "$s" ] && continue
      if ! git show ":$s" > "$SUMMARY_TMP" 2>/dev/null; then
        echo "[FAIL] cannot read staged summary: $s" >&2
        SUMMARY_STATUS=1
        continue
      fi
      pwsh -NoProfile -File "$ROOT/scripts/check-summary.ps1" -Root "$ROOT" -File "$SUMMARY_TMP" -Stage initial
      if [ $? -ne 0 ]; then SUMMARY_STATUS=1; fi
    done <<EOF
$SUMMARY_LIST
EOF
    rm -f "$SUMMARY_TMP"
  else
    echo "[WARN] summary field check skipped: no PowerShell host." >&2
  fi
fi
rm -f "$DIFF_FILE"

if [ $STATUS -ne 0 ] || [ $SQL_STATUS -ne 0 ] || [ $SUMMARY_STATUS -ne 0 ] || [ $LATE_SUMMARY -ne 0 ] || [ $ASSOC_MISS -ne 0 ] || [ "$L1_OVERSIZE" -ne 0 ]; then
  printf '{"event":"scan","ts":"%s","blocked":1,"files":%s,"hunks":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$FILES_N" "$HUNKS_N" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
  echo ""
  echo "harness gate blocked: fix red lines, complete the summary fields, add a sql_review note for SQL changes,"
  echo "commit the initial summary before the code, give the code a change record, or move an L1 row to a summary."
  echo "(--no-verify bypasses this gate; the bypass is counted by scripts/metrics.ps1.)"
  exit 1
fi

printf '{"event":"scan","ts":"%s","blocked":0,"files":%s,"hunks":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$FILES_N" "$HUNKS_N" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
git write-tree > "$GIT_DIR/harness-gate-ok" 2>/dev/null
# Tell post-commit this commit was a replay (squash / merge conclusion /
# cherry-pick). The tree hash binds the marker to this exact commit: a marker
# left behind by a blocked commit-msg hook must not exempt a later commit.
if [ "$REPLAY_CONTEXT" -eq 1 ]; then git write-tree > "$GIT_DIR/harness-replay.tmp" 2>/dev/null; fi
exit 0
'@ -replace "`r`n", "`n"

if (Test-Path -LiteralPath $hookPath) {
    $backup = "$hookPath.bak-harness"
    # -WhatIf must not write anything, including the backup. The backup is part
    # of the change, so it sits under the same ShouldProcess gate as the hook.
    if (-not (Test-Path -LiteralPath $backup) -and $PSCmdlet.ShouldProcess($backup, 'back up the existing pre-commit hook')) {
        Copy-Item -LiteralPath $hookPath -Destination $backup
        Write-Host "existing pre-commit backed up to $backup"
    }
}

if ($PSCmdlet.ShouldProcess($hookPath, 'write pre-commit hook')) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($hookPath, $hookBody, $utf8NoBom)
    # Git on Unix ignores a hook that is not executable; chmod does not exist on Windows.
    if (Get-Command chmod -ErrorAction SilentlyContinue) { & chmod +x $hookPath }
    Write-Host "installed: $hookPath" -ForegroundColor Green
}

# post-commit: records a commit event. metrics.ps1 compares commit events with
# scan events to compute the bypass rate (--no-verify leaves no scan event).
$postPath = Join-Path $hooksDir 'post-commit'
$postBody = @'
#!/bin/sh
# harness post-commit: records whether this commit was covered by the gate.
# pre-commit drops .git/harness-gate-ok on a passing scan; --no-verify leaves none.
ROOT="$(git rev-parse --show-toplevel)"
GIT_DIR="$(git rev-parse --absolute-git-dir 2>/dev/null)"
MARK="$GIT_DIR/harness-gate-ok"
SCANNED=0
if [ -f "$MARK" ]; then
  MT=$(cat "$MARK" 2>/dev/null)
  TREE=$(git rev-parse "HEAD^{tree}" 2>/dev/null)
  if [ -n "$MT" ] && [ "$MT" = "$TREE" ]; then SCANNED=1; fi
  rm -f "$MARK"
fi
mkdir -p "$ROOT/.harness/metrics" 2>/dev/null
printf '{"event":"commit","ts":"%s","hash":"%s","scanned":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(git rev-parse --short HEAD)" "$SCANNED" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null

# Audit the commit that just landed. pre-commit cannot detect `git commit
# --amend` (the code is already in HEAD), so the same order rule is re-checked
# against the final commit. Replays (merge / squash / cherry-pick / revert /
# rebase) are exempt: they carry history that already landed. SQUASH_MSG is
# already gone by now, so pre-commit drops harness-replay.tmp for that path.
# The violation is recorded, not reverted: the commit already exists.
REPLAY_CONTEXT=0
[ -f "$GIT_DIR/CHERRY_PICK_HEAD" ] && REPLAY_CONTEXT=1
[ -f "$GIT_DIR/REVERT_HEAD" ] && REPLAY_CONTEXT=1
[ -d "$GIT_DIR/rebase-merge" ] && REPLAY_CONTEXT=1
[ -d "$GIT_DIR/rebase-apply" ] && REPLAY_CONTEXT=1
if [ -f "$GIT_DIR/harness-replay.tmp" ]; then
  # The marker holds the index tree of that commit; only trust it for HEAD.
  REPLAY_TREE=$(cat "$GIT_DIR/harness-replay.tmp" 2>/dev/null)
  HEAD_TREE=$(git rev-parse "HEAD^{tree}" 2>/dev/null)
  if [ -n "$REPLAY_TREE" ] && [ "$REPLAY_TREE" = "$HEAD_TREE" ]; then REPLAY_CONTEXT=1; fi
  rm -f "$GIT_DIR/harness-replay.tmp"
fi
PARENTS=$(git rev-list --parents -n 1 HEAD 2>/dev/null | wc -w | tr -d ' ')
if [ "${PARENTS:-0}" -le 2 ] && [ "$REPLAY_CONTEXT" -eq 0 ]; then
  ADDED=$(git -c core.quotepath=false diff-tree --root --no-commit-id --no-renames --name-only -r --diff-filter=A HEAD -- .harness/changes 2>/dev/null | grep -E '^\.harness/changes/[^/]+/summary\.md$' | grep -v '^\.harness/changes/_template/' || true)
  if [ -n "$ADDED" ]; then
    TOUCHED=$(git -c core.quotepath=false diff-tree --root --no-commit-id --no-renames --name-only -r HEAD 2>/dev/null | grep -v '^\.harness/' || true)
    if [ -n "$TOUCHED" ]; then
      printf '{"event":"summary_order","ts":"%s","hash":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(git rev-parse --short HEAD)" >> "$ROOT/.harness/metrics/gate.jsonl" 2>/dev/null
      echo "[WARN] this commit adds a summary.md together with code outside .harness/." >&2
      echo "       pre-commit could not see it (usually --amend); record the deviation in the summary." >&2
    fi
  fi
fi
exit 0
'@ -replace "`r`n", "`n"

if (Test-Path -LiteralPath $postPath) {
    $postBackup = "$postPath.bak-harness"
    if (-not (Test-Path -LiteralPath $postBackup) -and $PSCmdlet.ShouldProcess($postBackup, 'back up the existing post-commit hook')) {
        Copy-Item -LiteralPath $postPath -Destination $postBackup
    }
}

if ($PSCmdlet.ShouldProcess($postPath, 'write post-commit hook')) {
    $utf8NoBom2 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($postPath, $postBody, $utf8NoBom2)
    if (Get-Command chmod -ErrorAction SilentlyContinue) { & chmod +x $postPath }
    Write-Host "installed: $postPath" -ForegroundColor Green
}

# merge commits bypass pre-commit entirely; git runs pre-merge-commit instead.
$mergePath = Join-Path $hooksDir 'pre-merge-commit'
# Same backup rule as pre-commit: a project may already run its own merge hook,
# and uninstall-harness.ps1 restores .bak-harness for every hook it removes.
if (Test-Path -LiteralPath $mergePath) {
    $mergeBackup = "$mergePath.bak-harness"
    if (-not (Test-Path -LiteralPath $mergeBackup) -and $PSCmdlet.ShouldProcess($mergeBackup, 'back up the existing pre-merge-commit hook')) {
        Copy-Item -LiteralPath $mergePath -Destination $mergeBackup
        Write-Host "existing pre-merge-commit backed up to $mergeBackup"
    }
}
if ($PSCmdlet.ShouldProcess($mergePath, 'write pre-merge-commit hook')) {
    $utf8NoBom3 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($mergePath, $hookBody, $utf8NoBom3)
    if (Get-Command chmod -ErrorAction SilentlyContinue) { & chmod +x $mergePath }
    Write-Host "installed: $mergePath" -ForegroundColor Green
}

Write-Host ""
Write-Host "verify it works:"
Write-Host "  1) introduce a violation on purpose, e.g. add a line containing 'throw new RuntimeException();' to a .java file"
Write-Host "  2) git add -A; git commit -m test   -> the commit must be blocked"
Write-Host "  3) remove the violation and commit again -> it must pass"
Write-Host ""
Write-Host "to remove the gate: run scripts\uninstall-harness.ps1, or delete the three hooks in $hooksDir"
Write-Host "(a .bak-harness copy of any pre-existing hook is restored by uninstall)"
