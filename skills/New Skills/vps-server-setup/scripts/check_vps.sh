#!/usr/bin/env bash
# check_vps.sh: read-only audit of a production VPS. Run on the server, as root if possible.
#   sudo bash check_vps.sh [--deploy-user deploy] [--app-dir /srv/app]
# Prints PASS, WARN or FAIL for each check. Changes nothing. Exit 1 when any check FAILs.
# ROOT is for tests only: it redirects /etc and /srv paths into a fixture directory.
set -u
ROOT="${ROOT:-}"
DEPLOY_USER=deploy
APP_DIR=/srv/app
while [ $# -gt 0 ]; do
  case "$1" in
    --deploy-user) DEPLOY_USER="$2"; shift 2 ;;
    --app-dir)     APP_DIR="$2"; shift 2 ;;
    *) echo "unknown option: $1"; exit 2 ;;
  esac
done
LIVE=1; [ -n "$ROOT" ] && LIVE=0
fails=0; warns=0
pass() { echo "PASS  $*"; }
warn() { echo "WARN  $*"; warns=$((warns + 1)); }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
info() { echo "INFO  $*"; }
have() { command -v "$1" >/dev/null 2>&1; }

# 1. system
FAMILY=""
if [ -f "$ROOT/etc/os-release" ]; then
  . "$ROOT/etc/os-release"
  case " ${ID:-} ${ID_LIKE:-} " in
    *" debian "*|*" ubuntu "*)            FAMILY=debian ;;
    *" rhel "*|*" fedora "*|*" centos "*) FAMILY=rhel ;;
  esac
  if [ -n "$FAMILY" ]; then pass "system: ${PRETTY_NAME:-$ID} (family: $FAMILY)"
  else warn "system: ${PRETTY_NAME:-${ID:-unknown}} is not in a supported family"; fi
else
  fail "no /etc/os-release"
fi

# 2. SSH, effective values (first occurrence wins, as in OpenSSH)
ssh_val() {
  if [ "$LIVE" = 1 ] && have sshd; then
    sshd -T 2>/dev/null | awk -v k="$1" '$1==k {print $2; exit}'
  else
    cat "$ROOT"/etc/ssh/sshd_config "$ROOT"/etc/ssh/sshd_config.d/*.conf 2>/dev/null \
      | awk -v k="$1" 'tolower($1)==k && v=="" {v=$2} END{print v}'
  fi
}
pw=$(ssh_val passwordauthentication); pw=${pw:-yes}
if [ "$pw" = no ]; then pass "password SSH login is disabled"; else fail "password SSH login is enabled (PasswordAuthentication $pw)"; fi
rl=$(ssh_val permitrootlogin); rl=${rl:-prohibit-password}
if [ "$rl" = no ]; then pass "root SSH login is disabled"; else fail "root SSH login is allowed (PermitRootLogin $rl)"; fi

# 3. deploy user
if [ "$LIVE" = 1 ]; then entry=$(getent passwd "$DEPLOY_USER" || true)
else entry=$(grep "^$DEPLOY_USER:" "$ROOT/etc/passwd" 2>/dev/null || true); fi
if [ -n "$entry" ]; then
  uid=$(echo "$entry" | cut -d: -f3); home=$(echo "$entry" | cut -d: -f6)
  if [ "$uid" = 0 ]; then fail "$DEPLOY_USER has UID 0"; else pass "deploy user $DEPLOY_USER exists (UID $uid)"; fi
  if [ "$LIVE" = 1 ]; then groups_of=$(id -nG "$DEPLOY_USER" 2>/dev/null || true)
  else groups_of=$(grep -E '^(sudo|wheel|docker):' "$ROOT/etc/group" 2>/dev/null | grep -w "$DEPLOY_USER" || true); fi
  if echo "$groups_of" | grep -qwE 'sudo|wheel'; then fail "$DEPLOY_USER has sudo or wheel rights; it must not"; else pass "$DEPLOY_USER is not an admin"; fi
  if echo "$groups_of" | grep -qw docker; then info "$DEPLOY_USER is in the docker group (root-equivalent, intended for deploys)"
  else warn "$DEPLOY_USER is not in the docker group; deploys will fail"; fi
  if [ -s "$ROOT$home/.ssh/authorized_keys" ]; then pass "$DEPLOY_USER has an authorized SSH key"
  else fail "$DEPLOY_USER has no authorized SSH key"; fi
else
  fail "deploy user $DEPLOY_USER does not exist"
fi

# 4. firewall and listening ports
if [ "$LIVE" = 1 ] && have ufw; then
  if ufw status 2>/dev/null | grep -q 'Status: active'; then pass "ufw is active"; else fail "ufw is not active"; fi
  extra=$(ufw status 2>/dev/null | awk '/ALLOW/ {print $1}' | sed 's|/.*||' | sort -un | grep -vxE '22|80|443' || true)
  if [ -n "$extra" ]; then warn "firewall allows ports beyond 22, 80, 443: $(echo $extra)"; fi
elif [ "$LIVE" = 1 ] && have firewall-cmd; then
  if firewall-cmd --state 2>/dev/null | grep -q running; then pass "firewalld is running"; else fail "firewalld is not running"; fi
elif [ "$LIVE" = 1 ]; then
  fail "no firewall tool found (ufw or firewalld)"
else
  warn "firewall state not checked in fixture mode"
fi
if [ "$LIVE" = 1 ] && have ss; then
  pub=$(ss -tlnH 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.0\.0\.1|\[::1\]):' | sed -E 's/.*:([0-9]+)$/\1/' | sort -un)
  bad=""
  for p in $pub; do case " 22 80 443 " in *" $p "*) ;; *) bad="$bad $p" ;; esac; done
  if [ -z "$bad" ]; then pass "only 22, 80 and 443 listen on public addresses"
  else fail "public listeners beyond 22, 80, 443:$bad (is a database or app port published?)"; fi
else
  warn "listening ports not checked in fixture mode"
fi

# 5. Docker
if [ "$LIVE" = 1 ] && have docker; then
  if docker info >/dev/null 2>&1; then pass "docker daemon is reachable"; else warn "docker is installed but the daemon is not reachable"; fi
  if docker compose version >/dev/null 2>&1; then pass "docker compose plugin is present"; else warn "docker compose plugin is missing"; fi
elif [ "$LIVE" = 1 ]; then
  warn "docker is not installed (run provision_vps.sh --with-docker)"
else
  warn "docker not checked in fixture mode"
fi

# 6. unattended security updates
if [ "$FAMILY" = debian ]; then
  if grep -q 'Unattended-Upgrade "1"' "$ROOT/etc/apt/apt.conf.d/20auto-upgrades" 2>/dev/null; then pass "unattended security updates are on (apt)"
  else fail "unattended security updates are off"; fi
elif [ "$FAMILY" = rhel ] && [ "$LIVE" = 1 ]; then
  if systemctl is-enabled dnf-automatic-install.timer >/dev/null 2>&1; then pass "unattended security updates are on (dnf)"
  else fail "dnf-automatic-install timer is not enabled"; fi
else
  warn "update policy not checked for this system"
fi

# 7. application folder and secrets permissions
APPROOT="$ROOT$APP_DIR"
if [ -d "$APPROOT" ]; then
  pass "$APP_DIR exists"
  owner=$(stat -c %U "$APPROOT" 2>/dev/null || echo "?")
  if [ "$owner" = "$DEPLOY_USER" ]; then pass "$APP_DIR is owned by $DEPLOY_USER"
  else warn "$APP_DIR is owned by $owner, expected $DEPLOY_USER"; fi
  if [ -d "$APPROOT/secrets" ]; then
    sm=$(stat -c %a "$APPROOT/secrets")
    if [ "$sm" = 700 ]; then pass "secrets folder is mode 700"; else fail "secrets folder is mode $sm (should be 700)"; fi
    shopt -s nullglob
    files=("$APPROOT"/secrets/*.txt)
    [ ${#files[@]} -eq 0 ] && warn "no secret files yet (the owner writes them once)"
    for f in "${files[@]}"; do
      m=$(stat -c %a "$f")
      if [ "$m" = 600 ]; then pass "$(basename "$f") is mode 600"; else fail "$(basename "$f") is mode $m (should be 600)"; fi
    done
    shopt -u nullglob
  else
    fail "$APP_DIR/secrets is missing (run provision_vps.sh)"
  fi
else
  fail "$APP_DIR is missing (run provision_vps.sh)"
fi

# 8. disk and time
if [ "$LIVE" = 1 ]; then
  used=$(df -P / | awk 'NR==2 {gsub("%", "", $5); print $5}')
  if [ "$used" -ge 95 ]; then fail "disk is ${used}% full"
  elif [ "$used" -ge 85 ]; then warn "disk is ${used}% full"
  else pass "disk is ${used}% full"; fi
  if have timedatectl && [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then
    pass "clock is synchronized"
  else
    warn "clock is not confirmed as synchronized"
  fi
fi

info "backups are pulled to your laptop by design; check them there with backup_pull.sh status"
echo
echo "Result: $fails FAIL, $warns WARN"
[ "$fails" -eq 0 ]
