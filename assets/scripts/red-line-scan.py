#!/usr/bin/env python3
# -*- coding: ascii -*-
"""
red-line-scan.py -- cross-platform twin of red-line-scan.ps1

WHY BOTH
    PowerShell 5.1 is preinstalled on Windows and is the fastest path there.
    macOS / Linux agents usually have python3 and no PowerShell, so the same
    rules must be enforceable there too. This file mirrors the .ps1 CLI and
    exit codes; keep the two in sync when you change matching behaviour.

USAGE
    python3 scripts/red-line-scan.py --root .
    python3 scripts/red-line-scan.py --root . --rules R1,R4
    python3 scripts/red-line-scan.py --root . --files a.java b.kt
    git diff --cached --name-only --diff-filter=ACM | python3 scripts/red-line-scan.py --files-from-stdin
    git diff --cached -U0 --diff-filter=ACMR | python3 scripts/red-line-scan.py --diff-from-stdin

DIFF MODE GUARDS
    Only a hunk body line starting with "+" is an added line; a leading space is
    context. A diff that still carries context lines was not produced with -U0 and
    is rejected, because the old header-range parser treated context as added and
    reported existing violations at the wrong line. The added lines are also
    compared with the index blob: a worktree diff has worktree line numbers while
    this scanner reads the index, so a mismatch is rejected with the --cached
    command instead of being reported as a violation.

EXIT CODE
    0 = clean (or a diff with no added line), 1 = violations found, a diff whose
    mode does not match the index, or an explicit file list that resolved to 0
    scannable files

ASCII only: console encodings differ per OS; rule text comes from the JSON.
"""

import argparse
import fnmatch
import json
import os
import re
import subprocess
import sys

try:
    sys.stdout.reconfigure(errors="replace")
except Exception:
    pass

DEFAULT_INCLUDE = ["*.java", "*.kt", "*.cs", "*.ts", "*.tsx", "*.js", "*.vue", "*.xml", "*.sql"]
DEFAULT_EXCLUDE_DIR = [".git", "node_modules", "target", "dist", "build", "out",
                       "coverage", ".harness", ".trae", ".idea"]


def norm(path):
    return path.replace("/", os.sep).replace("\\", os.sep)


def rel_path(root, full):
    full = os.path.abspath(full)
    root = os.path.abspath(root)
    if full.lower().startswith(root.lower()):
        return full[len(root):].lstrip("/\\")
    return full


def match_any(name, patterns):
    low = name.lower()
    return any(fnmatch.fnmatch(low, p.lower()) for p in patterns)


def excluded(rel, exclude_dirs):
    parts = re.split(r"[\\/]", rel)
    return any(p in exclude_dirs for p in parts)


def generated_cs(rel):
    # .NET emits .cs files into bin/ and obj/; they are not project source.
    # Only .cs is affected so other languages keep scanning those directories.
    if not rel.lower().endswith(".cs"):
        return False
    parts = re.split(r"[\\/]", rel)
    return any(p.lower() in ("bin", "obj") for p in parts)


def collect(root, include, exclude_dirs, files):
    if files:
        picked = []
        for f in files:
            p = f if os.path.isabs(f) else os.path.join(root, f)
            if not os.path.exists(p) or os.path.isdir(p):
                continue
            rel = rel_path(root, p)
            if not match_any(os.path.basename(p), include):
                continue
            if excluded(rel, exclude_dirs) or generated_cs(rel):
                continue
            picked.append((p, rel))
        return picked

    picked = []
    for base, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if d not in exclude_dirs]
        for n in names:
            p = os.path.join(base, n)
            rel = rel_path(root, p)
            if not match_any(n, include):
                continue
            if excluded(rel, exclude_dirs) or generated_cs(rel):
                continue
            picked.append((p, rel))
    return picked


def read_text(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    if raw.startswith(b"\xff\xfe"):
        return raw[2:].decode("utf-16-le", errors="replace")
    if raw.startswith(b"\xfe\xff"):
        return raw[2:].decode("utf-16-be", errors="replace")
    return raw.decode("utf-8-sig", errors="replace")


def parse_added_lines(diff_text):
    """Return (added, added_text, context_lines).

    Only hunk body lines that start with "+" are added. The @@ header only seeds
    the new-side counter; trusting its range is what made a non -U0 diff judge
    context lines as added.
    """
    added = {}
    added_text = {}
    context_lines = 0
    cur = None
    new_line = 0
    in_hunk = False
    for raw in diff_text.split("\n"):
        line = raw.rstrip("\r")
        if line.startswith("diff --git "):
            cur = None
            in_hunk = False
            continue
        m = re.match(r'^\+\+\+ "b/(.+)"', line) or re.match(r"^\+\+\+ b/(.+)", line)
        if m:
            cur = m.group(1).strip()
            added.setdefault(cur, set())
            added_text.setdefault(cur, {})
            in_hunk = False
            continue
        m = re.match(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@", line)
        if m:
            if not cur:
                continue
            new_line = int(m.group(1))
            in_hunk = True
            continue
        if not in_hunk or not cur:
            continue
        if line.startswith("+"):
            added[cur].add(new_line)
            added_text[cur][new_line] = line[1:]
            new_line += 1
        elif line.startswith("-"):
            # old side only; the new-side counter does not move
            pass
        elif line.startswith(" "):
            context_lines += 1
            new_line += 1
    return added, added_text, context_lines


def index_text(root, rel):
    """Read the index blob; None means the path has no index side."""
    try:
        out = subprocess.run(["git", "-C", root, "show", ":" + rel.replace(os.sep, "/")],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             stdin=subprocess.DEVNULL)
        if out.returncode == 0:
            return out.stdout.decode("utf-8", "replace")
    except Exception:
        pass
    return None


def test_diff_matches_index(root, added, added_text):
    """Return None when every added line matches the index blob, else a reason."""
    for rel, nums in added.items():
        blob = index_text(root, rel)
        if blob is None:
            continue  # deleted / renamed / intent-to-add
        blob_lines = blob.split("\n")
        for n in nums:
            actual = ""
            if 1 <= n <= len(blob_lines):
                actual = blob_lines[n - 1].rstrip("\r")
            if actual != added_text[rel].get(n, ""):
                return "diff line %d of %s does not match the index blob" % (n, rel)
    return None


def read_scan_text(root, rel, path, use_index):
    if use_index:
        blob = index_text(root, rel)
        if blob is not None:
            return blob
    return read_text(path)


def scan_file(path, rel, rules, added=None, text=None):
    hits = []
    if text is None:
        text = read_text(path)
    for rule in rules:
        pattern = rule.get("pattern")
        if not pattern:
            continue
        if rule.get("multiline"):
            # PowerShell [regex]::Matches is case-sensitive: mirror that here.
            for m in re.finditer(pattern, text):
                if rule.get("requireAlso") and not re.search(rule["requireAlso"], m.group(0)):
                    continue
                start = text.count("\n", 0, m.start()) + 1
                if added is not None:
                    span = m.group(0).count("\n") + 1
                    if not any((start + k) in added for k in range(span)):
                        continue
                snippet = re.sub(r"\s+", " ", m.group(0)).strip()
                hits.append((rule, rel, start, snippet))
        else:
            # PowerShell -match is case-insensitive: mirror that here.
            flags = re.IGNORECASE
            for i, line in enumerate(text.split("\n"), 1):
                line = line.rstrip("\r")
                if added is not None and i not in added:
                    continue
                if not re.search(pattern, line, flags):
                    continue
                if rule.get("requireAlso") and not re.search(rule["requireAlso"], line, re.IGNORECASE):
                    continue
                hits.append((rule, rel, i, line.strip()))
    return hits


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--root", default=os.getcwd())
    ap.add_argument("--rules-file", default=None)
    ap.add_argument("--rules", default=None, help="comma separated ids, e.g. R1,R4")
    ap.add_argument("--files", nargs="*", default=None)
    ap.add_argument("--files-from-stdin", action="store_true")
    ap.add_argument("--diff-from-stdin", action="store_true")
    ap.add_argument("--diff-file", default=None)
    ap.add_argument("--include", nargs="*", default=DEFAULT_INCLUDE)
    ap.add_argument("--exclude-dir", nargs="*", default=DEFAULT_EXCLUDE_DIR)
    ap.add_argument("--list-rules", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    if not os.path.isdir(root):
        sys.stderr.write("Root not found: %s\n" % root)
        return 2
    rules_file = args.rules_file or os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                 "red-line-rules.json")
    if not os.path.exists(rules_file):
        sys.stderr.write("Rule file not found: %s\n" % rules_file)
        return 2

    with open(rules_file, "r", encoding="utf-8-sig") as fh:
        cfg = json.load(fh)
    rules = list(cfg.get("rules") or [])
    if not rules:
        sys.stderr.write("No rules defined in %s\n" % rules_file)
        return 2

    if args.list_rules:
        for r in rules:
            print("%-4s %-28s %s" % (r.get("id", ""), r.get("name", ""), ",".join(r.get("include") or [])))
        return 0

    if args.rules:
        ids = [x.strip() for x in args.rules.split(",") if x.strip()]
        rules = [r for r in rules if r.get("id") in ids]
        if not rules:
            sys.stderr.write("No rule matched: %s\n" % args.rules)
            return 2

    files = args.files
    added = None
    added_text = {}
    use_index = False
    scan_mode = "whole-file"
    scanned_added = 0
    added_label = "n/a (whole-file mode)"
    rerun = "python3 scripts/red-line-scan.py --root . --files <list>"
    if args.diff_from_stdin or args.diff_file:
        if args.diff_file:
            with open(args.diff_file, "rb") as fh:
                diff_text = fh.read().decode("utf-8", "replace")
        else:
            diff_text = sys.stdin.buffer.read().decode("utf-8", "replace")
        added, added_text, context_lines = parse_added_lines(diff_text)
        use_index = True
        scan_mode = "diff:index"
        rerun = ("git diff --cached -U0 --diff-filter=ACMR --no-color | "
                 "python3 scripts/red-line-scan.py --root . --diff-from-stdin")
        scanned_added = sum(len(v) for v in added.values())
        added_label = "%d (only added lines are judged)" % scanned_added

        mode_error = None
        if context_lines > 0:
            mode_error = "the diff still carries context lines (it was not produced with -U0)"
        else:
            mode_error = test_diff_matches_index(root, added, added_text)
        if mode_error:
            print("[FAIL] red-line scan: wrong diff mode -- %s" % mode_error)
            print("  scan mode   : diff:index")
            print("  added lines : %d parsed, 0 scanned" % scanned_added)
            print("  rerun       : %s" % rerun)
            print("  note        : -U0 removes context lines; --cached makes line numbers and content come from the same side.")
            return 1

        if not added:
            if not args.quiet:
                print("[OK] red-line scan passed: no added line in diff")
            return 0
        files = list(added.keys())
    elif args.files_from_stdin:
        files = [x.strip() for x in sys.stdin.buffer.read().decode("utf-8", "replace").splitlines() if x.strip()]

    # An explicit list that resolves to nothing is not a pass. `--files` with no
    # values and an empty stdin list both count as explicit, matching the .ps1.
    explicit_list = (args.files is not None) or args.files_from_stdin
    picked = collect(root, args.include, args.exclude_dir, files)
    if explicit_list and not picked:
        print("[FAIL] red-line scan: 0 files scanned from the explicit file list; a list that scans nothing is not a pass")
        return 1

    hits = []
    for path, rel in picked:
        rel_slash = rel.replace(os.sep, "/")
        file_added = None
        if added is not None:
            file_added = added.get(rel_slash)
            if file_added is None:
                continue
        applicable = []
        for rule in rules:
            inc = rule.get("include") or []
            if inc and not match_any(os.path.basename(path), inc):
                continue
            inc_path = rule.get("includePath") or []
            if inc_path and not match_any(rel_slash, inc_path):
                continue
            applicable.append(rule)
        if applicable:
            text = read_scan_text(root, rel, path, use_index)
            hits.extend(scan_file(path, rel, applicable, file_added, text))

    if not hits:
        if not args.quiet:
            print("[OK] red-line scan passed: 0 violation (%d files scanned)" % len(picked))
        return 0

    print("[FAIL] red-line scan found %d violation(s):" % len(hits))
    print("")
    groups = {}
    for rule, rel, line_no, snippet in hits:
        groups.setdefault(rule.get("id"), []).append((rule, rel, line_no, snippet))
    for rid, items in groups.items():
        first = items[0][0]
        print("[%s] %s  -- %d hit(s)" % (rid, first.get("name", ""), len(items)))
        print("     hint: %s" % first.get("hint", ""))
        for _, rel, line_no, snippet in items:
            print("     %s:%d" % (rel, line_no))
            if not args.quiet:
                print("         %s" % snippet)
        print("")
    print("scan mode   : %s" % scan_mode)
    print("added lines : %s" % added_label)
    print("rerun       : %s" % rerun)
    print("note: if a listed file is not part of this task, confirm its staged content with other sessions on this repository before committing.")
    print("Red lines are zero-tolerance: STOP -> FIX -> re-verify from the affected stage.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
