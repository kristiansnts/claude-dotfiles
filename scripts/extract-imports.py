#!/usr/bin/env python3
"""extract-imports.py — Populate the imports table for one project.

Usage: extract-imports.py [project_id] [project_path]
       (no args: detect the project from the current directory)

Imports are DERIVED data: every run rebuilds the project's edges from scratch.
Only edges between files already in the map are stored — external packages are
skipped, since the map has nothing to point them at.

Resolvers: TypeScript/JavaScript (relative + tsconfig paths), PHP (PSR-4 from
composer.json), Python (absolute + explicit relative). Go is deliberately absent:
it imports directories, not files, which needs a different edge model.
"""

import json
import os
import re
import sqlite3
import sys
from pathlib import Path

DB = Path.home() / ".claude" / "file-map.db"

TS_EXT = (".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs")
TS_TRY = ["", ".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs",
          "/index.ts", "/index.tsx", "/index.js", "/index.jsx"]

TS_PATTERNS = [
    re.compile(r"""\bfrom\s*['"]([^'"]+)['"]"""),
    re.compile(r"""^\s*import\s*['"]([^'"]+)['"]""", re.M),
    re.compile(r"""\brequire\s*\(\s*['"]([^'"]+)['"]"""),
    re.compile(r"""\bimport\s*\(\s*['"]([^'"]+)['"]"""),
]
PHP_USE = re.compile(r"^\s*use\s+([A-Za-z0-9_\\]+)", re.M)
PY_FROM = re.compile(r"^\s*from\s+(\.*[\w.]*)\s+import\s", re.M)
PY_IMPORT = re.compile(r"^\s*import\s+([\w.]+)", re.M)

JSON_TRAILING_COMMA = re.compile(r",(\s*[}\]])")


def strip_jsonc(raw: str) -> str:
    """Remove // and /* */ comments, honouring string literals.

    A regex cannot do this: tsconfig paths are full of globs, and the /* inside
    "@/*" pairs with the */ inside "**/*.ts", swallowing everything between.
    """
    out, i, n, in_str = [], 0, len(raw), False
    while i < n:
        c = raw[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(raw[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
        elif c == '"':
            in_str = True
            out.append(c)
            i += 1
        elif c == "/" and i + 1 < n and raw[i + 1] == "/":
            while i < n and raw[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and raw[i + 1] == "*":
            i += 2
            while i + 1 < n and not (raw[i] == "*" and raw[i + 1] == "/"):
                i += 1
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def load_jsonc(path: Path):
    """Parse JSON, falling back to comment/trailing-comma tolerance only if needed.

    Valid JSON is parsed as-is, so the tolerant passes can never corrupt it.
    """
    try:
        raw = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    stripped = strip_jsonc(raw)
    for candidate in (raw, stripped, JSON_TRAILING_COMMA.sub(r"\1", stripped)):
        try:
            return json.loads(candidate)
        except json.JSONDecodeError:
            continue
    return None


def ts_aliases(root: Path):
    """{prefix: [target dirs]} from tsconfig/jsconfig paths + baseUrl."""
    out = {}
    for name in ("tsconfig.json", "jsconfig.json"):
        cfg = load_jsonc(root / name)
        if not cfg:
            continue
        opts = cfg.get("compilerOptions") or {}
        base = (opts.get("baseUrl") or ".").strip("/")
        for pat, targets in (opts.get("paths") or {}).items():
            key = pat[:-1] if pat.endswith("*") else pat
            dests = []
            for t in targets:
                t = t[:-1] if t.endswith("*") else t
                t = t.lstrip("./")
                dests.append(os.path.normpath(os.path.join(base, t)) if base != "." else t)
            out[key] = dests
    return out


def psr4_roots(root: Path):
    """{namespace prefix: dir} from composer.json autoload."""
    cfg = load_jsonc(root / "composer.json")
    if not cfg:
        return {}
    out = {}
    for section in ("autoload", "autoload-dev"):
        for ns, d in ((cfg.get(section) or {}).get("psr-4") or {}).items():
            dirs = d if isinstance(d, list) else [d]
            out[ns] = [x.strip("/") for x in dirs]
    return out


# TS under ESM/NodeNext writes the specifier with a .js extension while the
# source on disk is .ts — so a candidate ending in .js must also be tried as .ts.
JS_TO_TS = {".js": (".ts", ".tsx"), ".jsx": (".tsx",),
            ".mjs": (".mts",), ".cjs": (".cts",)}


def ts_candidates(base):
    cands = [base + suffix for suffix in TS_TRY]
    stem, ext = os.path.splitext(base)
    cands += [stem + swapped for swapped in JS_TO_TS.get(ext, ())]
    return cands


def try_paths(candidates, index):
    for c in candidates:
        c = os.path.normpath(c).lstrip("./")
        if c in index:
            return index[c]
    return None


def resolve_ts(spec, from_path, index, aliases):
    if spec.startswith("."):
        base = os.path.normpath(os.path.join(os.path.dirname(from_path), spec))
        return try_paths(ts_candidates(base), index)
    for prefix, dests in aliases.items():
        if spec.startswith(prefix):
            rest = spec[len(prefix):]
            cands = []
            for d in dests:
                joined = os.path.join(d, rest) if rest else d
                cands += ts_candidates(joined)
            hit = try_paths(cands, index)
            if hit:
                return hit
    return None  # bare specifier — external package


def resolve_php(spec, index, psr4):
    spec = spec.lstrip("\\")
    for ns, dirs in psr4.items():
        if spec.startswith(ns.rstrip("\\") + "\\") or spec == ns.rstrip("\\"):
            rest = spec[len(ns.rstrip("\\")):].lstrip("\\")
            for d in dirs:
                hit = try_paths([os.path.join(d, rest.replace("\\", "/")) + ".php"], index)
                if hit:
                    return hit
    return None


def resolve_py(spec, from_path, index):
    if spec.startswith("."):
        up = len(spec) - len(spec.lstrip("."))
        rest = spec.lstrip(".").replace(".", "/")
        base = os.path.dirname(from_path)
        for _ in range(up - 1):
            base = os.path.dirname(base)
        bases = [os.path.join(base, rest) if rest else base]
    else:
        rel = spec.replace(".", "/")
        # Bare specifiers resolve against sys.path, which in practice means the
        # project root, a src/ layout, or the importing file's own directory —
        # scripts in one folder import each other by bare module name.
        bases = [rel, os.path.join(os.path.dirname(from_path), rel),
                 os.path.join("src", rel)]
    cands = []
    for b in bases:
        cands += [b + ".py", b + "/__init__.py"]
    return try_paths(cands, index)


def specs_for(path, text):
    if path.endswith(TS_EXT):
        seen, out = set(), []
        for pat in TS_PATTERNS:
            for m in pat.findall(text):
                if m not in seen:
                    seen.add(m)
                    out.append(m)
        return "ts", out
    if path.endswith(".php"):
        return "php", PHP_USE.findall(text)
    if path.endswith(".py"):
        return "py", PY_FROM.findall(text) + PY_IMPORT.findall(text)
    return None, []


def main():
    # --changed <path>... re-extracts only those files' outgoing edges, so sync
    # can keep the graph current without rereading the whole project.
    argv = sys.argv[1:]
    changed = None
    if "--changed" in argv:
        i = argv.index("--changed")
        changed = set(argv[i + 1:])
        argv = argv[:i]

    conn = sqlite3.connect(DB)
    cur = conn.cursor()

    if argv:
        pid = int(argv[0])
        root = argv[1] if len(argv) > 1 else cur.execute(
            "SELECT path FROM projects WHERE id=?", (pid,)).fetchone()[0]
    else:
        root = os.getcwd()
        row = cur.execute("SELECT id FROM projects WHERE path=?", (root,)).fetchone()
        if not row:
            sys.exit("Project not registered in file map. Run /init-project first.")
        pid = row[0]

    if changed is not None and not changed:
        return

    root = Path(root)
    if not root.is_dir():
        sys.exit(0)

    rows = cur.execute("SELECT key, path FROM files WHERE project_id=?", (pid,)).fetchall()
    if not rows:
        sys.exit(0)
    index = {p: k for k, p in rows}

    aliases, psr4 = ts_aliases(root), psr4_roots(root)
    edges, missing, scanned = set(), 0, 0

    targets = [(k, p) for k, p in rows if changed is None or p in changed]

    for key, path in targets:
        f = root / path
        if not f.is_file():
            continue
        try:
            text = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        lang, specs = specs_for(path, text)
        if not lang:
            continue
        scanned += 1
        for spec in specs:
            if lang == "ts":
                hit = resolve_ts(spec, path, index, aliases)
            elif lang == "php":
                hit = resolve_php(spec, index, psr4)
            else:
                hit = resolve_py(spec, path, index)
            if hit and hit != key:
                edges.add((pid, key, hit))
            elif not hit:
                missing += 1

    # Derived data: replace rather than merge, so edges removed from a file go away.
    if changed is None:
        cur.execute("DELETE FROM imports WHERE project_id=?", (pid,))
    elif targets:
        cur.executemany("DELETE FROM imports WHERE project_id=? AND from_key=?",
                        [(pid, k) for k, _ in targets])
    cur.executemany("INSERT OR IGNORE INTO imports (project_id, from_key, to_key) VALUES (?,?,?)",
                    sorted(edges))
    conn.commit()

    total = cur.execute("SELECT COUNT(*) FROM imports WHERE project_id=?", (pid,)).fetchone()[0]
    scope = "incremental" if changed is not None else "full"
    print(f"project {pid} ({scope}): {scanned} files scanned, {len(edges)} edges written, "
          f"{total} total, {missing} specifiers unresolved (external or unmapped)")


if __name__ == "__main__":
    main()
