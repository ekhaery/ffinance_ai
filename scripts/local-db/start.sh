#!/usr/bin/env bash
# Boots the full local stack for ffinance_ai. Run under Zo's supervisord as
# program "finance" (stopasgroup/killasgroup are on, so the watchdog below
# dies with this script).
#
#   PostgreSQL 15  -> localhost:5432  (db: ffinance)
#   PostgREST 16   -> 127.0.0.1:3001  (Supabase-compatible REST API)
#   Next.js        -> 0.0.0.0:3000    (proxies /rest/v1/* to PostgREST)
set -uo pipefail

APP_DIR=/home/workspace/Project/ffinance_ai
LOG_DIR=/opt/ffinance-local
PGRST_TAG='postgrest /opt/ffinance-local/postgrest.conf'

start_pg() {
  pg_isready -q && return 0
  pg_ctlcluster 15 main start >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do pg_isready -q && return 0; sleep 1; done
  return 1
}

start_pgrst() {
  pgrep -f "$PGRST_TAG" >/dev/null && return 0
  nohup postgrest "$LOG_DIR/postgrest.conf" >> "$LOG_DIR/postgrest.log" 2>&1 &
  for _ in $(seq 1 30); do
    curl -sf -o /dev/null http://127.0.0.1:3001/ && return 0
    sleep 1
  done
  return 1
}

start_pg
start_pgrst

# Keep the data layer alive for as long as the app runs.
(
  while true; do
    sleep 10
    pg_isready -q || start_pg
    pgrep -f "$PGRST_TAG" >/dev/null || start_pgrst
  done
) &

cd "$APP_DIR"
exec npx next start -H 0.0.0.0 -p 3000
