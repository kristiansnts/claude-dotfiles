@RTK.md

# Global AGENTS.md

> Applies to ALL projects. Per-project AGENTS.md files add project-specific rules.

## New Project Setup

Run `/init-project` from any project root. No arguments needed — fully automated.

What it auto-detects:
- **Project name** — from `package.json`, `Cargo.toml`, `go.mod`, or directory name
- **Stack** — from dependencies (React, Next.js, Vite, FastAPI, Django, Go, Rust, etc.)
- **Entry points** — from `package.json` scripts + common file patterns
- **Data layer** — from ORM/DB dependencies (Prisma, SQLAlchemy, Mongoose, pg, etc.)

What it does:
1. Registers the project in `~/.claude/file-map.db` (assigns `project_id`)
2. Generates `AGENTS.md` with all detected info pre-filled

After running: fill in **Purpose** + add any project-specific Architecture Rules / Conventions.

Script: `~/.claude/scripts/init-project.sh`

---

## Project Overview Template

Document each project with:
- **Purpose**: one sentence on what the project does
- **Stack**: languages, frameworks, major libraries
- **Entry points**: where code starts (main file, routes, etc.)
- **Data layer**: how state/data is stored (DB, files, API, etc.)

Record this in the project's own AGENTS.md. Do NOT put project details here.

## Architecture Rules

1. **Read before write** — query file map before opening any file
2. **Smallest change wins** — edit only files necessary, don't refactor adjacent code unless asked
3. **Types are contracts** — trace all call sites before changing a shared type
4. **No silent fallbacks** — don't add defaults that hide missing required config
5. **Imports must resolve** — verify the export exists before adding an import

## Conventions

- **Datetime format** — UTC+0: `YYYY/MM/DD HH:mm`
- **File keys** — short, snake_case, unique per project (e.g. `app`, `sdui_types`)
- **Descriptions** — one sentence, present tense, capital start, no trailing period
- **Exports column** — comma-separated names exported by the file
- **Path format** — relative to project root (e.g. `src/App.tsx`)

## File Map

Global database: `~/.claude/file-map.db`

### Session Start — Register Project

```bash
# Register/update project (UNIQUE path — safe to re-run)
sqlite3 ~/.claude/file-map.db "
INSERT INTO projects (path, session_id) VALUES ('<abs_path>', '<session_id>')
ON CONFLICT(path) DO UPDATE SET session_id = '<session_id>';"

# Get project_id (use in all queries below)
sqlite3 ~/.claude/file-map.db "SELECT id FROM projects WHERE path = '<abs_path>';"
```

### Search Files

```bash
sqlite3 ~/.claude/file-map.db \
  "SELECT key, path, description, exports FROM files
   WHERE project_id = <project_id>
   AND (description LIKE '%<keyword>%' OR path LIKE '%<keyword>%')"
```

### Check What Changed

Change history lives in git, not the file map:

```bash
git log -5 --oneline -- <path>
```

### Standing Decisions

Constraints that govern future changes. Read these before editing anything they scope.

```bash
sqlite3 ~/.claude/file-map.db \
  "SELECT date, scope_key, what, why FROM decisions
   WHERE project_id = <project_id> ORDER BY date DESC"
```

### Who Imports This File

Edges are maintained by `~/.claude/scripts/extract-imports.py`, which sync runs for
changed files. TypeScript, PHP and Python only; external packages are not edges.

```bash
sqlite3 ~/.claude/file-map.db \
  "SELECT f.key, f.path, f.description FROM imports i
   JOIN files f ON f.key = i.from_key AND f.project_id = i.project_id
   WHERE i.project_id = <project_id> AND i.to_key = '<key>'"
```

### Register New File

Sync registers new files automatically via `register-files.py`, leaving the
description empty so it shows up as stale. Insert by hand only when writing a real
description at the same time:

```bash
sqlite3 ~/.claude/file-map.db \
  "INSERT INTO files (key, project_id, path, description, exports)
   VALUES ('<key>', <project_id>, '<rel_path>', '<description>', '<exports>')"
```

### Record a Decision

Only for choices that cannot be recovered by reading the code: a constraint that
governs future work, an alternative tried and rejected, a workaround whose reason
is external. Never log that a file was edited — git already has that.

```bash
sqlite3 ~/.claude/file-map.db \
  "INSERT INTO decisions (project_id, scope_key, date, what, why, alternatives)
   VALUES (<project_id>, '<key|dir|NULL>', '<YYYY/MM/DD HH:mm>', '<what>', '<why>', '<rejected>')"
```

### Refresh a Stale Description

A row whose `content_hash` differs from its `desc_hash` has changed since its
description was written. When you open such a file, rewrite the description in the
same pass — the content is already in context, so it costs nothing extra.

```bash
# list stale rows
sqlite3 ~/.claude/file-map.db \
  "SELECT key, path FROM files
   WHERE project_id = <project_id> AND content_hash IS NOT desc_hash"

# refresh one
sqlite3 ~/.claude/file-map.db \
  "UPDATE files SET description='<new>', exports='<new>', desc_hash=content_hash
   WHERE project_id = <project_id> AND key = '<key>'"
```

### Cross-Project Queries

```bash
# Find file across all projects
sqlite3 ~/.claude/file-map.db \
  "SELECT p.path as project, f.key, f.path FROM files f
   JOIN projects p ON f.project_id = p.id WHERE f.path LIKE '%<name>%'"

# List all projects
sqlite3 ~/.claude/file-map.db "SELECT id, path, session_id FROM projects;"
```

## Pre-Edit Protocol

1. Query file map by keyword — `exports` often enough to act without opening the file
2. Check standing decisions scoped to the file or its directory — they may rule the change out
3. Only then open the file — never read speculatively

## Update Protocol

1. If new file: INSERT INTO files
2. If the description no longer fits what you just read: rewrite it and set `desc_hash = content_hash`
3. If a non-obvious choice was made: INSERT INTO decisions (UTC+0 datetime)
4. Never log what changed — that is git's job, not the map's
5. If project conventions/architecture changed: update the project's AGENTS.md
6. Never put project-specific content in this file
