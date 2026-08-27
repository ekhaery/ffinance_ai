#!/usr/bin/env bash
# One-time setup of the local Supabase-compatible stack (Debian/Ubuntu).
#
#   PostgreSQL 15  -> localhost:5432  (db: ffinance)
#   PostgREST 16   -> 127.0.0.1:3001  (speaks the same REST dialect as Supabase)
#
# The Next.js app proxies /rest/v1/* to PostgREST, so supabase-js works
# unchanged. See docs/LOCAL_DATABASE.md.
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNTIME_DIR=${RUNTIME_DIR:-/opt/ffinance-local}
PGRST_VERSION=${PGRST_VERSION:-v16.2}
DB_NAME=${DB_NAME:-ffinance}
DB_PASS=${DB_PASS:-ffinance}

mkdir -p "$RUNTIME_DIR"

echo "==> Installing PostgreSQL"
if ! command -v pg_ctlcluster >/dev/null; then
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql postgresql-contrib
fi
pg_isready -q || pg_ctlcluster 15 main start

echo "==> Installing PostgREST $PGRST_VERSION"
if ! command -v postgrest >/dev/null; then
  tmp=$(mktemp -d)
  curl -sL -o "$tmp/pgrst.tar.xz" \
    "https://github.com/PostgREST/postgrest/releases/download/${PGRST_VERSION}/postgrest-${PGRST_VERSION}-linux-static-x86-64.tar.xz"
  tar xf "$tmp/pgrst.tar.xz" -C "$tmp"
  install -m 755 "$tmp/postgrest" /usr/local/bin/postgrest
  rm -rf "$tmp"
fi

echo "==> Creating roles and database"
# `authenticator` is the login role PostgREST connects as; it switches to
# `anon` for unauthenticated requests (the only role this app uses).
su postgres -c "psql -q -v ON_ERROR_STOP=0" <<SQL
create role authenticator login noinherit password '${DB_PASS}';
create role anon nologin;
grant anon to authenticator;
create database ${DB_NAME};
SQL

echo "==> Applying migrations"
for f in $(ls "$APP_DIR"/supabase/migrations/*.sql | sort); do
  su postgres -c "psql -q -v ON_ERROR_STOP=1 -d ${DB_NAME} -f '$f'"
done

echo "==> Seeding"
su postgres -c "psql -q -v ON_ERROR_STOP=1 -d ${DB_NAME} -f '$APP_DIR/supabase/seed.sql'"

# Migrations 20260531170000-210000 are UPDATEs against rows that seed.sql
# creates. Under migrate-then-seed ordering they are no-ops, so replay them
# to land the category colours and the Financial obligations -> Bills rename.
echo "==> Replaying data-only migrations"
for f in "$APP_DIR"/supabase/migrations/2026053117*.sql \
         "$APP_DIR"/supabase/migrations/2026053118*.sql \
         "$APP_DIR"/supabase/migrations/2026053119*.sql \
         "$APP_DIR"/supabase/migrations/2026053120*.sql \
         "$APP_DIR"/supabase/migrations/2026053121*.sql; do
  su postgres -c "psql -q -v ON_ERROR_STOP=1 -d ${DB_NAME} -f '$f'"
done

echo "==> Granting the anon role access"
su postgres -c "psql -q -v ON_ERROR_STOP=1 -d ${DB_NAME}" <<'SQL'
grant usage on schema public to anon;
grant all privileges on all tables in schema public to anon;
grant all privileges on all sequences in schema public to anon;
alter default privileges in schema public grant all on tables to anon;
alter default privileges in schema public grant all on sequences to anon;
SQL

echo "==> Generating JWT secret and anon key"
node -e '
const crypto = require("crypto");
const fs = require("fs");
const dir = process.argv[1];
const secret = crypto.randomBytes(48).toString("base64url");
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
const data = b64({alg: "HS256", typ: "JWT"}) + "." + b64({
  role: "anon",
  iss: "ffinance-local",
  iat: Math.floor(Date.now() / 1000),
  exp: Math.floor(Date.now() / 1000) + 60 * 60 * 24 * 3650,
});
const key = data + "." + crypto.createHmac("sha256", secret).update(data).digest("base64url");
fs.writeFileSync(dir + "/keys.env", `JWT_SECRET=${secret}\nANON_KEY=${key}\n`, {mode: 0o600});
' "$RUNTIME_DIR"

JWT_SECRET=$(grep '^JWT_SECRET=' "$RUNTIME_DIR/keys.env" | cut -d= -f2-)
ANON_KEY=$(grep '^ANON_KEY=' "$RUNTIME_DIR/keys.env" | cut -d= -f2-)

cat > "$RUNTIME_DIR/postgrest.conf" <<CONF
db-uri = "postgres://authenticator:${DB_PASS}@localhost:5432/${DB_NAME}"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "${JWT_SECRET}"
server-host = "127.0.0.1"
server-port = 3001
db-pool = 10
CONF
chmod 600 "$RUNTIME_DIR/postgrest.conf"

install -m 755 "$APP_DIR/scripts/local-db/start.sh" "$RUNTIME_DIR/start.sh"

cat > "$APP_DIR/.env.local" <<ENV
# Local stack: PostgREST (127.0.0.1:3001) reached via the app's /rest/v1 route.
# Leave NEXT_PUBLIC_SUPABASE_URL unset so the client uses its own origin.
NEXT_PUBLIC_SUPABASE_ANON_KEY=${ANON_KEY}
POSTGREST_URL=http://127.0.0.1:3001
ENV

echo
echo "Done. Build and start with:"
echo "  npm run build && $RUNTIME_DIR/start.sh"
