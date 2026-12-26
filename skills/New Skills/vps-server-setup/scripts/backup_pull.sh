#!/usr/bin/env bash
# backup_pull.sh: runs on YOUR LAPTOP. Pulls a database dump from the VPS and keeps it locally.
# The server stores no backup credentials and cannot reach your laptop.
#
#   backup_pull.sh run      take a backup now (dump, config snapshot, optional encrypted secrets)
#   backup_pull.sh status   report how old the newest backup is
#
# Config: backup.conf next to this script, or environment variables:
#   VPS_HOST=203.0.113.10          VPS_USER=deploy       SSH_KEY=$HOME/.ssh/vps_backup_key
#   APP_DIR=/srv/app               COMPOSE_FILE=docker-compose.prod.yml   DB_SERVICE=db
#   DB_USER=app_user               DB_NAME=app_prod
#   LOCAL_DIR=$HOME/backups/myapp  KEEP_COUNT=30   STALE_HOURS=36
#   INCLUDE_SECRETS=0              AGE_RECIPIENT=age1...   (required when INCLUDE_SECRETS=1)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE/backup.conf" ] && . "$HERE/backup.conf"
: "${VPS_USER:=deploy}"; : "${APP_DIR:=/srv/app}"; : "${COMPOSE_FILE:=docker-compose.prod.yml}"
: "${DB_SERVICE:=db}"; : "${DB_USER:=app_user}"; : "${DB_NAME:=app_prod}"
: "${LOCAL_DIR:=$HOME/backups/app}"; : "${KEEP_COUNT:=30}"; : "${INCLUDE_SECRETS:=0}"; : "${STALE_HOURS:=36}"

die()  { echo "STOP  $*" >&2; exit 1; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOCAL_DIR/backup.log"; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing tool on this laptop: $1"; }
[ -n "${VPS_HOST:-}" ] || die "set VPS_HOST (in backup.conf or the environment)"

ssh_vps() {
  local opts=(-o BatchMode=yes -o ConnectTimeout=15)
  if [ -n "${SSH_KEY:-}" ]; then opts+=(-i "$SSH_KEY"); fi
  ssh "${opts[@]}" "$VPS_USER@$VPS_HOST" "$@"
}
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi; }
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }

snapshot_config() { # $1 = timestamp
  local out="$LOCAL_DIR/config-$1.tar.gz" remote
  remote="cd $APP_DIR && files= && for f in $COMPOSE_FILE Caddyfile deploy.conf .env; do if [ -f \"\$f\" ]; then files=\"\$files \$f\"; fi; done && tar -czf - \$files"
  if ! ssh_vps "$remote" > "$out.partial"; then rm -f "$out.partial"; die "config snapshot failed"; fi
  [ -s "$out.partial" ] || { rm -f "$out.partial"; die "config snapshot is empty"; }
  mv "$out.partial" "$out"
  log "config ok: $(basename "$out")"
}

snapshot_secrets() { # $1 = timestamp. Secrets are only ever written encrypted.
  local out="$LOCAL_DIR/secrets-$1.tar.age"
  [ -n "${AGE_RECIPIENT:-}" ] || die "INCLUDE_SECRETS=1 needs AGE_RECIPIENT (the public key from age-keygen)"
  need age
  if ! ssh_vps "cd $APP_DIR && tar -cf - secrets" | age -r "$AGE_RECIPIENT" -o "$out.partial"; then
    rm -f "$out.partial"; die "secrets snapshot failed"
  fi
  [ -s "$out.partial" ] || { rm -f "$out.partial"; die "encrypted secrets came out empty"; }
  mv "$out.partial" "$out"
  log "secrets ok (encrypted): $(basename "$out")"
}

prune() {
  local old=() f ts n=0
  while IFS= read -r f; do
    n=$((n + 1))
    if [ "$n" -gt "$KEEP_COUNT" ]; then old+=("$f"); fi
  done < <(ls -1 "$LOCAL_DIR"/db-*.dump 2>/dev/null | sort -r || true)
  for f in "${old[@]+"${old[@]}"}"; do
    ts=$(basename "$f" .dump); ts=${ts#db-}
    rm -f "$f" "$f.sha256" "$LOCAL_DIR/config-$ts.tar.gz" "$LOCAL_DIR/secrets-$ts.tar.age"
    log "pruned backup $ts (keeping the newest $KEEP_COUNT)"
  done
}

cmd_run() {
  need ssh
  if [ "$INCLUDE_SECRETS" = 1 ]; then
    [ -n "${AGE_RECIPIENT:-}" ] || die "INCLUDE_SECRETS=1 needs AGE_RECIPIENT; nothing was done"
    need age
  fi
  mkdir -p "$LOCAL_DIR"
  local ts base final part
  ts=$(date -u +%Y%m%d-%H%M%S)
  base="db-$ts.dump"; final="$LOCAL_DIR/$base"; part="$LOCAL_DIR/.$base.partial"
  log "backup start from $VPS_HOST"
  if ! ssh_vps "cd $APP_DIR && docker compose -f $COMPOSE_FILE exec -T $DB_SERVICE pg_dump -U $DB_USER -d $DB_NAME -Fc" > "$part"; then
    rm -f "$part"; die "pg_dump over SSH failed"
  fi
  [ -s "$part" ] || { rm -f "$part"; die "the dump is empty"; }
  if command -v pg_restore >/dev/null 2>&1; then
    pg_restore --list "$part" >/dev/null 2>&1 || { rm -f "$part"; die "pg_restore cannot read the dump"; }
  fi
  mv "$part" "$final"
  (cd "$LOCAL_DIR" && sha "$base" > "$base.sha256")
  log "database ok: $base"
  snapshot_config "$ts"
  if [ "$INCLUDE_SECRETS" = 1 ]; then snapshot_secrets "$ts"; fi
  prune
  log "backup done"
}

cmd_status() {
  local newest age_h
  newest=$(ls -1 "$LOCAL_DIR"/db-*.dump 2>/dev/null | sort | tail -n1 || true)
  [ -n "$newest" ] || { echo "WARN  no backups yet in $LOCAL_DIR"; exit 1; }
  age_h=$(( ( $(date +%s) - $(mtime "$newest") ) / 3600 ))
  if [ "$age_h" -gt "$STALE_HOURS" ]; then
    echo "WARN  newest backup is ${age_h}h old (limit ${STALE_HOURS}h): $(basename "$newest")"
    echo "      Your laptop may have been off. Run: backup_pull.sh run"
    exit 1
  fi
  echo "PASS  newest backup is ${age_h}h old: $(basename "$newest")"
  echo "      Prove it restores: restore_test.sh"
}

case "${1:-}" in
  run)    cmd_run ;;
  status) cmd_status ;;
  *) echo "usage: backup_pull.sh run | status"; exit 2 ;;
esac
