#!/usr/bin/env bash
# bootstrap.sh — Set up ~/.claude config on a new device.
# Usage: bash ~/claude-dotfiles/bootstrap.sh
# Re-running is safe (idempotent).

set -euo pipefail

DOTFILES="$(cd "$(dirname "$0")" && pwd)"
CLAUDE="$HOME/.claude"

echo "Bootstrapping Claude config from $DOTFILES → $CLAUDE"

# ── Create directory structure ────────────────────────────────────────────────
mkdir -p "$CLAUDE/scripts" "$CLAUDE/skills/init-project" "$CLAUDE/hooks"

# ── Symlink config files (updates via git pull are instant) ───────────────────
ln -sf "$DOTFILES/CLAUDE.md"                    "$CLAUDE/CLAUDE.md"
ln -sf "$DOTFILES/RTK.md"                       "$CLAUDE/RTK.md"
ln -sf "$DOTFILES/scripts/init-project.sh"      "$CLAUDE/scripts/init-project.sh"
ln -sf "$DOTFILES/scripts/sync-file-map.sh"     "$CLAUDE/scripts/sync-file-map.sh"
ln -sf "$DOTFILES/scripts/session-start.sh"     "$CLAUDE/scripts/session-start.sh"
ln -sf "$DOTFILES/scripts/extract-imports.py"   "$CLAUDE/scripts/extract-imports.py"
ln -sf "$DOTFILES/scripts/register-files.py"    "$CLAUDE/scripts/register-files.py"
ln -sf "$DOTFILES/scripts/FILE_MAP_MAINTENANCE.md" "$CLAUDE/scripts/FILE_MAP_MAINTENANCE.md"
ln -sf "$DOTFILES/skills/init-project/SKILL.md" "$CLAUDE/skills/init-project/SKILL.md"
ln -sf "$DOTFILES/hooks/rtk-rewrite.sh"         "$CLAUDE/hooks/rtk-rewrite.sh"

chmod +x "$CLAUDE/scripts/init-project.sh" \
         "$CLAUDE/scripts/sync-file-map.sh" \
         "$CLAUDE/scripts/session-start.sh" \
         "$CLAUDE/scripts/extract-imports.py" \
         "$CLAUDE/scripts/register-files.py" \
         "$CLAUDE/hooks/rtk-rewrite.sh"

# ── Generate settings.json with correct HOME path ────────────────────────────
if [ -f "$CLAUDE/settings.json" ]; then
  echo "settings.json exists — skipping (delete to regenerate)"
else
  sed "s|__HOME__|$HOME|g" "$DOTFILES/settings.template.json" > "$CLAUDE/settings.json"
  echo "Created settings.json"
fi

# ── Initialize fresh file-map.db (device-local, not synced) ──────────────────
if [ ! -f "$CLAUDE/file-map.db" ]; then
  sqlite3 "$CLAUDE/file-map.db" < "$DOTFILES/schema.sql"
  echo "Created fresh file-map.db"
else
  echo "file-map.db exists — skipping"
fi

echo ""
echo "Done. Claude config bootstrapped at $CLAUDE"
echo "Next: install rtk (cargo install rtk), then cd into any project and run /init-project"
