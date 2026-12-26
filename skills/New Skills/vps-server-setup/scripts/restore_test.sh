#!/usr/bin/env bash
# restore_test.sh: runs on YOUR LAPTOP. Proves that a backup restores, using a throwaway
# Postgres container. The live server and your real data are not touched.
#   restore_test.sh                  test the newest dump in LOCAL_DIR
#   restore_test.sh path/to/x.dump   test one dump
# Set PG_IMAGE to the SAME major version as production (for example postgres:16.4-alpine).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE/backup.conf" ] && . "$HERE/backup.conf"
: "${LOCAL_DIR:=$HOME/backups/app}"; : "${PG_IMAGE:=postgres:16.4-alpine}"; : "${MIN_TABLES:=1}"

die() { echo "FAIL  $*" >&2; exit 1; }
DUMP="${1:-$(ls -1 "$LOCAL_DIR"/db-*.dump 2>/dev/null | sort | tail -n1 || true)}"
[ -n "$DUMP" ] && [ -s "$DUMP" ] || die "no dump to test (looked in $LOCAL_DIR)"
command -v docker >/dev/null 2>&1 || die "docker is needed on this laptop"

NAME="restore-test-$$"
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "$NAME" -e POSTGRES_HOST_AUTH_METHOD=trust "$PG_IMAGE" >/dev/null
for _ in $(seq 1 60); do
  docker exec "$NAME" pg_isready -U postgres >/dev/null 2>&1 && break
  sleep 1
done
docker exec "$NAME" createdb -U postgres restored
docker cp "$DUMP" "$NAME:/tmp/restore.dump"
docker exec "$NAME" pg_restore -U postgres -d restored --no-owner /tmp/restore.dump \
  || die "pg_restore failed for $(basename "$DUMP")"
tables=$(docker exec "$NAME" psql -U postgres -d restored -tAc \
  "select count(*) from information_schema.tables where table_schema='public'" | tr -d '[:space:]')
[ "${tables:-0}" -ge "$MIN_TABLES" ] || die "restore gave $tables public tables (need at least $MIN_TABLES)"
echo "PASS  $(basename "$DUMP") restores into $PG_IMAGE: $tables public tables"
echo "      Record the date in your notes: $(date -u +%F)"
