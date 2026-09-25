#!/usr/bin/env python3
"""register-files.py — Register unmapped source files in the file map.

Usage: register-files.py <project_id> [project_path] [--only PATH...] [--dry-run]

Registration is mechanical: the key comes from the path, exports from a grep, the
hash from git. Descriptions are not — so rows land with an empty description and a
NULL desc_hash, which reads as stale, and an agent fills them in lazily when it
next opens the file.

Splitting it this way is the point: the mechanical half no longer waits on the
half that needs judgement, so the map stops drifting behind the codebase.
"""

import hashlib
import os
import re
import sqlite3
import subprocess
import sys
from pathlib import Path

DB = Path.home() / ".claude" / "file-map.db"

SOURCE_EXT = (".ts", ".tsx", ".js", ".jsx", ".py", ".go", ".rs", ".php", ".dart")

# Vendored front-end bundles live under public/ in Laravel and are static assets
# in Next.js — neither holds source worth mapping. plugins/locale/i18n dirs are
# third-party payloads that would otherwise flood the map (one project carried
# 135 copies of a moment.js locale).
EXCLUDE = re.compile(
    r"(^|/)(node_modules|vendor|dist|build|out|public|storage|coverage"
    r"|__pycache__|\.next|\.expo|\.turbo|\.cache|\.venv|venv)/"
    r"|(^|/)(plugins|locale|locales|i18n|lang)/"
    r"|\.min\.(js|css)$|\.d\.ts$|\.generated\."
)

EXPORT_PATTERNS = {
    "ts": [
        re.compile(r"^export\s+(?:default\s+)?(?:async\s+)?"
                   r"(?:function|const|let|var|class|type|interface|enum)\s+([A-Za-z0-9_$]+)", re.M),
        re.compile(r"^export\s+default\s+([A-Z][A-Za-z0-9_$]*)\s*[;\n]", re.M),
    ],
    "php": [re.compile(r"^\s*(?:final\s+|abstract\s+)?(?:class|interface|trait|enum)\s+(\w+)", re.M)],
    "py": [re.compile(r"^(?:async\s+)?def\s+(\w+)", re.M), re.compile(r"^class\s+(\w+)", re.M)],
    "go": [re.compile(r"^func\s+(?:\([^)]*\)\s*)?([A-Z]\w*)", re.M),
           re.compile(r"^type\s+([A-Z]\w*)", re.M)],
    "rs": [re.compile(r"^pub\s+(?:async\s+)?(?:fn|struct|enum|trait|type)\s+(\w+)", re.M)],
}

LANG_BY_EXT = {".ts": "ts", ".tsx": "ts", ".js": "ts", ".jsx": "ts", ".mjs": "ts",
               ".php": "php", ".py": "py", ".go": "go", ".rs": "rs"}


def make_key(path, taken):
    """Deterministic key from the path, disambiguated only when it must be.

    Truncation is what produced duplicate rows before the UNIQUE(project_id, path)
    constraint: two long paths collapsing to the same 30 chars. A hash suffix of
    the full path makes that impossible.
    """
    stem = os.path.splitext(path)[0]
    slug = re.sub(r"[^A-Za-z0-9]+", "_", stem).strip("_").lower()
    slug = re.sub(r"_+", "_", slug)
    if len(slug) <= 30 and slug not in taken:
        return slug
    digest = hashlib.sha1(path.encode()).hexdigest()[:4]
    base = slug[:25].rstrip("_")
    cand = f"{base}_{digest}"
    n = 0
    while cand in taken:
        n += 1
        cand = f"{base}_{digest}{n}"
    return cand


def extract_exports(path, text):
    lang = LANG_BY_EXT.get(os.path.splitext(path)[1])
    if not lang:
        return ""
    names, seen = [], set()
    for pat in EXPORT_PATTERNS[lang]:
        for m in pat.findall(text):
            if m not in seen:
                seen.add(m)
                names.append(m)
    return ",".join(names[:20])


def git_files(root):
    try:
        out = subprocess.run(["git", "-C", str(root), "ls-files"],
                             capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return []
    if out.returncode != 0:
        return []
    return [f for f in out.stdout.splitlines()
            if f.endswith(SOURCE_EXT) and not EXCLUDE.search(f)]


def main():
    argv = sys.argv[1:]
    dry = "--dry-run" in argv
    argv = [a for a in argv if a != "--dry-run"]
    only = None
    if "--only" in argv:
        i = argv.index("--only")
        only = set(argv[i + 1:])
        argv = argv[:i]
    if not argv:
        sys.exit("Usage: register-files.py <project_id> [project_path] [--only PATH...]")

    conn = sqlite3.connect(DB)
    cur = conn.cursor()
    pid = int(argv[0])
    row = cur.execute("SELECT path FROM projects WHERE id=?", (pid,)).fetchone()
    if not row:
        sys.exit(f"project {pid} not registered")
    root = Path(argv[1] if len(argv) > 1 else row[0])
    if not root.is_dir():
        return

    known = cur.execute("SELECT key, path FROM files WHERE project_id=?", (pid,)).fetchall()
    taken_keys = {k for k, _ in known}
    mapped = {p for _, p in known}

    candidates = (sorted(only) if only is not None else git_files(root))
    todo = [p for p in candidates
            if p not in mapped and p.endswith(SOURCE_EXT) and not EXCLUDE.search(p)]
    if not todo:
        return

    rows, hashed = [], {}
    for rel in todo:
        f = root / rel
        if not f.is_file():
            continue
        try:
            text = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        key = make_key(rel, taken_keys)
        taken_keys.add(key)
        h = subprocess.run(["git", "-C", str(root), "hash-object", rel],
                           capture_output=True, text=True).stdout.strip()
        hashed[rel] = h
        # description '' + desc_hash NULL => reads as stale, so an agent writes it
        rows.append((key, pid, rel, "", extract_exports(rel, text), h or None))

    if dry:
        print(f"project {pid}: would register {len(rows)} files")
        for key, _, rel, _, exp, _ in rows[:10]:
            print(f"  {key:32s} {rel}  [{exp[:40]}]")
        return

    cur.executemany(
        "INSERT OR IGNORE INTO files (key, project_id, path, description, exports,"
        " content_hash, desc_hash) VALUES (?,?,?,?,?,?,NULL)", rows)
    conn.commit()
    print(f"project {pid}: registered {cur.rowcount if cur.rowcount > 0 else len(rows)} "
          f"files (description pending)")


if __name__ == "__main__":
    main()
