#!/bin/bash
# session-start.sh — Auto-register current project in file-map.db at session start.
# Outputs PROJECT_ID and file map summary so the agent has context immediately.

SQLITE=/usr/bin/sqlite3
DB="$HOME/.claude/file-map.db"
PROJECT_PATH="$(pwd)"

# Register or update the project with current session
$SQLITE "$DB" "
INSERT INTO projects (path) VALUES ('${PROJECT_PATH//\'/\'\'}')
ON CONFLICT(path) DO NOTHING;"

PROJECT_ID=$($SQLITE "$DB" "SELECT id FROM projects WHERE path = '${PROJECT_PATH//\'/\'\'}';")

# No project registered means this dir hasn't been init'd — stay silent
if [ -z "$PROJECT_ID" ]; then
  exit 0
fi

# Refresh derived data from git history (marks changed files stale, prunes gone ones)
"$HOME/.claude/scripts/sync-file-map.sh" "$PROJECT_ID" "$PROJECT_PATH" 2>/dev/null || true

FILE_COUNT=$($SQLITE "$DB" "SELECT COUNT(*) FROM files WHERE project_id = $PROJECT_ID;")
STALE_COUNT=$($SQLITE "$DB" "SELECT COUNT(*) FROM files WHERE project_id = $PROJECT_ID AND content_hash IS NOT desc_hash;")
DECISION_COUNT=$($SQLITE "$DB" "SELECT COUNT(*) FROM decisions WHERE project_id = $PROJECT_ID;")

echo "# File Map Context"
echo "PROJECT_ID=$PROJECT_ID"
echo "PROJECT_PATH=$PROJECT_PATH"
echo "FILES_MAPPED=$FILE_COUNT"
echo "DESCRIPTIONS_STALE=$STALE_COUNT"
echo "DECISIONS_RECORDED=$DECISION_COUNT"
echo ""
echo "Use PROJECT_ID=$PROJECT_ID for all sqlite3 file map queries in this session."
echo ""
echo "Search files:     sqlite3 $DB \"SELECT key, path, description, exports FROM files WHERE project_id=$PROJECT_ID AND (description LIKE '%<keyword>%' OR path LIKE '%<keyword>%')\""
echo "Who imports X:    sqlite3 $DB \"SELECT f.key, f.path, f.description FROM imports i JOIN files f ON f.key=i.from_key AND f.project_id=i.project_id WHERE i.project_id=$PROJECT_ID AND i.to_key='<key>'\""
echo "Standing rules:   sqlite3 $DB \"SELECT date, scope_key, what, why FROM decisions WHERE project_id=$PROJECT_ID ORDER BY date DESC\""
echo "Record decision:  sqlite3 $DB \"INSERT INTO decisions (project_id, scope_key, date, what, why, alternatives) VALUES ($PROJECT_ID, '<key or NULL>', '<YYYY/MM/DD HH:mm>', '<what>', '<why>', '<rejected>')\""

if [ "$STALE_COUNT" -gt 0 ]; then
  echo ""
  echo "$STALE_COUNT file(s) changed since their description was written. When you open one of these,"
  echo "rewrite its description and set desc_hash = content_hash in the same statement:"
  echo "  sqlite3 $DB \"UPDATE files SET description='<new>', exports='<new>', desc_hash=content_hash WHERE project_id=$PROJECT_ID AND key='<key>'\""
  echo "List them:      sqlite3 $DB \"SELECT key, path FROM files WHERE project_id=$PROJECT_ID AND content_hash IS NOT desc_hash\""
fi
