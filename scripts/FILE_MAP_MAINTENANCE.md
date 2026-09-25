# File Map Maintenance

The map holds two kinds of data, and they are maintained in opposite ways.

| | Derived | Authored |
| --- | --- | --- |
| Tables | `files`, `imports` | `decisions`, `notes` |
| Source | computed from the code | written by a person or agent |
| If lost | rescan, identical result | gone forever |
| Maintenance | never by hand — regenerate | never automatic — write deliberately |

Everything below follows from that split. Derived data must be cheap to rebuild;
authored data must survive every rebuild.

---

## 1. Automated sync

**Script:** `~/.claude/scripts/sync-file-map.sh`, run from the SessionStart hook.

Against `projects.last_sync_sha` (exact, unlike a timestamp) it walks the files git
says changed and, for each one already in the map:

- still on disk → stores the new `content_hash` from `git hash-object`
- gone from disk → deletes the row and any `imports` edges touching it

It does **not** record what changed. Git already holds that, with diffs, authors
and SHAs; copying it into SQLite produced a lossy duplicate that grew without
bound and was 80% tool-call noise.

**Limits:** only touches files already in the map — `/init-project` registers new
ones. Skips non-source files. Exits silently outside a git repo.

---

## 2. Staleness, and who clears it

A row is stale when `content_hash IS NOT desc_hash`. Sync writes the first column;
only an agent writes the second. So a changed file stays flagged until someone
actually rereads it and rewrites the description.

```bash
# what needs refreshing
sqlite3 ~/.claude/file-map.db \
  "SELECT key, path FROM files
   WHERE project_id = <id> AND content_hash IS NOT desc_hash"

# refresh one — do this when the file is already open, so it costs nothing extra
sqlite3 ~/.claude/file-map.db \
  "UPDATE files SET description='<new>', exports='<new>', desc_hash=content_hash
   WHERE project_id = <id> AND key = '<key>'"
```

Both columns NULL means "never changed since migration" and reads as fresh. That
is deliberate: existing descriptions were grandfathered rather than flagging all
2.7k rows as work nobody would do.

---

## 3. Registering files

**Script:** `~/.claude/scripts/register-files.py`

Registration is mechanical — key from the path, exports from a grep, hash from git
— so it does not need an agent. Sync calls it for any changed file it finds
unmapped, and a full pass is `register-files.py <project_id>` (add `--dry-run` to
look first).

Rows land with an **empty description and a NULL desc_hash**, which reads as stale.
The agent writes the description when it next opens the file, exactly as it does
for one that has gone out of date.

This split is why the map stops drifting. Previously both halves lived in
`/init-project`, so the mechanical half waited on the half needing judgement, and
files added after the last scan were skipped silently — 1,715 of them had piled up
across 19 projects by the time this was written.

Excluded: `node_modules`, `vendor`, `dist`, `build`, `out`, `public`, `storage`,
`.next`, `.expo`, `.turbo`, caches, and any `plugins/`, `locale(s)/`, `i18n/` or
`lang/` directory. Those last four matter more than they look: one project carried
135 copies of a moment.js locale under `public/`.

---

## 4. Dependency edges

**Script:** `~/.claude/scripts/extract-imports.py`

Sync calls it with `--changed <paths>` for the files it just hashed, so the graph
stays current without rereading the project. A full rebuild is
`extract-imports.py <project_id>`; both produce the same result, since the
incremental path replaces each touched file's outgoing edges rather than merging.

Resolvers: TypeScript/JavaScript (relative, `tsconfig` paths, and the ESM habit of
writing `./x.js` for a file that is `./x.ts`), PHP (PSR-4 from `composer.json`),
Python (absolute, explicit relative, and bare names resolved against the importing
file's own directory). Go is absent on purpose — it imports directories, not files,
which needs a different edge model.

Only edges between mapped files are stored. Unresolved specifiers are almost all
external packages, which the map has nothing to point at.

```bash
# what breaks if this file changes
sqlite3 ~/.claude/file-map.db \
  "SELECT f.key, f.path, f.description FROM imports i
   JOIN files f ON f.key = i.from_key AND f.project_id = i.project_id
   WHERE i.project_id = <id> AND i.to_key = '<key>'"

# load-bearing files, most depended-on first
sqlite3 ~/.claude/file-map.db \
  "SELECT to_key, COUNT(*) FROM imports WHERE project_id = <id>
   GROUP BY to_key ORDER BY COUNT(*) DESC LIMIT 10"
```

---

## 5. Recording decisions

This replaces the old post-edit logging rule, which recorded that a file was
touched — information git already had, and which said nothing about why.

Write a decision only when the reason cannot be recovered by reading the code:
a constraint that governs future work, an alternative tried and rejected, a
workaround whose cause is external.

```bash
sqlite3 ~/.claude/file-map.db \
  "INSERT INTO decisions (project_id, scope_key, date, what, why, alternatives)
   VALUES (<id>, '<key|dir|NULL>', '<YYYY/MM/DD HH:mm>', '<what>', '<why>', '<rejected>')"
```

`scope_key` may be a file key, a directory name, or NULL for project-wide.
Decisions are never deleted by sync, including when the file they scope is pruned.

---

## 6. Flow

```
Session start
  ↓
sync-file-map.sh: hash changed files, register new ones, prune deleted, rebuild edges
  ↓
Agent sees FILES_MAPPED, DESCRIPTIONS_STALE, DECISIONS_RECORDED
  ↓
Before editing: query the map, then check standing decisions
  ↓
While editing: if a description no longer fits, rewrite it and clear the flag
  ↓
After deciding something non-obvious: INSERT INTO decisions
```

---

## 7. Maintenance commands

```bash
# status for one project
sqlite3 ~/.claude/file-map.db "
  SELECT (SELECT COUNT(*) FROM files     WHERE project_id=<id>) AS files,
         (SELECT COUNT(*) FROM files     WHERE project_id=<id>
            AND content_hash IS NOT desc_hash)                  AS stale,
         (SELECT COUNT(*) FROM imports   WHERE project_id=<id>) AS edges,
         (SELECT COUNT(*) FROM decisions WHERE project_id=<id>) AS decisions"

# projects whose path no longer exists on disk
sqlite3 ~/.claude/file-map.db "SELECT id, path FROM projects" | while IFS='|' read -r id p; do
  [ -d "$p" ] || echo "gone: $id $p"
done

# manual sync, if the hook did not run
~/.claude/scripts/sync-file-map.sh

# register newly added source files
/init-project
```

---

## 8. Verification

```bash
# hook active
grep -A5 'SessionStart' ~/.claude/settings.json

# scripts symlinked to the dotfiles repo
ls -l ~/.claude/scripts/

# schema current: expect decisions, files, imports, notes, projects — and no updates
sqlite3 ~/.claude/file-map.db "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"

# path uniqueness enforced (prevents the duplicate-key rows that bit us once)
sqlite3 ~/.claude/file-map.db \
  "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='idx_files_path_unique'"
```
