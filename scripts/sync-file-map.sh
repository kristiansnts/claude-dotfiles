#!/bin/bash
# sync-file-map.sh — Sync file map from git history
# Usage: sync-file-map.sh [project_id] [project_path]
# If no args, auto-detects from current directory

set -euo pipefail

DB="$HOME/.claude/file-map.db"

# Auto-detect project if not provided
if [ $# -eq 0 ]; then
  PROJECT_PATH=$(pwd)
  PROJECT_ID=$(sqlite3 "$DB" "SELECT id FROM projects WHERE path = '$PROJECT_PATH'" 2>/dev/null || echo "")

  if [ -z "$PROJECT_ID" ]; then
    echo "Error: Project not registered in file map. Run from project root or pass project_id." >&2
    exit 1
  fi
else
  PROJECT_ID=$1
  PROJECT_PATH=${2:-$(sqlite3 "$DB" "SELECT path FROM projects WHERE id = $PROJECT_ID")}
fi

echo "Syncing file map for project $PROJECT_ID at $PROJECT_PATH"

# Get last sync time from most recent update
LAST_SYNC=$(sqlite3 "$DB" "SELECT MAX(datetime) FROM updates WHERE project_id = $PROJECT_ID" 2>/dev/null || echo "")

# If no prior sync, use project creation or fallback to 1 week ago
if [ -z "$LAST_SYNC" ] || [ "$LAST_SYNC" = "" ]; then
  SINCE="1 week ago"
  echo "No prior sync found, checking last week of git history"
else
  # Convert YYYY/MM/DD HH:mm to git-compatible format
  SINCE=$(echo "$LAST_SYNC" | sed 's|/|-|g' | sed 's| |T|')
  echo "Last sync: $LAST_SYNC, checking git log since $SINCE"
fi

cd "$PROJECT_PATH"

# Get changed files since last sync
CHANGED_FILES=$(git log --since="$SINCE" --name-only --pretty=format: | sort -u | grep -v '^$' || true)

if [ -z "$CHANGED_FILES" ]; then
  echo "No changes since last sync"
  exit 0
fi

# Current datetime in file map format
NOW=$(date -u '+%Y/%m/%d %H:%M')

echo "Found $(echo "$CHANGED_FILES" | wc -l | xargs) changed files"

# Process each changed file
while IFS= read -r file_path; do
  # Skip non-source files
  case "$file_path" in
    *.md|*.json|*.yml|*.yaml|*.lock|*.log|*.env*|node_modules/*|dist/*|build/*|.git/*)
      continue ;;
  esac

  # Check if file still exists
  if [ ! -f "$file_path" ]; then
    echo "  [DELETED] $file_path"
    continue
  fi

  # Get git log for this file since last sync
  COMMIT_MSG=$(git log --since="$SINCE" --pretty=format:"%s" -- "$file_path" | head -1)

  if [ -z "$COMMIT_MSG" ]; then
    COMMIT_MSG="Updated $(basename "$file_path")"
  fi

  # Look up file key by path (more reliable than generating)
  FILE_KEY=$(sqlite3 "$DB" "SELECT key FROM files WHERE project_id = $PROJECT_ID AND path = '$file_path'" 2>/dev/null || echo "")

  if [ -z "$FILE_KEY" ]; then
    # File not in map yet — skip (would need manual description + key)
    # Silent skip to avoid noise — init-project will register new files properly
    continue
  else
    # Log the change
    sqlite3 "$DB" "INSERT INTO updates (project_id, file_key, datetime, changes) VALUES ($PROJECT_ID, '$FILE_KEY', '$NOW', '$(echo "$COMMIT_MSG" | sed "s/'/''/g")')" 2>/dev/null || true
    echo "  [UPDATED] $file_path (key: $FILE_KEY) — $COMMIT_MSG"
  fi
done <<< "$CHANGED_FILES"

echo "Sync complete at $NOW"
