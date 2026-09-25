#!/bin/bash
# session-start.sh — Auto-register current project in file-map.db at session start.
# Outputs PROJECT_ID and file map summary so Claude has context immediately.

SQLITE=/usr/bin/sqlite3
DB="$HOME/.claude/file-map.db"
PROJECT_PATH="$(pwd)"

# Register or update the project with current session
$SQLITE "$DB" "
INSERT INTO projects (path) VALUES ('$PROJECT_PATH')
ON CONFLICT(path) DO NOTHING;"

PROJECT_ID=$($SQLITE "$DB" "SELECT id FROM projects WHERE path = '$PROJECT_PATH';")

# No project registered means this dir hasn't been init'd — stay silent
if [ -z "$PROJECT_ID" ]; then
  exit 0
fi

FILE_COUNT=$($SQLITE "$DB" "SELECT COUNT(*) FROM files WHERE project_id = $PROJECT_ID;")
UPDATE_COUNT=$($SQLITE "$DB" "SELECT COUNT(*) FROM updates WHERE project_id = $PROJECT_ID;")

# Auto-sync file map from git history
"$HOME/.claude/scripts/sync-file-map.sh" "$PROJECT_ID" "$PROJECT_PATH" 2>/dev/null || true

echo "# File Map Context"
echo "PROJECT_ID=$PROJECT_ID"
echo "PROJECT_PATH=$PROJECT_PATH"
echo "FILES_MAPPED=$FILE_COUNT"
echo "UPDATES_LOGGED=$UPDATE_COUNT"
echo ""
echo "Use PROJECT_ID=$PROJECT_ID for all sqlite3 file map queries in this session."
echo "Search: sqlite3 $DB \"SELECT key, path, description, exports FROM files WHERE project_id=$PROJECT_ID AND (description LIKE '%<keyword>%' OR path LIKE '%<keyword>%')\""
echo "Log change: sqlite3 $DB \"INSERT INTO updates (project_id, file_key, datetime, changes) VALUES ($PROJECT_ID, '<key>', '<YYYY/MM/DD HH:mm>', '<what changed>')\""
