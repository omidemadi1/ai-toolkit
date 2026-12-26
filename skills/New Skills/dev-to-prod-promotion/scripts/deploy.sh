#!/usr/bin/env bash
# deploy.sh: deploy one release (one commit SHA) of one or more app services, with a database
# backup, a migration, a health gate on every service, and automatic rollback.
#
# Usage (run in the project folder on the server):
#   ./scripts/deploy.sh <tag>       deploy <tag>, a commit SHA or release tag
#   ./scripts/deploy.sh --rollback  switch back to the previous tag
#
# Settings in deploy.conf (non-sensitive; never put secrets here):
#   SERVICES="web api"              app services built from this release; all share one tag
#   MIGRATE_SERVICE=api             service whose image runs the migration (default: first in SERVICES)
#   MIGRATE_CMD="npm run migrate"   leave empty when there are no migrations
#   COMPOSE_FILE=docker-compose.prod.yml   HEALTH_TIMEOUT=120   HEALTH_INTERVAL=5
#   DB_USER=app_user  DB_NAME=app_prod  BACKUP_DIR=$HOME/backups  BACKUP_CMD=""
#
# State: deploy-state/current.tag and deploy-state/previous.tag. Audit trail: deploy.log.
# Every service needs a healthcheck in the compose file; a service without one never reports healthy.
set -euo pipefail

cd "${PROJECT_DIR:-$(pwd)}"
[ -f deploy.conf ] && . ./deploy.conf

COMPOSE_FILE="${COMPOSE_FILE:-docker-compose.prod.yml}"
SERVICES="${SERVICES:-app}"
MIGRATE_SERVICE="${MIGRATE_SERVICE:-${SERVICES%% *}}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-120}"
HEALTH_INTERVAL="${HEALTH_INTERVAL:-5}"
MIGRATE_CMD="${MIGRATE_CMD:-}"
DB_USER="${DB_USER:-app_user}"
DB_NAME="${DB_NAME:-app_prod}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/backups}"
BACKUP_CMD="${BACKUP_CMD:-}"
STATE=deploy-state
BACKUP_FILE=""

log()  { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a deploy.log; }
die()  { log "ERROR $*"; exit 1; }
dc()   { docker compose -f "$COMPOSE_FILE" "$@"; }
read_state()  { cat "$STATE/$1" 2>/dev/null || true; }
write_state() { mkdir -p "$STATE"; printf '%s\n' "$2" > "$STATE/$1"; }

# wait_one <service>: 0 when healthy, 1 when unhealthy or timed out
wait_one() {
  local svc="$1" deadline cid status
  deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    cid=$(dc ps -q "$svc" | head -n1 || true)
    if [ -n "$cid" ]; then
      status=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || echo unknown)
      case "$status" in
        healthy)   return 0 ;;
        unhealthy) return 1 ;;
      esac
    fi
    sleep "$HEALTH_INTERVAL"
  done
  return 1
}

# wait_all: every service in SERVICES must be healthy
wait_all() {
  local svc
  for svc in $SERVICES; do
    if ! wait_one "$svc"; then log "not healthy: $svc"; return 1; fi
  done
  return 0
}

backup_db() {
  mkdir -p "$BACKUP_DIR"
  local file="$BACKUP_DIR/db-$(date -u +%Y%m%d-%H%M%S)-$$.dump"
  if [ -n "$BACKUP_CMD" ]; then
    sh -c "$BACKUP_CMD" > "$file" || return 1
  else
    dc exec -T db pg_dump -U "$DB_USER" -d "$DB_NAME" -Fc > "$file" || return 1
  fi
  [ -s "$file" ] || return 1
  BACKUP_FILE="$file"
  log "backup ok file=$file"
}

deploy() {
  local new="$1" cur
  [ -n "$new" ] || die "no tag given. usage: deploy.sh <tag> | --rollback"
  [ -f "$COMPOSE_FILE" ] || die "$COMPOSE_FILE not found"
  cur=$(read_state current.tag)
  [ "$new" = "$cur" ] && die "tag $new is already running"
  log "deploy start tag=$new services='$SERVICES' running=${cur:-none}"

  export APP_TAG="$new"
  dc pull $SERVICES 2>/dev/null || log "pull skipped; using local images for $new"

  if [ -n "$MIGRATE_CMD" ]; then
    backup_db || die "backup failed; nothing was changed"
    if ! dc run --rm "$MIGRATE_SERVICE" $MIGRATE_CMD; then
      die "migration failed; new version NOT started; backup at $BACKUP_FILE"
    fi
    log "migration ok (via $MIGRATE_SERVICE)"
  else
    log "no MIGRATE_CMD; skipping migration"
  fi

  dc up -d $SERVICES || die "compose up failed for tag=$new"

  if wait_all; then
    if [ -n "$cur" ]; then write_state previous.tag "$cur"; fi
    write_state current.tag "$new"
    log "deploy ok tag=$new services='$SERVICES' previous=${cur:-none}${BACKUP_FILE:+ backup=$BACKUP_FILE}"
    return 0
  fi

  log "health check failed for tag=$new within ${HEALTH_TIMEOUT}s"
  if [ -n "$cur" ]; then
    log "auto-rollback to tag=$cur"
    export APP_TAG="$cur"
    dc up -d $SERVICES || true
    if wait_all; then
      log "rollback ok tag=$cur"
    else
      log "ROLLBACK UNHEALTHY tag=$cur; check logs now: docker compose -f $COMPOSE_FILE logs"
    fi
  else
    log "no previous tag to return to; check logs: docker compose -f $COMPOSE_FILE logs"
  fi
  if [ -n "$MIGRATE_CMD" ]; then
    log "NOTE: the migration ran and data was NOT restored automatically; restore $BACKUP_FILE only if needed"
  fi
  die "deploy failed tag=$new status=rolled-back"
}

manual_rollback() {
  local prev cur
  prev=$(read_state previous.tag)
  cur=$(read_state current.tag)
  [ -n "$prev" ] || die "no previous tag recorded; nothing to roll back to"
  log "manual rollback start tag=$prev (from ${cur:-none})"
  export APP_TAG="$prev"
  dc up -d $SERVICES || die "compose up failed for tag=$prev"
  wait_all || die "rollback target tag=$prev is unhealthy; check logs"
  write_state current.tag "$prev"
  write_state previous.tag "${cur:-}"
  log "rollback ok tag=$prev"
}

case "${1:-}" in
  --rollback)   manual_rollback ;;
  ""|-h|--help) sed -n '2,15p' "$0"; exit 0 ;;
  *)            deploy "$1" ;;
esac
