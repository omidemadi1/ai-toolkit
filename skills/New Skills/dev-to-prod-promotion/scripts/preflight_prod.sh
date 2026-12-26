#!/usr/bin/env bash
# Pre-launch checks for production.
# Usage: bash preflight_prod.sh [project_dir]
# Prints file names and key names only. Never prints secret values.
set -u
DIR="${1:-.}"
cd "$DIR" || { echo "FAIL  cannot open $DIR"; exit 1; }

fails=0; warns=0
pass() { echo "PASS  $*"; }
warn() { echo "WARN  $*"; warns=$((warns + 1)); }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

shopt -s nullglob
PROD=docker-compose.prod.yml

if [ ! -f "$PROD" ]; then
  fail "$PROD is missing"
  echo; echo "Result: $fails failure(s), $warns warning(s)"; exit 1
fi
pass "$PROD exists"

# 1. environment switch and log level
if grep -Eq 'APP_ENV[:=][[:space:]]*"?production' "$PROD" .env 2>/dev/null; then
  pass "APP_ENV is production"
else
  fail "APP_ENV is not set to production in $PROD or .env"
fi
if grep -Eq 'LOG_LEVEL[:=][[:space:]]*"?(error|warn)' "$PROD" .env 2>/dev/null; then
  pass "LOG_LEVEL is error or warn"
else
  warn "LOG_LEVEL is not error or warn"
fi

# 2. secrets referenced by the compose file
refs=$(grep -Eo '\./secrets/[A-Za-z0-9_.-]+\.txt' "$PROD" | sort -u || true)
if [ -z "$refs" ]; then
  warn "$PROD references no ./secrets/*.txt files"
fi
for f in $refs; do
  if [ ! -f "$f" ]; then fail "$f is referenced but missing on this host"; continue; fi
  mode=$(stat -c '%a' "$f" 2>/dev/null || stat -f '%Lp' "$f" 2>/dev/null)
  if [ "$mode" = "600" ]; then pass "$f is mode 600"; else fail "$f is mode $mode (run: chmod 600 $f)"; fi
  [ -s "$f" ] || fail "$f is empty"
  if grep -Eiq 'sk_test_|pk_test_|rk_test_|sandbox|localhost|changeme|replace_with|replace_me|your_key_here|todo|example\.com' "$f"; then
    fail "$f contains a dev or placeholder marker (value not shown)"
  fi
done

# 3. .env holds non-sensitive settings only
if [ -f .env ]; then
  keys=$(grep -E '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=' .env \
    | sed -E 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*).*/\1/' \
    | grep -Ei 'PASSWORD|SECRET|TOKEN|API_KEY|PRIVATE_KEY|CREDENTIAL' \
    | grep -Ev '_FILE$' || true)
  if [ -n "$keys" ]; then
    fail ".env has secret-looking keys (move the values into secrets/): $(echo $keys)"
  else
    pass ".env has no secret-looking keys"
  fi
fi

# 3b. credentials embedded in URLs (e.g. postgres://user:password@host)
for src in $(ls .env docker-compose*.y*ml compose*.y*ml 2>/dev/null | sort -u); do
  if grep -Eq '://[^/[:space:]@]*:[^/[:space:]@]+@' "$src"; then
    fail "$src has a URL with an embedded password; keep the password in secrets/ and build the URL at startup"
  fi
done

# 4. production compose file shape
# 4a. no development-only profile may ship. Rule is by profile name, not by image.
DEV_PROFILE_RE='(^|[-_])(dev|development|debug|local|test|tools|devtools)($|[-_])'
DATA_RE='(^|[-_])(db|database|postgres|postgresql|mysql|mariadb|redis|valkey|mongo|mongodb)($|[-_])'
AWKDIR=$(mktemp -d)
trap 'rm -rf "$AWKDIR"' EXIT

cat > "$AWKDIR/profiles.awk" <<'AWK'
# prints "service profile" for every profile name that matches re
BEGIN { insvc = 0; inprof = 0 }
/^[A-Za-z_]/ { insvc = ($0 ~ /^services:/); inprof = 0; next }
insvc && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { svc = $1; sub(/:$/, "", svc); inprof = 0; next }
insvc && /^    profiles:/ {
  line = $0; sub(/^    profiles:[[:space:]]*/, "", line)
  if (line ~ /\[/) {
    gsub(/[][",]/, " ", line)
    n = split(line, a, " ")
    for (i = 1; i <= n; i++) if (a[i] ~ re) print svc, a[i]
    inprof = 0
  } else { inprof = 1 }
  next
}
insvc && inprof && /^      - / {
  p = $0; sub(/^      - /, "", p); gsub(/["]/, "", p); gsub(/[ \t]/, "", p)
  if (p ~ re) print svc, p
  next
}
insvc && inprof && !/^      / { inprof = 0 }
AWK

profile_hits=$(awk -v re="$DEV_PROFILE_RE" -f "$AWKDIR/profiles.awk" "$PROD")
if [ -n "$profile_hits" ]; then
  while read -r svc prof; do
    fail "service '$svc' runs under development profile '$prof' in $PROD; development-only services must not ship"
  done <<< "$profile_hits"
else
  pass "no service runs under a development profile in $PROD"
fi
if [ -f .env ]; then
  env_profiles=$(grep -E '^[[:space:]]*COMPOSE_PROFILES[[:space:]]*=' .env | sed -E 's/^[^=]*=//' | tr -d "\"'" | tr ',' '\n')
  if echo "$env_profiles" | grep -Eq "$DEV_PROFILE_RE"; then
    fail ".env activates a development profile through COMPOSE_PROFILES"
  fi
fi

# 4b. data services may join internal networks only. A service with no networks: section
#     uses Compose's default network, which is not internal.
cat > "$AWKDIR/networks.awk" <<'AWK'
# prints NET <service> <network>, NONET <service>, and INTERNAL <network>
BEGIN { sec = ""; svc = ""; innet = 0; nsvc = 0 }
/^[A-Za-z_]/ { sec = $0; sub(/:.*/, "", sec); svc = ""; innet = 0; next }
sec == "networks" && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { nname = $1; sub(/:$/, "", nname); next }
sec == "networks" && /^    internal:[[:space:]]*true/ { internal[nname] = 1; next }
sec == "services" && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { svc = $1; sub(/:$/, "", svc); innet = 0; order[++nsvc] = svc; next }
sec == "services" && /^    networks:/ {
  line = $0; sub(/^    networks:[[:space:]]*/, "", line)
  seen[svc] = 1
  if (line ~ /\[/) {
    gsub(/[][",]/, " ", line); n = split(line, a, " ")
    for (i = 1; i <= n; i++) { print "NET", svc, a[i]; cnt[svc]++ }
    innet = 0
  } else { innet = 1 }
  next
}
sec == "services" && innet && /^      - / {
  p = $0; sub(/^      - /, "", p); gsub(/["]/, "", p); gsub(/[ \t]/, "", p)
  print "NET", svc, p; cnt[svc]++; next
}
sec == "services" && innet && /^      [A-Za-z0-9_.-]+:/ {
  n = $0; sub(/^      /, "", n); sub(/:.*/, "", n)
  print "NET", svc, n; cnt[svc]++; next
}
sec == "services" && innet && !/^      / { innet = 0 }
END {
  for (i = 1; i <= nsvc; i++) if (!seen[order[i]]) print "NONET", order[i]
  for (s in seen) if (cnt[s] == 0) print "UNREADABLE", s
  for (k in internal) print "INTERNAL", k
}
AWK

netout=$(awk -f "$AWKDIR/networks.awk" "$PROD")
internal_nets=$(grep '^INTERNAL ' <<<"$netout" | awk '{print $2}')
data_services=$( { grep -E '^(NET|NONET|UNREADABLE) ' <<<"$netout" | awk '{print $2}'; } | sort -u | grep -Ei "$DATA_RE" || true)
if [ -z "$data_services" ]; then
  pass "no data service found by name (db, postgres, redis and similar)"
fi
for svc in $data_services; do
  if grep -q "^UNREADABLE $svc\$" <<<"$netout"; then
    fail "cannot read the networks of data service '$svc'; write them as a list, [a, b], or a mapping of names"
  fi
  if grep -q "^NONET $svc\$" <<<"$netout"; then
    fail "data service '$svc' has no networks: section and would use the default network, which is not internal"
  fi
  for net in $(grep "^NET $svc " <<<"$netout" | awk '{print $3}'); do
    if ! grep -qx -- "$net" <<<"$internal_nets"; then
      fail "data service '$svc' joins network '$net', which is not internal: true"
    else
      pass "data service '$svc' is on internal network '$net'"
    fi
  done
done
if grep -Eq 'image:[^#]*:latest' "$PROD"; then fail "$PROD uses :latest; pin every image"; fi
if grep -Ev '^[[:space:]]*#' "$PROD" | grep -q '<'; then fail "$PROD still contains a <placeholder>"; fi
if grep -Eq '^[[:space:]]*healthcheck:' "$PROD"; then pass "healthchecks defined"; else warn "no healthcheck defined"; fi
if grep -Eq '^[[:space:]]*restart:' "$PROD"; then pass "restart policy set"; else warn "no restart policy set"; fi

exposed=$(awk '
  /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { svc=$1; sub(/:$/, "", svc) }
  /^    ports:/ { print svc }
' "$PROD")
for svc in $exposed; do
  case "$svc" in
    db|postgres|mysql|mariadb|redis|valkey|mongo|mongodb|*db*|*redis*)
      fail "service '$svc' publishes ports to the host; data services must not" ;;
    caddy|*proxy*)
      pass "service '$svc' publishes ports (reverse proxy, expected)" ;;
    *)
      warn "service '$svc' publishes ports; confirm it should be public (usually only the reverse proxy)" ;;
  esac
done

# 5. ignore files and git
for ig in .gitignore .dockerignore; do
  if [ -f "$ig" ] && grep -Eq '^/?secrets(/[^[:space:]]*)?$' "$ig"; then
    pass "$ig ignores secrets/"
  else
    fail "$ig does not list secrets/"
  fi
done
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if [ -n "$(git ls-files secrets 2>/dev/null)" ]; then
    fail "secrets/ files are tracked by git; untrack them (git rm --cached) and rotate the values"
  else
    pass "no secrets/ files tracked by git"
  fi
  if [ -n "$(git log --all --oneline -- secrets 2>/dev/null | head -1)" ]; then
    warn "secrets/ appears in git history; rotate any real value that was ever committed"
  fi
else
  warn "not a git repository; git checks skipped"
fi

echo
echo "Result: $fails failure(s), $warns warning(s)"
shopt -u nullglob
[ "$fails" -eq 0 ]
