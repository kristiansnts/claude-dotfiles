#!/usr/bin/env bash
# init-project.sh — Register a project in file-map.db and detect metadata.
# Usage: cd /path/to/project && ~/.claude/scripts/init-project.sh [--rescan]
# Outputs: project_id, name, stack, entry, data — then CLAUDE.md generation is
# handled by the /init-project skill (Claude). Use --rescan to skip CLAUDE.md guard.

DB="$HOME/.claude/file-map.db"
PROJECT_PATH="$(pwd)"
RESCAN=0
[[ "$1" == "--rescan" ]] && RESCAN=1

# Guard: don't overwrite CLAUDE.md unless --rescan
if [ -f "$PROJECT_PATH/CLAUDE.md" ] && [ "$RESCAN" -eq 0 ]; then
  echo "EXISTS"   # signal to skill that CLAUDE.md already exists
fi

# ── Auto-detect project name ─────────────────────────────────────────────────
if [ -f "package.json" ]; then
  PROJECT_NAME=$(python3 -c "import json,sys; d=json.load(open('package.json')); print(d.get('name',''))" 2>/dev/null)
fi
if [ -z "$PROJECT_NAME" ] && [ -f "pyproject.toml" ]; then
  PROJECT_NAME=$(grep '^name' pyproject.toml | head -1 | sed 's/name *= *"\(.*\)"/\1/')
fi
if [ -z "$PROJECT_NAME" ] && [ -f "Cargo.toml" ]; then
  PROJECT_NAME=$(grep '^name' Cargo.toml | head -1 | sed 's/name *= *"\(.*\)"/\1/')
fi
if [ -z "$PROJECT_NAME" ] && [ -f "go.mod" ]; then
  PROJECT_NAME=$(head -1 go.mod | awk '{print $2}' | sed 's|.*/||')
fi
PROJECT_NAME="${PROJECT_NAME:-$(basename "$PROJECT_PATH")}"

# ── Auto-detect stack ─────────────────────────────────────────────────────────
STACK_PARTS=()

detect_js_stack() {
  if [ ! -f "package.json" ]; then return; fi
  DEPS=$(python3 -c "
import json, sys
d = json.load(open('package.json'))
all_deps = {**d.get('dependencies',{}), **d.get('devDependencies',{})}
print(' '.join(all_deps.keys()))
" 2>/dev/null)

  has() { echo "$DEPS" | grep -qw "$1"; }

  # Language
  if has typescript; then STACK_PARTS+=("TypeScript"); else STACK_PARTS+=("JavaScript"); fi

  # Runtime / meta-framework (order matters — most specific first)
  has next       && STACK_PARTS+=("Next.js")
  has nuxt       && STACK_PARTS+=("Nuxt")
  has remix      && STACK_PARTS+=("Remix")
  has @sveltejs/kit && STACK_PARTS+=("SvelteKit")
  has gatsby     && STACK_PARTS+=("Gatsby")
  has astro      && STACK_PARTS+=("Astro")

  # UI framework
  has react      && ! has next && ! has remix && STACK_PARTS+=("React")
  has vue        && ! has nuxt  && STACK_PARTS+=("Vue")
  has svelte     && ! has @sveltejs/kit && STACK_PARTS+=("Svelte")
  has solid-js   && STACK_PARTS+=("SolidJS")

  # Build / bundler
  has vite       && STACK_PARTS+=("Vite")
  has webpack    && STACK_PARTS+=("Webpack")
  has esbuild    && STACK_PARTS+=("esbuild")
  has turbo      && STACK_PARTS+=("Turborepo")

  # CSS
  has tailwindcss && STACK_PARTS+=("Tailwind")
  has styled-components && STACK_PARTS+=("styled-components")

  # Backend
  has express    && STACK_PARTS+=("Express")
  has fastify    && STACK_PARTS+=("Fastify")
  has hono       && STACK_PARTS+=("Hono")
  has koa        && STACK_PARTS+=("Koa")
  has nestjs     && STACK_PARTS+=("NestJS")

  # State
  has @reduxjs/toolkit && STACK_PARTS+=("Redux Toolkit")
  has zustand    && STACK_PARTS+=("Zustand")
  has jotai      && STACK_PARTS+=("Jotai")
  has @tanstack/react-query && STACK_PARTS+=("TanStack Query")
}

detect_python_stack() {
  PYFILE=""
  [ -f "requirements.txt" ] && PYFILE="requirements.txt"
  [ -f "pyproject.toml" ]   && PYFILE="pyproject.toml"
  [ -z "$PYFILE" ] && return

  STACK_PARTS+=("Python")
  grep -qi fastapi  "$PYFILE" && STACK_PARTS+=("FastAPI")
  grep -qi django   "$PYFILE" && STACK_PARTS+=("Django")
  grep -qi flask    "$PYFILE" && STACK_PARTS+=("Flask")
  grep -qi sqlalchemy "$PYFILE" && STACK_PARTS+=("SQLAlchemy")
  grep -qi pydantic "$PYFILE" && STACK_PARTS+=("Pydantic")
}

detect_go_stack() {
  [ -f "go.mod" ] || return
  STACK_PARTS+=("Go")
  grep -q gin-gonic  go.mod && STACK_PARTS+=("Gin")
  grep -q labstack/echo go.mod && STACK_PARTS+=("Echo")
  grep -q gofiber    go.mod && STACK_PARTS+=("Fiber")
  grep -q gorm       go.mod && STACK_PARTS+=("GORM")
}

detect_rust_stack() {
  [ -f "Cargo.toml" ] || return
  STACK_PARTS+=("Rust")
  grep -q axum       Cargo.toml && STACK_PARTS+=("Axum")
  grep -q actix-web  Cargo.toml && STACK_PARTS+=("Actix-web")
  grep -q rocket     Cargo.toml && STACK_PARTS+=("Rocket")
  grep -q tokio      Cargo.toml && STACK_PARTS+=("Tokio")
}

detect_js_stack
detect_python_stack
detect_go_stack
detect_rust_stack

# Fallback
if [ ${#STACK_PARTS[@]} -eq 0 ]; then
  STACK_PARTS+=("Unknown — fill in manually")
fi

STACK=$(printf '%s, ' "${STACK_PARTS[@]}"); STACK="${STACK%, }"

# ── Auto-detect entry points ──────────────────────────────────────────────────
ENTRY_PARTS=()

if [ -f "package.json" ]; then
  MAIN=$(python3 -c "
import json
d = json.load(open('package.json'))
scripts = d.get('scripts', {})
for k in ['dev','start','serve']:
    if k in scripts: print(f'\`npm run {k}\` → ' + scripts[k]); break
" 2>/dev/null)
  [ -n "$MAIN" ] && ENTRY_PARTS+=("$MAIN")
fi

for f in src/main.ts src/main.tsx src/index.ts src/index.tsx src/App.tsx \
          app/main.py main.py server/index.ts server/index.js \
          cmd/main.go main.go src/main.rs; do
  [ -f "$f" ] && ENTRY_PARTS+=("$f")
done

if [ ${#ENTRY_PARTS[@]} -eq 0 ]; then
  ENTRY_PARTS+=("Unknown — fill in manually")
fi
ENTRY=$(printf '%s, ' "${ENTRY_PARTS[@]}"); ENTRY="${ENTRY%, }"

# ── Auto-detect data layer ────────────────────────────────────────────────────
DATA_PARTS=()

detect_data_js() {
  [ -f "package.json" ] || return
  DEPS=$(python3 -c "
import json
d=json.load(open('package.json'))
print(' '.join({**d.get('dependencies',{}),**d.get('devDependencies',{})}.keys()))
" 2>/dev/null)
  has() { echo "$DEPS" | grep -qw "$1"; }

  has prisma           && DATA_PARTS+=("Prisma ORM")
  has drizzle-orm      && DATA_PARTS+=("Drizzle ORM")
  has typeorm          && DATA_PARTS+=("TypeORM")
  has sequelize        && DATA_PARTS+=("Sequelize")
  has mongoose         && DATA_PARTS+=("Mongoose (MongoDB)")
  has pg               && DATA_PARTS+=("PostgreSQL (pg)")
  has mysql2           && DATA_PARTS+=("MySQL")
  has better-sqlite3   && DATA_PARTS+=("SQLite (better-sqlite3)")
  has sqlite3          && DATA_PARTS+=("SQLite")
  has @supabase/supabase-js && DATA_PARTS+=("Supabase")
  has firebase         && DATA_PARTS+=("Firebase")
  has redis            && DATA_PARTS+=("Redis")
  has ioredis          && DATA_PARTS+=("Redis (ioredis)")
}

detect_data_python() {
  PYFILE=""
  [ -f "requirements.txt" ] && PYFILE="requirements.txt"
  [ -f "pyproject.toml" ]   && PYFILE="pyproject.toml"
  [ -z "$PYFILE" ] && return

  grep -qi psycopg    "$PYFILE" && DATA_PARTS+=("PostgreSQL (psycopg)")
  grep -qi pymongo    "$PYFILE" && DATA_PARTS+=("MongoDB (pymongo)")
  grep -qi redis      "$PYFILE" && DATA_PARTS+=("Redis")
  grep -qi sqlalchemy "$PYFILE" && DATA_PARTS+=("SQLAlchemy")
}

detect_data_js
detect_data_python

# Check for local flat-file patterns
if [ -d "server/data" ] || [ -d "data" ]; then DATA_PARTS+=("JSON file storage"); fi

if [ ${#DATA_PARTS[@]} -eq 0 ]; then
  DATA_PARTS+=("Unknown — fill in manually")
fi
DATA=$(printf '%s, ' "${DATA_PARTS[@]}"); DATA="${DATA%, }"

# ── Register in file-map.db ───────────────────────────────────────────────────
sqlite3 "$DB" "
INSERT INTO projects (path) VALUES ('$PROJECT_PATH')
ON CONFLICT(path) DO NOTHING;
"
PROJECT_ID=$(sqlite3 "$DB" "SELECT id FROM projects WHERE path = '$PROJECT_PATH';")

# ── Output structured result for the skill to consume ────────────────────────
echo "PROJECT_ID=$PROJECT_ID"
echo "PROJECT_NAME=$PROJECT_NAME"
echo "PROJECT_PATH=$PROJECT_PATH"
echo "STACK=$STACK"
echo "ENTRY=$ENTRY"
echo "DATA=$DATA"
