---
name: init-project
description: Bootstrap a new project or rescan an existing one — registers in file-map.db, scans the full codebase, maps every source file with descriptions and exports, and generates/updates CLAUDE.md with architecture insights. Run from the project root.
---

You are bootstrapping or rescanning a project. Follow these phases exactly.

---

## Phase 1 — Register & detect metadata

Run the init script from the project root:

```bash
~/.claude/scripts/init-project.sh
```

Parse the output lines (`KEY=VALUE` format). Note whether it printed `EXISTS` first (means CLAUDE.md already exists = rescan mode).

---

## Phase 2 — Discover the file tree

Glob source files from the project root. Exclude noise:

**Exclude patterns:** `node_modules`, `.git`, `dist`, `build`, `.expo`, `.next`, `.turbo`, `coverage`, `__pycache__`, `.cache`, `*.min.js`, `*.lock`, `*.map`, `*.d.ts`, `*.generated.*`

**Include patterns (by priority):**
- Tier 1 (full read): entry points detected in Phase 1 + files matching `**/types*.ts`, `**/domain.ts`, `**/api.ts`, `**/index.ts` at depth ≤ 2, any file in `context/`, `store/`, `lib/`
- Tier 2 (grep exports only): all remaining `*.ts`, `*.tsx`, `*.py`, `*.go`, `*.rs`, `*.js`, `*.jsx` files

Run a single glob to get the full file list:

```bash
find <project_path> \
  -not \( -path "*/node_modules/*" -o -path "*/.git/*" -o -path "*/dist/*" \
       -o -path "*/build/*" -o -path "*/.expo/*" -o -path "*/.next/*" \
       -o -path "*/.turbo/*" -o -path "*/coverage/*" -o -path "*/__pycache__/*" \) \
  -type f \( -name "*.ts" -o -name "*.tsx" -o -name "*.py" -o -name "*.go" \
          -o -name "*.rs" -o -name "*.js" -o -name "*.jsx" \) \
  -not -name "*.d.ts" -not -name "*.min.js" \
  | sort
```

---

## Phase 3 — Map files

For every file discovered:

**Generate a file key** — snake_case from relative path, drop extension, shorten long segments:
- `services/api.ts` → `svc_api`
- `context/AuthContext.tsx` → `ctx_auth`
- `components/ui/Button.tsx` → `comp_ui_button`
- `app/(tabs)/index.tsx` → `app_tabs_index`
- `types/domain.ts` → `types_domain`
- `constants/theme.ts` → `const_theme`
- `hooks/useAuth.ts` → `hook_use_auth`
- Max 30 chars. Remove special chars `(`, `)`, `-`.

**Extract exports** using Grep (do NOT read the file just for exports):

```bash
grep -E "^export (default |function |const |class |type |interface |enum )" <file> 2>/dev/null \
  | sed 's/export default function \([A-Za-z0-9_]*\).*/\1/' \
  | sed 's/export \(function\|const\|class\|type\|interface\|enum\) \([A-Za-z0-9_]*\).*/\2/' \
  | tr '\n' ',' | sed 's/,$//'
```

**Generate description:**
- For Tier 1 files: Read the file (first 60 lines is enough), then write a one-sentence description (present tense, capital start, no period)
- For Tier 2 files: Infer from the file path + exported names — do NOT read the file unless the path is ambiguous

**Insert into file-map.db.** `INSERT OR IGNORE` makes rescans safe: `files` has a
UNIQUE constraint on `(project_id, path)`, so a path already mapped is skipped
rather than duplicated under a second key.

Set both hashes on insert — the description is being written right now, so the row
starts fresh and only goes stale when the file later changes:

```bash
HASH=$(git hash-object <rel_path>)
sqlite3 ~/.claude/file-map.db \
  "INSERT OR IGNORE INTO files (key, project_id, path, description, exports, content_hash, desc_hash)
   VALUES ('<key>', <project_id>, '<rel_path>', '<description>', '<exports>', '$HASH', '$HASH')"
```

Outside a git repo, leave both hashes NULL — staleness tracking needs git.

Process files in batches — 10 inserts per sqlite3 call using multiple VALUES or semicolons to stay efficient.

For a large codebase, register everything mechanically first and then describe only
what matters:

```bash
~/.claude/scripts/register-files.py <project_id>
```

That fills key, path, exports and hash for every unmapped file, leaving each
description empty and therefore stale. Sync runs the same script for new files from
then on, so this phase never has to catch up again.

---

## Phase 3b — Build the dependency graph

Once every file is mapped, populate the edges in one pass:

```bash
~/.claude/scripts/extract-imports.py <project_id>
```

It resolves TypeScript/JavaScript, PHP and Python imports against the files just
registered, so it must run *after* Phase 3. Sync keeps it current from then on.

---

## Phase 4 — Infer architecture patterns

After mapping files, identify patterns by scanning the file list and reading key files:

- **Central API module?** — e.g., `services/api.ts` with `apiFetch` or similar wrapper
- **Auth context?** — `context/AuthContext` with `useAuth` hook
- **Theme/color system?** — `context/ThemeContext` or `constants/theme` with `useAppTheme`
- **State management?** — Redux store, Zustand stores, Jotai atoms
- **Type centralization?** — all domain types in one file
- **Service pattern?** — one file per domain in `services/`
- **Navigation pattern?** — expo-router, React Navigation, Next.js pages/app dir

Each confirmed pattern becomes an Architecture Rule or Convention.

---

## Phase 5 — Generate the directory map

Build a compact directory map from the file tree. Group by top-level directory. Only show directories (not individual files) unless a file is architecturally significant. Format:

```
dir/
  subdir/           # one-line purpose
  key-file.ts       # what it does
```

---

## Phase 6 — Write CLAUDE.md

**If new project (no existing CLAUDE.md):** Write the full file.

**If rescan (CLAUDE.md exists):** Preserve the existing Purpose, Architecture Rules, and Conventions that the user wrote. Only update: Stack, Entry points, Data layer, Directory Map, and File Map sections. Never delete user-written content.

The CLAUDE.md format:

```markdown
@~/.claude/CLAUDE.md

# <PROJECT_NAME> — CLAUDE.md

> Claude reads this file on every message. Keep it lean — every line costs tokens.
> Global rules (architecture, conventions, file map protocol) live in root CLAUDE.md.

## Project Overview

- **Purpose**: <user-written or "TODO — one sentence on what this project does">
- **Stack**: <detected>
- **Entry points**: <detected>
- **Data layer**: <detected>

## Architecture Rules

> Project-specific rules. Global rules in root CLAUDE.md.

<inferred rules from Phase 4, numbered>

## Conventions

> Project-specific conventions. Global conventions in root CLAUDE.md.

<inferred conventions from Phase 4, bulleted>

## Directory Map

<generated in Phase 5>

## File Map

Global db: `~/.claude/file-map.db` — see root CLAUDE.md for full query reference.

Project ID for <PROJECT_NAME>: `<PROJECT_ID>`

```bash
# Search files
sqlite3 ~/.claude/file-map.db \
  "SELECT key, path, description, exports FROM files
   WHERE project_id = <PROJECT_ID>
   AND (description LIKE '%<keyword>%' OR path LIKE '%<keyword>%')"

# Standing decisions — read before editing anything they scope
sqlite3 ~/.claude/file-map.db \
  "SELECT date, scope_key, what, why FROM decisions
   WHERE project_id = <PROJECT_ID> ORDER BY date DESC"

# Record a decision — only what the code cannot tell you. Never log edits; git has those.
sqlite3 ~/.claude/file-map.db \
  "INSERT INTO decisions (project_id, scope_key, date, what, why, alternatives)
   VALUES (<PROJECT_ID>, '<key|dir|NULL>', '<YYYY/MM/DD HH:mm>', '<what>', '<why>', '<rejected>')"

# Refresh a description that no longer fits the file you just read
sqlite3 ~/.claude/file-map.db \
  "UPDATE files SET description='<new>', exports='<new>', desc_hash=content_hash
   WHERE project_id = <PROJECT_ID> AND key = '<key>'"
```
```

---

## Phase 7 — Report

After all phases complete, report:
- How many files were mapped
- The project_id assigned
- What Architecture Rules were inferred
- One line: "Fill in Purpose if not already set"
