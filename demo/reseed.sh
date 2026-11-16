#!/usr/bin/env bash
# Rebuild the demo database from scratch: the real schema files, then the
# made-up household. Safe to run at any time, and run nightly by
# genkan-demo-reseed.timer so the six weeks of history never go stale and
# anything a visitor changed on the demo is put back.
#
# It only ever talks to the demo container. There is no path from here to the
# household's own database: the connection is `docker compose exec` into
# genkan-demo-db, which has its own volume on its own network.
set -euo pipefail
cd "$(dirname "$0")"
# SUPERUSER PATH for this script, deliberately, and safely. (The servers do not
# use it: see the roles below.) This script drops and recreates the
# public schema and reloads every schema file, which is owner work that the
# household's restricted kids_agent role cannot and must not be able to do. It
# is safe because the target is genkan-demo-db: a throwaway container, on its
# own network, with its own volume, holding a made-up family. There is no route
# from here to the household database, and no household value is ever passed in.

# The schema goes through config/db/load.sh itself, the executable copy of the
# load order. This script used to keep its own list, and by 2026-10-17 it had
# fallen two files and grants.sql behind, so the demo had no kids_portal role
# and no watch tables. One list cannot drift from itself.
# By container name rather than `docker compose exec demo-db`, which can only
# ever mean the live demo: test/demo-test.sh points this at a throwaway one.
DEMO_DB_CONTAINER="${DEMO_DB_CONTAINER:-genkan-demo-db}"
PSQL=(docker exec -i "$DEMO_DB_CONTAINER" psql -v ON_ERROR_STOP=1 -U postgres -d genkan_demo)

echo "==> waiting for the demo database"
for _ in $(seq 1 60); do
  if docker exec "$DEMO_DB_CONTAINER" pg_isready -U postgres -d genkan_demo >/dev/null 2>&1; then break; fi
  sleep 2
done

# The schema files end in GRANT ... TO kids_app, so the role has to exist first.
"${PSQL[@]}" -q -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='kids_app') THEN CREATE ROLE kids_app; END IF; END \$\$;" </dev/null
"${PSQL[@]}" -q -c "ALTER DATABASE genkan_demo SET timezone = 'Pacific/Auckland';" </dev/null

# Start from nothing every time. The schema files are idempotent individually,
# but the whole SET is not re-runnable on a database that already has them:
# schema-people.sql does CREATE OR REPLACE VIEW people, and schema-roles.sql has
# since widened that view, so the second pass fails with "cannot drop columns
# from view". A household box loads them once and never hits it. The demo
# reloads them nightly, so it wipes first. Nothing of value lives here.
echo "==> empty database"
"${PSQL[@]}" -q -c "DROP SCHEMA IF EXISTS public CASCADE; CREATE SCHEMA public;
  GRANT ALL ON SCHEMA public TO postgres; GRANT USAGE ON SCHEMA public TO kids_app;" </dev/null

echo "==> schema"
bash ../config/db/load.sh genkan_demo "$DEMO_DB_CONTAINER" | sed 's/^/  /'

# The demo's two servers log in as the household's own roles, never as
# postgres: kids_app for the dashboard, kids_portal for the portal, each with
# exactly the rights grants.sql gives it at home. A visitor who found a way to
# make either run SQL of their choosing gets those rights and no more: no
# COPY ... TO PROGRAM, no reading files, no other database. The password is
# public and so is everything behind it; the network is the demo's own.
"${PSQL[@]}" -q -c "ALTER ROLE kids_app LOGIN PASSWORD 'demo'; ALTER ROLE kids_portal LOGIN PASSWORD 'demo';" </dev/null

echo "==> demo household"
"${PSQL[@]}" < seed.sql
# The learning history (rounds, study visits, badges, the out-of-time child)
# sits in its own file so the family and its learning can change separately.
echo "==> demo learning history"
"${PSQL[@]}" < seed-learn.sql

echo "==> done"
