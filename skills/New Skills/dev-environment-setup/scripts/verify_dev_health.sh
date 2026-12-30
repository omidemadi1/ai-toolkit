#!/usr/bin/env bash
# verify_dev_health.sh: starts the dev stack from a cold start, then checks the running containers:
#   - every service is running and reports healthy (a service without a healthcheck fails)
#   - published ports are bound to 127.0.0.1 only (or 100.64.0.0/10 for non-DB/relay when ALLOW_TAILSCALE=1)
#   - no secret value from secrets/ appears in any container's environment
#   - no secret-looking key is set directly in a container's environment
#   - each container can read its secret files
#   - APP_ENV is development (when set), and LOG_LEVEL is set
#   - optional: HEALTH_URL answers with a 2xx status
#
#   bash verify_dev_health.sh            start the stack, then check it
#   bash verify_dev_health.sh --no-start check the stack that is already running
#
# Settings (environment variables, or verify.conf next to this script's project):
#   COMPOSE_FILE=docker-compose.dev.yml   WAIT_TIMEOUT=120   HEALTH_URL=http://127.0.0.1:3000/healthz
#   ALLOW_TAILSCALE=0   (set to 1 only if binding non-DB/relay ports directly to 100.64.0.0/10;
#                        not needed when using `tailscale serve`, which keeps ports on 127.0.0.1)
#
# Prints results only. It never prints a secret value or the contents of an environment.
set -u
[ -f verify.conf ] && . ./verify.conf
COMPOSE_FILE="${COMPOSE_FILE:-docker-compose.dev.yml}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-120}"
HEALTH_URL="${HEALTH_URL:-}"
ALLOW_TAILSCALE="${ALLOW_TAILSCALE:-0}"
START=1; [ "${1:-}" = "--no-start" ] && START=0
STRICT_RE='(^|_)(PASSWORD|PASSWD|PWD|SECRET|TOKEN|APIKEY|API_KEY|ACCESS_KEY|PRIVATE_KEY|CREDENTIAL|CREDENTIALS|CREDS|DSN|SIGNING_KEY|SALT|SESSION_KEY|CONNECTION_STRING)(_|$)'
DB_RELAY_RE='(^|[-_])(db|database|postgres|postgresql|mysql|mariadb|redis|valkey|mongo|mongodb|relay)([-_]|$)'
fails=0; warns=0
pass() { echo "PASS  $*"; }
warn() { echo "WARN  $*"; warns=$((warns + 1)); }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
dc()   { docker compose -f "$COMPOSE_FILE" "$@"; }
is_tailscale_ip() {
  local ip="$1" IFS=. a b c d
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  read -r a b c d <<<"$ip"
  (( 10#$a == 100 && 10#$b >= 64 && 10#$b <= 127 && 10#$c >= 0 && 10#$c <= 255 && 10#$d >= 0 && 10#$d <= 255 ))
}

if ! command -v docker >/dev/null 2>&1; then echo "FAIL  docker is not installed"; exit 2; fi
if [ ! -f "$COMPOSE_FILE" ]; then echo "FAIL  $COMPOSE_FILE not found"; exit 2; fi

if [ "$START" = 1 ]; then
  echo "== cold start"
  if dc up -d --wait --wait-timeout "$WAIT_TIMEOUT" >/dev/null 2>&1; then
    pass "stack started and reported healthy"
  else
    fail "stack did not reach healthy within ${WAIT_TIMEOUT}s; see: docker compose -f $COMPOSE_FILE logs --tail 50"
  fi
fi

# secret values, kept in memory only
secret_pairs=()
for f in secrets/*.txt; do
  [ -e "$f" ] || continue
  v=$(cat "$f" 2>/dev/null || true)
  [ -n "$v" ] && secret_pairs+=("$(basename "$f" .txt)|$v")
done

services=$(dc config --services 2>/dev/null || true)
if [ -z "$services" ]; then fail "no services found in $COMPOSE_FILE"; fi

for svc in $services; do
  echo "== service: $svc"
  cid=$(dc ps -q "$svc" 2>/dev/null | head -n1 || true)
  if [ -z "$cid" ]; then fail "$svc is not running"; continue; fi

  health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || echo unknown)
  case "$health" in
    healthy) pass "$svc is healthy" ;;
    none)    fail "$svc has no healthcheck; add one so this test can see it" ;;
    *)       fail "$svc health is '$health'" ;;
  esac

  ports=$(docker inspect -f '{{range $p, $b := .NetworkSettings.Ports}}{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}' "$cid" 2>/dev/null || true)
  badports=""
  used_ts=0
  allow_svc_ts=0
  svc_lower=$(tr '[:upper:]' '[:lower:]' <<<"$svc")
  if [ "$ALLOW_TAILSCALE" = 1 ] && ! [[ "$svc_lower" =~ $DB_RELAY_RE ]]; then
    allow_svc_ts=1
  fi
  for p in $ports; do
    case "$p" in
      127.0.0.1:*) ;;
      *)
        host_ip=${p%:*}
        if [ "$allow_svc_ts" = 1 ] && is_tailscale_ip "$host_ip"; then
          used_ts=1
        else
          badports="$badports $p"
        fi
        ;;
    esac
  done
  if [ -n "$badports" ]; then
    if [ "$ALLOW_TAILSCALE" = 1 ] && [ "$allow_svc_ts" = 0 ]; then
      fail "$svc (database/relay) publishes ports beyond 127.0.0.1:$badports"
    elif [ "$ALLOW_TAILSCALE" = 1 ]; then
      fail "$svc publishes ports beyond 127.0.0.1 or 100.64.0.0/10:$badports"
    else
      fail "$svc publishes ports beyond 127.0.0.1:$badports"
    fi
  elif [ -n "$ports" ] && [ "$used_ts" = 1 ]; then
    pass "$svc ports are local or tailscale only: $ports"
  elif [ -n "$ports" ]; then
    pass "$svc ports are local only: $ports"
  else
    pass "$svc publishes no ports"
  fi

  env=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$cid" 2>/dev/null || true)
  for pair in "${secret_pairs[@]+"${secret_pairs[@]}"}"; do
    name=${pair%%|*}; val=${pair#*|}
    if [ "${#val}" -ge 8 ] && grep -qF -- "$val" <<<"$env"; then
      fail "$svc environment contains the value of secrets/$name.txt (value not shown); pass it as ${name}_FILE instead"
    fi
  done
  keys=$(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' <<<"$env")
  leaked_keys=0
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    if echo "$k" | grep -Eq "$STRICT_RE" && ! echo "$k" | grep -Eq '_FILE$'; then
      fail "$svc environment sets secret-looking key $k; use ${k}_FILE"; leaked_keys=1
    fi
  done <<<"$keys"
  [ "$leaked_keys" = 0 ] && pass "$svc has no secret-looking keys in its environment"

  if out=$(docker exec "$cid" sh -c 'for f in /run/secrets/*; do [ -e "$f" ] || continue; [ -r "$f" ] || exit 1; done' 2>&1); then
    pass "$svc can read its secret files"
  elif grep -qiE 'executable file not found|no such file or directory|oci runtime exec failed' <<<"$out"; then
    warn "$svc has no shell, so secret readability was not checked"
  else
    fail "$svc cannot read its secret files; see the UID note in docker-compose-dev.md"
  fi

  appenv=$(sed -n 's/^APP_ENV=//p' <<<"$env" | head -n1)
  if [ -n "$appenv" ]; then
    if [ "$appenv" = development ]; then pass "$svc runs with APP_ENV=development"
    else fail "$svc runs with APP_ENV=$appenv in the dev stack"; fi
    if grep -q '^LOG_LEVEL=' <<<"$env"; then pass "$svc sets LOG_LEVEL"
    else warn "$svc does not set LOG_LEVEL; dev should use debug"; fi
  fi
done

if [ -n "$HEALTH_URL" ]; then
  if command -v curl >/dev/null 2>&1 && curl -fsS -m 5 -o /dev/null "$HEALTH_URL"; then
    pass "HEALTH_URL answers 2xx: $HEALTH_URL"
  else
    fail "HEALTH_URL did not answer 2xx: $HEALTH_URL"
  fi
fi

echo
echo "Result: $fails FAIL, $warns WARN"
[ "$fails" -eq 0 ]
