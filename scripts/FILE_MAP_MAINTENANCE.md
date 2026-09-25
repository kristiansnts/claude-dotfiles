# File Map Maintenance System

**Problem:** File map was going stale because updates weren't logged consistently → wasted tokens re-reading files.

**Solution:** Option 3 + Option 4 — Automated sync + Enforced discipline

---

## 1. Automated Sync (Option 3)

**Script:** `~/.claude/scripts/sync-file-map.sh`

**What it does:**
- Reads git log since last file map update
- Matches changed files by path in file map DB
- Logs commit messages as update entries
- Runs automatically on SessionStart via hook

**How it works:**
```bash
# Manual run from project root
~/.claude/scripts/sync-file-map.sh

# Auto-runs on session start via session-start.sh hook
```

**Limitations:**
- Only syncs files ALREADY in the map (won't register new files)
- Uses git commit messages (may be less precise than manual logs)
- Skips non-source files (*.md, *.json, *.lock, node_modules, etc.)

---

## 2. Manual Logging Discipline (Option 4)

**Memory Updated:** `feedback_pre_edit_protocol.md` → `file-map-protocol-mandatory.md`

**New rules:**

### Pre-Edit (BEFORE)
Query file map FIRST before any Read/Edit:
```bash
sqlite3 ~/.claude/file-map.db \
  "SELECT key, path, description, exports FROM files
   WHERE project_id = 2
   AND (description LIKE '%<keyword>%' OR path LIKE '%<keyword>%')"
```

### Post-Edit (AFTER — NEW!)
Log EVERY Edit/Write immediately:
```bash
NOW=$(date -u '+%Y/%m/%d %H:%M')
sqlite3 ~/.claude/file-map.db \
  "INSERT INTO updates (project_id, file_key, datetime, changes)
   VALUES (2, '<file_key>', '$NOW', '<one-line summary>')"
```

**Exceptions:** Skip logging for generated files (*.lock, dist/*), config (*.json, *.yml), docs (*.md except CLAUDE.md)

---

## 3. Flow Diagram

```
Session Start
  ↓
SessionStart hook runs
  ↓
sync-file-map.sh auto-syncs from git
  ↓
Claude sees file map context
  ↓
[User asks for task]
  ↓
Claude queries file map (PRE-EDIT)
  ↓
Claude edits files
  ↓
Claude logs update (POST-EDIT) ← NEW REQUIREMENT
  ↓
Next session: file map is current
```

---

## 4. Token Savings Impact

**Before:**
- No file map query → read 5 files speculatively (1500 tokens)
- No logging → next session re-reads same 5 files (1500 tokens)
- Total: 3000 tokens wasted per task cycle

**After:**
- Query file map (20 tokens) → read 2 relevant files (600 tokens)
- Log updates (10 tokens) → next session uses map (20 tokens)
- Total: 650 tokens per task cycle

**Savings:** ~75% token reduction on file operations

---

## 5. Maintenance Commands

```bash
# Check map status
sqlite3 ~/.claude/file-map.db \
  "SELECT COUNT(*) as files, 
   (SELECT COUNT(*) FROM updates WHERE project_id = 2) as updates
   FROM files WHERE project_id = 2"

# View recent updates
sqlite3 ~/.claude/file-map.db \
  "SELECT file_key, datetime, changes FROM updates
   WHERE project_id = 2 ORDER BY datetime DESC LIMIT 10"

# Manual sync (if hook didn't run)
~/.claude/scripts/sync-file-map.sh

# Register new files (run after adding new source files)
/init-project
```

---

## 6. Verification

Run this to confirm setup:
```bash
# Check SessionStart hook is active
grep -A5 'SessionStart' ~/.claude/settings.json

# Check sync script exists and is executable
ls -l ~/.claude/scripts/sync-file-map.sh

# Check memory was updated
cat ~/.claude/projects/-Users-kristian-Documents-projects-openresto/memory/feedback_pre_edit_protocol.md | grep -i "post-edit"
```

All should return valid output. If any fail, setup is incomplete.
