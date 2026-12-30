#!/usr/bin/env bash
# check_dev_setup.sh: static checks of a project against the dev-environment rules.
#   bash check_dev_setup.sh [project_dir]
# Optional env:
#   ALLOW_TAILSCALE=1   also allow Tailscale CGNAT IPs (100.64.0.0/10) for non-DB/relay ports
#                       (not needed when using `tailscale serve`, which keeps ports on 127.0.0.1)
#   SKIP_HISTORY=1      skip shell-history scan
# Reads files only. Prints file names, line numbers, key names and rule names. It never prints
# a secret value or the matched text. Runtime checks (health, ports, live container environment)
# are in verify_dev_health.sh.
set -u
DIR="${1:-.}"
cd "$DIR" || { echo "FAIL  cannot open $DIR"; exit 1; }
fails=0; warns=0
pass() { echo "PASS  $*"; }
warn() { echo "WARN  $*"; warns=$((warns + 1)); }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
shopt -s nullglob

# Key names that almost always hold secrets. Matched as whole words (start/end or between _).
STRICT_RE='(^|_)(PASSWORD|PASSWD|PWD|SECRET|TOKEN|APIKEY|API_KEY|ACCESS_KEY|PRIVATE_KEY|CREDENTIAL|CREDENTIALS|CREDS|DSN|SIGNING_KEY|SALT|SESSION_KEY|CONNECTION_STRING)(_|$)'
# Key names that are sometimes secrets. Warn, so a person decides.
REVIEW_RE='(^|_)(AUTH|COOKIE|KEY|CERT|CERTIFICATE|WEBHOOK|LICENSE|ENDPOINT)(_|$)'
# Values that are live credentials or private keys. Never allowed in a dev project.
LIVE_PATTERNS=(
  'sk_live_[A-Za-z0-9]{8,}|live payment secret key'
  'rk_live_[A-Za-z0-9]{8,}|live payment restricted key'
  'AKIA[0-9A-Z]{16}|cloud access key ID'
  'gh[pousr]_[A-Za-z0-9]{36,}|GitHub token'
  'xox[abprs]-[A-Za-z0-9-]{10,}|Slack token'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----|private key block'
)

# ---- 1. secrets folder ----
if [ -d secrets ]; then
  pass "secrets/ exists"
  files=(secrets/*.txt)
  [ ${#files[@]} -eq 0 ] && warn "secrets/ has no .txt files"
  for f in "${files[@]}"; do
    mode=$(stat -c '%a' "$f" 2>/dev/null || stat -f '%Lp' "$f" 2>/dev/null)
    if [ "$mode" = "600" ]; then pass "$f is mode 600"; else fail "$f is mode $mode (run: chmod 600 $f)"; fi
    [ -s "$f" ] || warn "$f is empty"
    if grep -Eq '^[A-Z][A-Z0-9_]*=' "$f"; then warn "$f starts with KEY= ; it should hold only the value"; fi
  done
else
  fail "secrets/ directory is missing"
fi

# ---- 2. ignore files and git ----
for ig in .gitignore .dockerignore; do
  if [ -f "$ig" ] && grep -Eq '^/?secrets(/[^[:space:]]*)?$' "$ig"; then pass "$ig ignores secrets/"
  else fail "$ig does not list secrets/"; fi
done
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if [ -n "$(git ls-files secrets 2>/dev/null)" ]; then fail "secrets/ files are tracked by git; untrack them with git rm --cached"
  else pass "no secrets/ files tracked by git"; fi
fi

# ---- 3. live credentials anywhere in the project (names only) ----
scan() { # scan <file>...
  local entry re label f
  for entry in "${LIVE_PATTERNS[@]}"; do
    re="${entry%%|*}"; label="${entry#*|}"
    for f in "$@"; do
      if grep -Eq -- "$re" "$f" 2>/dev/null; then fail "$f contains a $label; dev must use sandbox or test credentials only"; fi
    done
  done
}
project_files=()
while IFS= read -r f; do project_files+=("$f"); done < <(find . -type f \
  -not -path './.git/*' -not -path '*/node_modules/*' -not -path '*/.venv/*' -not -path '*/venv/*' \
  -not -path '*/vendor/*' -not -path '*/dist/*' -not -path '*/build/*' -not -path '*/__pycache__/*' \
  -not -path './secrets/*' -not -name '*.png' -not -name '*.jpg' -not -name '*.lock' | sed 's|^\./||')
live_before=$fails
if [ ${#project_files[@]} -gt 0 ]; then scan "${project_files[@]}"; fi
if [ ${#files[@]} -gt 0 ]; then scan "${files[@]}"; fi
if [ "$fails" -eq "$live_before" ]; then pass "no live or private credentials found in project files"; fi

# URLs with credentials in source or config (not in secrets/): warn, since a test URL can be legitimate
for f in "${project_files[@]}"; do
  if grep -Eq '://[^/[:space:]@{}$()]*:[^/[:space:]@{}$()]+@' "$f" 2>/dev/null; then
    warn "$f has a URL with an embedded password; move the password to secrets/ and build the URL at startup"
  fi
done

# ---- 4. .env: non-sensitive settings only ----
if [ -f .env ]; then
  keys=$(grep -E '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=' .env | sed -E 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*).*/\1/')
  strict=$(echo "$keys" | grep -Ei "$STRICT_RE" | grep -Ev '_FILE$' || true)
  review=$(echo "$keys" | grep -Ei "$REVIEW_RE" | grep -Ev '_FILE$' || true)
  if [ -n "$strict" ]; then fail ".env has secret-looking keys (move the values into secrets/): $(echo $strict)"
  else pass ".env has no secret-looking keys"; fi
  [ -n "$review" ] && warn ".env has keys to review (secret or setting?): $(echo $review)"
else
  pass "no .env file (optional)"
fi

# ---- 5. compose files ----
for cf in docker-compose*.yml docker-compose*.yaml compose*.yml compose*.yaml; do
  [ -f "$cf" ] || continue
  pass "found $cf"
  # environment keys: strict names fail unless they point to a _FILE
  envkeys=$(grep -En '^[[:space:]]+[A-Z][A-Z0-9_]*:' "$cf" | sed -E 's/^([0-9]+):[[:space:]]*([A-Z][A-Z0-9_]*):.*/\1 \2/')
  while read -r ln key; do
    [ -n "${key:-}" ] || continue
    if echo "$key" | grep -Eq "$STRICT_RE" && ! echo "$key" | grep -Eq '_FILE$'; then
      fail "$cf:$ln sets $key in environment: (use ${key}_FILE and a secrets: entry)"
    elif echo "$key" | grep -Eq "$REVIEW_RE" && ! echo "$key" | grep -Eq '_FILE$'; then
      warn "$cf:$ln sets $key in environment: review whether it is a secret"
    fi
  done <<<"$envkeys"
  # published ports must be bound to 127.0.0.1 in dev (or 100.64.0.0/10 for non-DB/relay when ALLOW_TAILSCALE=1)
  allow_ts="${ALLOW_TAILSCALE:-0}"
  badports=$(awk -v allow_ts="$allow_ts" '
    function is_ts_ip(ip,   o, n, i) {
      n = split(ip, o, ".")
      if (n != 4) return 0
      for (i = 1; i <= 4; i++) {
        if (o[i] !~ /^[0-9]+$/) return 0
        if (o[i] + 0 < 0 || o[i] + 0 > 255) return 0
      }
      return (o[1] + 0 == 100 && o[2] + 0 >= 64 && o[2] + 0 <= 127)
    }
    function is_db_svc(name) {
      return (tolower(name) ~ /(^|[-_])(db|database|postgres|postgresql|mysql|mariadb|redis|valkey|mongo|mongodb|relay)([-_]|$)/)
    }
    function port_ok(entry, svc,   s, ip) {
      s = entry
      gsub(/^[[:space:]"'\''\[]+|[[:space:]"'\''\],]+$/, "", s)
      sub(/^-[[:space:]]*/, "", s)
      gsub(/^[[:space:]"'\'']+|[[:space:]"'\'']+$/, "", s)
      if (s == "") return 1
      if (s ~ /^127\.0\.0\.1:[0-9]+:[0-9]+(\/(tcp|udp))?$/) return 1
      if (allow_ts == "1" && !is_db_svc(svc) && s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+:[0-9]+(\/(tcp|udp))?$/) {
        ip = s; sub(/:.*/, "", ip)
        if (is_ts_ip(ip)) return 1
      }
      return 0
    }
    /^[[:space:]]*#/ { next }
    /^[A-Za-z0-9._-]+:[[:space:]]*(#.*)?$/ {
      in_services = ($0 ~ /^services:/)
      svc = ""; svc_ind = 0; inp = 0
      next
    }
    in_services && $0 ~ /^[[:space:]]+[A-Za-z0-9._-]+:[[:space:]]*(#.*)?$/ {
      ci = match($0, /[^ ]/)
      if (svc_ind == 0 || ci == svc_ind) {
        svc_ind = ci
        line = $0; sub(/^[[:space:]]+/, "", line); sub(/:.*/, "", line)
        svc = line; inp = 0
        next
      }
    }
    /^[[:space:]]*ports:[[:space:]]*\[/ {
      # inline list: every entry must be bound to 127.0.0.1 (or 100.64.0.0/10 when opted in)
      line = $0
      sub(/[[:space:]]*#.*$/, "", line)
      sub(/^[^[]*\[/, "", line)
      sub(/\].*$/, "", line)
      n = split(line, parts, ",")
      for (i = 1; i <= n; i++) {
        if (parts[i] ~ /[0-9]/ && !port_ok(parts[i], svc)) {
          print NR ":" (is_db_svc(svc) ? "db" : "app")
          break
        }
      }
      next
    }
    /^[[:space:]]*ports:/ { inp = 1; ind = match($0, /[^ ]/); next }
    inp && $0 ~ /^[[:space:]]*-/ {
      line = $0; sub(/[[:space:]]*#.*$/, "", line)
      if (!port_ok(line, svc)) print NR ":" (is_db_svc(svc) ? "db" : "app")
      next
    }
    inp && $0 !~ /^[[:space:]]*-/ && $0 ~ /[^[:space:]]/ && match($0, /[^ ]/) <= ind { inp = 0 }
  ' "$cf")
  for item in $badports; do
    ln=${item%%:*}; kind=${item#*:}
    if [ "$allow_ts" = "1" ] && [ "$kind" = "db" ]; then
      fail "$cf:$ln (database/relay) publishes a port without 127.0.0.1 (must stay local even with ALLOW_TAILSCALE=1)"
    elif [ "$allow_ts" = "1" ]; then
      fail "$cf:$ln publishes a port without an explicit 127.0.0.1 or Tailscale (100.64.0.0/10) host address and host port"
    else
      fail "$cf:$ln publishes a port without an explicit 127.0.0.1 host address and host port (form: 127.0.0.1:HOST:CONTAINER)"
    fi
  done
  if [ -z "$badports" ]; then
    if [ "$allow_ts" = "1" ]; then
      pass "$cf: every published port binds to 127.0.0.1 (or 100.64.0.0/10 for non-DB/relay services)"
    else
      pass "$cf: every published port names 127.0.0.1, an explicit host port, and a container port"
    fi
  fi
  # images: pinned tags only
  grep -En '^[[:space:]]*image:' "$cf" | while IFS= read -r line; do
    ln=${line%%:*}; val=$(echo "${line#*:}" | sed -E 's/^[[:space:]]*image:[[:space:]]*//; s/["'\'']//g; s/[[:space:]]*#.*$//')
    name=${val##*/}
    if [ -n "$val" ] && ! echo "$name" | grep -Eq '[:@]'; then echo "FAIL  $cf:$ln uses an untagged image ($val); pin a version"; fi
    if echo "$val" | grep -q ':latest$'; then echo "WARN  $cf:$ln uses :latest; pin a version"; fi
    if echo "$val" | grep -q '<'; then echo "FAIL  $cf:$ln still has a <placeholder>"; fi
  done > /tmp/imgcheck.$$ || true
  while IFS= read -r msg; do
    case "$msg" in
      FAIL*) fails=$((fails + 1)) ;;
      WARN*) warns=$((warns + 1)) ;;
    esac
    echo "$msg"
  done < /tmp/imgcheck.$$
  rm -f /tmp/imgcheck.$$
  if grep -Ev '^[[:space:]]*#' "$cf" | grep -q '<'; then fail "$cf still contains a <placeholder>"; fi
done

# ---- 6. Dockerfile stages: separate dev and prod builds ----
if [ -f Dockerfile ]; then
  if grep -Eiq '^FROM .* AS dev' Dockerfile && grep -Eiq '^FROM .* AS prod' Dockerfile; then
    pass "Dockerfile has separate dev and prod stages"
  else
    warn "Dockerfile lacks a dev or prod stage; dev tools must stay out of the prod image"
  fi
fi

# ---- 7. seed and test data must use reserved domains ----
addr_count=0; addr_files=""
while IFS= read -r f; do
  case "$f" in *seed*|*fixture*|*mock*|*test*|*factor*) ;; *) continue ;; esac
  n=$(grep -Eoh '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$f" 2>/dev/null \
      | sed 's/.*@//' | grep -Evi '^(example\.(com|org|net)|localhost)$|\.(test|invalid|example|localhost)$' | wc -l | tr -d ' ')
  if [ "$n" -gt 0 ]; then addr_count=$((addr_count + n)); addr_files="$addr_files $f"; fi
done < <(printf '%s\n' "${project_files[@]+"${project_files[@]}"}")
if [ "$addr_count" -gt 0 ]; then
  warn "test data has $addr_count email address(es) on non-reserved domains in:$addr_files (use example.com)"
else
  pass "test data uses reserved domains (or has none)"
fi

# ---- 8. shell history must not contain secret values or secret-entry commands ----
if [ "${SKIP_HISTORY:-0}" != 1 ]; then
  HIST_RE='(PASSWORD|PASSWD|TOKEN|SECRET|API_KEY|APIKEY)=[^[:space:]]+|sk_live_|rk_live_|(printf|echo|cat)[^|;]*>[^|;]*secrets/'
  for h in "$HOME/.bash_history" "$HOME/.zsh_history"; do
    [ -f "$h" ] || continue
    lines=$(grep -En -- "$HIST_RE" "$h" 2>/dev/null | cut -d: -f1 | tr '\n' ' ')
    if [ -n "$lines" ]; then warn "$h has secret-looking commands on lines: $lines (delete them; see references/entering-secrets.md)"
    else pass "$h has no secret-looking commands"; fi
  done
fi

echo
echo "Result: $fails FAIL, $warns WARN"
shopt -u nullglob
[ "$fails" -eq 0 ]
