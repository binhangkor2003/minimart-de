#!/usr/bin/env bash
set -euo pipefail

# always run from repo root
cd "$(dirname "$0")/.."

set -a; source .env; set +a

if docker container inspect minimart-pg >/dev/null 2>&1; then
  echo "Container minimart-pg exists -> starting it"
  docker start minimart-pg >/dev/null
else
  echo "Container minimart-pg not found -> creating it"
  docker run -d --name minimart-pg \
    --env-file .env \
    -p "${POSTGRES_PORT}:5432" \
    -v minimart_pgdata:/var/lib/postgresql/data \
    postgres:16 >/dev/null
fi

# -h localhost forces TCP, which skips the temporary socket-only server used during init
MAX_TRIES=30
TRIES=0
until docker exec minimart-pg pg_isready -h localhost -U "$POSTGRES_USER" >/dev/null 2>&1; do
  TRIES=$((TRIES + 1))
  if [ "$TRIES" -ge "$MAX_TRIES" ]; then
    echo "Postgres not ready after ${MAX_TRIES} attempts. Last 20 log lines:" >&2
    docker logs --tail 20 minimart-pg >&2
    exit 1
  fi
  echo "Waiting for Postgres... (${TRIES}/${MAX_TRIES})"
  sleep 1
done