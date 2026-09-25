#!/bin/bash
# sync-file-map.sh — Refresh derived file data against git history.
# Usage: sync-file-map.sh [project_id] [project_path]
#
# Marks changed files stale (content_hash != desc_hash) so descriptions get
# rewritten lazily, and prunes rows for files that no longer exist.
# Change history itself is NOT stored — git already holds it.

set -euo pipefail

DB="$HOME/.claude/file-map.db"

# ── Resolve project ───────────────────────────────────────────────────────────
if [ $# -eq 0 ]; then
  PROJECT_PATH="$(pwd)"
  PROJECT_ID=$(sqlite3 "$DB" \
    "SELECT id FROM projects WHERE path = '${PROJECT_PATH//\'/\'\'}'" 2>/dev/null || echo "")
  if [ -z "$PROJECT_ID" ]; then
    echo "Error: Project not registered in file map. Run /init-project first." >&2
    exit 1
  fi
else
  PROJECT_ID=$1
  PROJECT_PATH=${2:-$(sqlite3 "$DB" "SELECT path FROM projects WHERE id = $PROJECT_ID")}
fi

# ── Guards: path must exist, be a git repo, and have commits ─────────────────
[ -d "$PROJECT_PATH" ] || exit 0
cd "$PROJECT_PATH"
git rev-parse --git-dir >/dev/null 2>&1 || exit 0

HEAD_SHA=$(git rev-parse HEAD 2>/dev/null || echo "")
[ -z "$HEAD_SHA" ] && exit 0

echo "Syncing file map for project $PROJECT_ID at $PROJECT_PATH"

LAST_SHA=$(sqlite3 "$DB" "SELECT COALESCE(last_sync_sha,'') FROM projects WHERE id = $PROJECT_ID")

# A watermark from rewritten history is unusable — fall back to baseline
if [ -n "$LAST_SHA" ] && ! git cat-file -e "${LAST_SHA}^{commit}" 2>/dev/null; then
  echo "  watermark ${LAST_SHA:0:8} no longer in history — resetting baseline"
  LAST_SHA=""
fi

# ── Collect the changed set ───────────────────────────────────────────────────
COMMITTED=""
if [ -z "$LAST_SHA" ]; then
  echo "  no watermark — establishing baseline at ${HEAD_SHA:0:8}"
elif [ "$LAST_SHA" != "$HEAD_SHA" ]; then
  COMMITTED=$(git diff --name-only "$LAST_SHA" "$HEAD_SHA" 2>/dev/null || true)
fi
UNCOMMITTED=$(git diff --name-only HEAD 2>/dev/null || true)

CHANGED_FILES=$(printf '%s\n%s\n' "$COMMITTED" "$UNCOMMITTED" | sort -u | grep -v '^$' || true)

if [ -z "$CHANGED_FILES" ]; then
  sqlite3 "$DB" "UPDATE projects SET last_sync_sha='$HEAD_SHA' WHERE id=$PROJECT_ID"
  echo "No changes since last sync"
  exit 0
fi

echo "Found $(printf '%s\n' "$CHANGED_FILES" | wc -l | xargs) changed files"

# ── Walk the changed set ──────────────────────────────────────────────────────
stale=0
pruned=0
touched=()
newfiles=()
while IFS= read -r file_path; do
  # Skip non-source files
  case "$file_path" in
    *.md|*.json|*.yml|*.yaml|*.lock|*.log|*.env*|node_modules/*|dist/*|build/*|.git/*)
      continue ;;
  esac

  esc=${file_path//\'/\'\'}
  FILE_KEY=$(sqlite3 "$DB" \
    "SELECT key FROM files WHERE project_id = $PROJECT_ID AND path = '$esc' LIMIT 1" 2>/dev/null || echo "")

  # Not mapped yet — collect it; registration happens in one pass below
  if [ -z "$FILE_KEY" ]; then
    [ -f "$file_path" ] && newfiles+=("$file_path")
    continue
  fi

  # Gone from disk: prune the row and any dependency edges touching it.
  # Authored rows (decisions, notes) are deliberately left alone.
  if [ ! -f "$file_path" ]; then
    sqlite3 "$DB" "
      DELETE FROM imports WHERE project_id=$PROJECT_ID
                            AND (from_key='$FILE_KEY' OR to_key='$FILE_KEY');
      DELETE FROM files   WHERE project_id=$PROJECT_ID AND key='$FILE_KEY';"
    echo "  [PRUNED] $file_path"
    pruned=$((pruned + 1))
    continue
  fi

  # Content changed → record the new hash. desc_hash stays behind until an
  # agent rewrites the description, which is what marks the row stale.
  HASH=$(git hash-object "$file_path" 2>/dev/null || echo "")
  [ -z "$HASH" ] && continue
  sqlite3 "$DB" \
    "UPDATE files SET content_hash='$HASH' WHERE project_id=$PROJECT_ID AND key='$FILE_KEY'"
  stale=$((stale + 1))
  touched+=("$file_path")
done <<< "$CHANGED_FILES"

# Register files that appeared since the last scan. Registration is mechanical —
# key, exports and hash — so it does not wait on /init-project. The description is
# left empty and desc_hash NULL, which reads as stale, so an agent writes it when
# it next opens the file.
# (bash 3.2 on macOS errors on "${arr[@]}" when empty under set -u)
registered=0
if [ ${#newfiles[@]} -gt 0 ] && [ -x "$HOME/.claude/scripts/register-files.py" ]; then
  if python3 "$HOME/.claude/scripts/register-files.py" \
       "$PROJECT_ID" "$PROJECT_PATH" --only "${newfiles[@]}" >/dev/null 2>&1; then
    registered=${#newfiles[@]}
    touched+=("${newfiles[@]}")
  fi
fi

# Rebuild dependency edges for the files that changed. Skipped silently if the
# extractor or python3 is unavailable — the rest of the sync still stands.
if [ ${#touched[@]} -gt 0 ] && [ -x "$HOME/.claude/scripts/extract-imports.py" ]; then
  python3 "$HOME/.claude/scripts/extract-imports.py" \
    "$PROJECT_ID" "$PROJECT_PATH" --changed "${touched[@]}" 2>/dev/null || true
fi

sqlite3 "$DB" "UPDATE projects SET last_sync_sha='$HEAD_SHA' WHERE id=$PROJECT_ID"

TOTAL_STALE=$(sqlite3 "$DB" \
  "SELECT COUNT(*) FROM files WHERE project_id=$PROJECT_ID AND content_hash IS NOT desc_hash")

EDGES=$(sqlite3 "$DB" "SELECT COUNT(*) FROM imports WHERE project_id=$PROJECT_ID")

echo "Sync complete — $stale touched, $registered registered, $pruned pruned, $TOTAL_STALE awaiting description refresh, $EDGES edges"
