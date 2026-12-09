#!/usr/bin/env python3
"""sql-review-gate.py -- refuse commits that touch SQL without a sql_review note.

Mirrors scripts/sql-review-gate.ps1 for macOS / Linux hosts.

BINDING (the note does NOT have to travel with the commit)
  1) a summary.md inside this commit           <- most accurate
  2) HARNESS_TASK=<feature>                    <- explicit override
  3) .git/harness-current-task                 <- the attribution pointer
  4) the only summary.md under .harness/changes <- single-record projects
With several records and no explicit declaration the gate FAILs: picking a
random older review once let an unrelated summary pass a new hospital's SQL.
When recordsTracked=true (default), the selected summary must also be tracked
by git; an on-disk-only review is refused. Binding via the pointer or the
single-record rule prints a WARN so HARNESS_TASK can confirm it.

SCOPE: only source extensions that carry SQL are inspected; the gate script
itself and all .md files are skipped.
"""
import argparse
import json
import os
import re
import subprocess
import sys


def is_ignored(root, rel):
    """True only when git explicitly reports the path as ignored."""
    try:
        r = subprocess.run(['git', '-C', root, 'check-ignore', '-q', '--', rel],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return r.returncode == 0
    except Exception:
        return False


def records_tracked(root):
    p = os.path.join(root, 'scripts', 'harness-required.json')
    try:
        with open(p, 'r', encoding='utf-8') as fh:
            return bool(json.load(fh).get('recordsTracked', True))
    except Exception:
        return True


def summary_tracked(root, feature):
    if not feature:
        return False
    rel = '.harness/changes/%s/summary.md' % feature
    try:
        r = subprocess.run(['git', '-C', root, 'ls-files', '--error-unmatch', '--', rel],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return r.returncode == 0
    except Exception:
        return False

SQL_PATTERNS = [
    re.compile(r'\bselect\b.+?\bfrom\b', re.I),
    re.compile(r'\binsert\b.+?\binto\b', re.I),
    re.compile(r'\b(update|delete)\b.+?\b(where|set|from)\b', re.I),
]
HOT_PATTERNS = [
    (re.compile(r'\bselect\s+\*', re.I), 'select *'),
    (re.compile(r'\bnot\s+in\s*\(', re.I), 'not in'),
    (re.compile(r"like\s*'?\s*%", re.I), "like '%..."),
]
SQL_EXT = {'.java', '.sql', '.xml', '.kt', '.py', '.js', '.ts', '.vue', '.cs'}
PLACEHOLDER = '- sql_review: TODO(evaluate tables / estimated rows / access path)'


def read_staged_diff(path):
    files, added = [], []
    if not path or not os.path.isfile(path):
        return files, added
    cur = ''
    with open(path, 'r', encoding='utf-8', errors='replace') as f:
        for line in f:
            line = line.rstrip('\n').rstrip('\r')
            if line.startswith('+++ '):
                cur = line[4:].strip()
                if cur == '/dev/null':
                    cur = ''
                else:
                    cur = re.sub(r'^[ab]/', '', cur)
                    if cur not in files:
                        files.append(cur)
                continue
            if cur and line.startswith('+') and not line.startswith('+++'):
                added.append((cur, line[1:]))
    return files, added


def get_note(path):
    try:
        with open(path, 'r', encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        return None
    # Require "sql_review:" (or a full-width colon), not a prose mention like
    # "`sql_review` 由阶段 10 查". The old pattern matched boilerplate prose and
    # treated it as a valid review note.
    m = re.search(r'^[^\r\n]*?sql_review\s*`?\s*[:\uFF1A](?P<v>[^\r\n]*)', text, re.M)
    if not m:
        return None
    # Capture the value after the field colon directly; find() used to return
    # the first prose mention instead of the matched field.
    return m.group('v').strip().strip('`')


def add_placeholder(path):
    try:
        with open(path, 'r', encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        return False
    if re.search(r'^[^\r\n]*sql_review\s*`?\s*[:\uFF1A]', text, re.M):
        return False
    sep = '' if text.endswith('\n') else '\n'
    with open(path, 'w', encoding='utf-8', newline='') as f:
        f.write(text + sep + PLACEHOLDER + '\n')
    return True


def all_summaries(root):
    base = os.path.join(root, '.harness', 'changes')
    out = []
    if not os.path.isdir(base):
        return out
    for dirpath, _, files in os.walk(base):
        if os.path.basename(dirpath) == '_template':
            continue
        if 'summary.md' not in files:
            continue
        out.append(os.path.join(dirpath, 'summary.md'))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--root', default=os.getcwd())
    ap.add_argument('--diff-file', default='')
    args = ap.parse_args()
    root = os.path.abspath(args.root)

    files, added = read_staged_diff(args.diff_file)
    if not added:
        print('[SKIP] no added lines to inspect')
        return 0

    sql, hot = [], []
    for path, line in added:
        if os.path.splitext(path)[1].lower() not in SQL_EXT:
            continue
        if re.search(r'scripts/sql-review-gate\.', path, re.I):
            continue
        if not any(p.search(line) for p in SQL_PATTERNS):
            continue
        sql.append((path, line))
        for p, name in HOT_PATTERNS:
            if p.search(line) and name not in hot:
                hot.append(name)

    if not sql:
        print('[SKIP] no SQL detected in the staged source lines')
        return 0

    # An ignored record directory makes every summary (and its sql_review)
    # uncommittable; name the real cause before looking for one.
    if is_ignored(root, '.harness/changes/__probe__'):
        print('[FAIL] SQL changed, but .harness/changes is ignored by .gitignore.')
        print('       This gate needs a tracked .harness/changes directory; a summary written there cannot be committed.')
        print('       Remove the ignore pattern, then add the summary with its sql_review line.')
        return 1

    candidates, in_commit, source = [], set(), {}
    for f in files:
        m = re.match(r'^\.harness/changes/([^/]+)/summary\.md$', f, re.I)
        if not m or m.group(1) == '_template':
            continue
        p = os.path.join(root, f.replace('/', os.sep))
        if p not in candidates:
            candidates.append(p)
            in_commit.add(p)
            source[p] = 'commit'
    task = os.environ.get('HARNESS_TASK')
    if task:
        p = os.path.join(root, '.harness', 'changes', task, 'summary.md')
        if os.path.isfile(p) and p not in candidates:
            candidates.append(p)
            source[p] = 'harness-task'
    # Same attribution order the pre-commit hook uses for source changes
    # (HARNESS_TASK -> .git/harness-current-task -> the only record directory).
    # The old "newest summary on disk" fallback bound ANY recent review to this
    # commit: a new hospital's SQL passed with another hospital's note.
    if not candidates:
        try:
            ptr = subprocess.run(['git', '-C', root, 'rev-parse', '--git-path',
                                  'harness-current-task'],
                                 capture_output=True, text=True, timeout=10)
            if ptr.returncode == 0 and ptr.stdout.strip():
                ptr_path = ptr.stdout.strip().replace('\n', '')
                if not os.path.isabs(ptr_path):
                    ptr_path = os.path.join(root, ptr_path)
                if os.path.isfile(ptr_path):
                    with open(ptr_path, 'r', encoding='utf-8', errors='replace') as fh:
                        first = fh.readline().strip()
                    if first:
                        p = os.path.join(root, '.harness', 'changes', first, 'summary.md')
                        if os.path.isfile(p):
                            candidates.append(p)
                            source[p] = 'pointer'
        except Exception:
            pass
    if not candidates:
        found = all_summaries(root)
        # Only an UNAMBIGUOUS record tree may answer for this commit. Two or
        # more summaries without a pointer are a refusal, not a lookup.
        if len(found) == 1:
            candidates.append(found[0])
            source[found[0]] = 'single-record'

    valid = []
    for c in candidates:
        v = get_note(c)
        if v is None:
            continue
        if len(v) < 4 or re.match(r'(?i)^todo', v):
            continue
        valid.append((c, v))
    note, note_from = '', ''
    if valid:
        commit_valid = [(c, v) for c, v in valid if c in in_commit]
        pool = commit_valid if commit_valid else valid
        for c, v in pool:
            if len(v) > len(note):
                note, note_from = v, c

    print('[INFO] SQL lines in staged source: %d' % len(sql))
    for h in hot:
        print('[WARN] hot SQL pattern: %s (see .harness/rules/SQL review rules)' % h)
        print('       load the 14-sql-review skill and evaluate: tables / estimated rows / access path')

    if note:
        label = os.path.basename(os.path.dirname(note_from))
        where = 'in this commit' if note_from in in_commit else 'on disk, not in this commit'
        bound_by = source.get(note_from, 'unknown')
        tracked = summary_tracked(root, label)
        rt = records_tracked(root)
        if rt and not tracked:
            print('[FAIL] sql_review came from .harness/changes/%s/summary.md, which is not tracked by git.' % label)
            print('       Commit the summary first (or include it in this commit), then commit the SQL.')
            print('       If records are intentionally local, set recordsTracked=false and say why.')
            return 1
        if not rt and not tracked:
            print('[WARN] recordsTracked=false: binding to an on-disk, untracked sql_review')
        if bound_by in ('pointer', 'single-record'):
            print('[WARN] sql_review bound via %s; pass HARNESS_TASK=%s to confirm the binding.' % (bound_by, label))
        print('[PASS] sql_review (%s, %s; bound by %s): %s' % (label, where, bound_by, note))
        return 0

    if not candidates:
        # Distinguish "no record at all" from "records exist but none is bound":
        # the first needs a new summary, the second needs a declaration.
        found = all_summaries(root)
        if len(found) > 1:
            print('[FAIL] SQL changed, but multiple change records exist and none is bound to this commit.')
            print('       an older summary must never answer for new SQL (wrong-table reviews passed this way).')
            print('       fix it with one of:')
            print('         1) declare the task: HARNESS_TASK=<feature> (or write the feature into the commit message as Harness-Task: <feature>)')
            print('         2) run scripts/harness-start.ps1 -Feature <feature> first (it writes .git/harness-current-task)')
            print('         3) include the right summary.md in this commit')
            return 1
        print('[FAIL] SQL changed but no summary.md exists under .harness/changes/.')
        print('       create .harness/changes/<feature>/summary.md from the template, then fill:')
        print('       sql_review: <tables, estimated rows, access path / explain result>')
        return 1

    target = candidates[0]
    if add_placeholder(target):
        print('[INFO] appended a placeholder to %s' % target)
    print('[FAIL] sql_review is missing or still a TODO.')
    print('       edit %s:' % target)
    print('       sql_review: <tables, estimated rows, access path / explain result>')
    print('       load the 14-sql-review skill, evaluate with MCP (count / index / explain), then commit again.')
    return 1


if __name__ == '__main__':
    sys.exit(main())
