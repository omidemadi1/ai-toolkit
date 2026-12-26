#!/usr/bin/env bash
# provision_vps.sh: one-time setup of a fresh Linux VPS for one production app.
# Run as root on the server. Safe to run again (idempotent).
#
#   sudo bash provision_vps.sh \
#     --deploy-pubkey "ssh-ed25519 AAAA... deploy-key" \
#     --admin-user yourname --admin-pubkey "ssh-ed25519 AAAA... you" \
#     [--deploy-user deploy] [--with-docker] [--dry-run]
#
# Supported: Debian and Ubuntu (apt, ufw); Fedora, RHEL, Rocky, Alma, CentOS (dnf, firewalld).
# Any other system stops before changing anything.
# Refuses to run without an admin key, so password login is never disabled with no way back in.
#
# ROOT is for tests only: it redirects /etc paths into a fixture directory.
set -euo pipefail

ROOT="${ROOT:-}"
DEPLOY_USER=deploy
ADMIN_USER="${SUDO_USER:-}"
DEPLOY_PUBKEY=""
ADMIN_PUBKEY=""
WITH_DOCKER=0
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --deploy-user)   DEPLOY_USER="$2"; shift 2 ;;
    --deploy-pubkey) DEPLOY_PUBKEY="$2"; shift 2 ;;
    --admin-user)    ADMIN_USER="$2"; shift 2 ;;
    --admin-pubkey)  ADMIN_PUBKEY="$2"; shift 2 ;;
    --with-docker)   WITH_DOCKER=1; shift ;;
    --dry-run)       DRY_RUN=1; shift ;;
    -h|--help)       sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

say()  { printf '\n== %s\n' "$*"; }
ok()   { printf 'ok    %s\n' "$*"; }
note() { printf 'note  %s\n' "$*"; }
die()  { printf 'STOP  %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY_RUN" = 1 ]; then printf 'would %s\n' "$*"; else "$@"; fi; }

# put <path> <mode>  (file content on stdin; path is relative to ROOT)
put() {
  local path="$ROOT$1" mode="$2"
  if [ "$DRY_RUN" = 1 ]; then printf 'would write %s (mode %s)\n' "$1" "$mode"; cat > /dev/null; return 0; fi
  install -d -m 0755 "$(dirname "$path")"
  cat > "$path.tmp"
  chmod "$mode" "$path.tmp"
  mv "$path.tmp" "$path"
  ok "wrote $1"
}

valid_key() { printf '%s\n' "$1" | grep -Eq '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com) [A-Za-z0-9+/=]+'; }

say "Preflight (nothing is changed until these pass)"
if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then die "run as root: sudo bash provision_vps.sh ..."; fi
[ -n "$DEPLOY_PUBKEY" ] && valid_key "$DEPLOY_PUBKEY" || die "--deploy-pubkey must be a full OpenSSH public key line"
[ -n "$ADMIN_USER" ] || die "--admin-user is required (no sudo user was detected)"
[ "$ADMIN_USER" != root ] || die "the admin user must not be root"
if [ -n "$ADMIN_PUBKEY" ]; then valid_key "$ADMIN_PUBKEY" || die "--admin-pubkey is not a valid public key line"; fi
ADMIN_HOME=$(getent passwd "$ADMIN_USER" | cut -d: -f6 || true)
ADMIN_HOME="${ADMIN_HOME:-/home/$ADMIN_USER}"
if [ -z "$ADMIN_PUBKEY" ] && [ ! -s "$ADMIN_HOME/.ssh/authorized_keys" ]; then
  die "no admin SSH key: pass --admin-pubkey. Otherwise password login would be disabled with no key to get back in."
fi
[ -f "$ROOT/etc/os-release" ] || die "no /etc/os-release on this system"
. "$ROOT/etc/os-release"
case " ${ID:-} ${ID_LIKE:-} " in
  *" debian "*|*" ubuntu "*)                     FAMILY=debian ;;
  *" rhel "*|*" fedora "*|*" centos "*)          FAMILY=rhel ;;
  *) die "unsupported system: ${PRETTY_NAME:-${ID:-unknown}}. Nothing was changed." ;;
esac
ok "system: ${PRETTY_NAME:-$ID} (family: $FAMILY)"
ok "admin user: $ADMIN_USER    deploy user: $DEPLOY_USER    docker: $WITH_DOCKER"
[ "$DRY_RUN" = 1 ] && note "DRY RUN: printing what would change, changing nothing"

pkg_install() {
  if [ "$FAMILY" = debian ]; then run env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
  else run dnf install -y "$@"; fi
}

# 1. package index
say "1. Package index"
if [ "$FAMILY" = debian ]; then run apt-get update; else run dnf makecache; fi

# 2. deploy user and keys
say "2. Deploy user (no password, no sudo) and SSH keys"
if [ "$DRY_RUN" = 0 ] && [ "$(id -u "$DEPLOY_USER" 2>/dev/null || echo 1)" = 0 ]; then die "$DEPLOY_USER must not be UID 0"; fi
if getent passwd "$DEPLOY_USER" >/dev/null 2>&1; then ok "user $DEPLOY_USER exists"; else run useradd -m -s /bin/bash "$DEPLOY_USER"; fi
DEPLOY_HOME=$(getent passwd "$DEPLOY_USER" | cut -d: -f6 || true)
DEPLOY_HOME="${DEPLOY_HOME:-/home/$DEPLOY_USER}"

authorize() { # authorize <user> <home> <key>
  local user="$1" home="$2" key="$3" file="$2/.ssh/authorized_keys"
  if [ "$DRY_RUN" = 1 ]; then printf 'would add a key for %s to %s\n' "$user" "$file"; return 0; fi
  install -d -m 0700 -o "$user" -g "$user" "$home/.ssh"
  touch "$file"
  grep -qxF "$key" "$file" || printf '%s\n' "$key" >> "$file"
  chown "$user:$user" "$file"
  chmod 0600 "$file"
  ok "key installed for $user"
}
authorize "$DEPLOY_USER" "$DEPLOY_HOME" "$DEPLOY_PUBKEY"
if [ -n "$ADMIN_PUBKEY" ]; then authorize "$ADMIN_USER" "$ADMIN_HOME" "$ADMIN_PUBKEY"; fi

# 3. firewall first, so SSH on port 22 stays reachable
say "3. Firewall: only 22, 80, 443 accepted"
if [ "$FAMILY" = debian ]; then
  pkg_install ufw
  run ufw allow 22/tcp
  run ufw allow 80/tcp
  run ufw allow 443/tcp
  run ufw default deny incoming
  run ufw default allow outgoing
  run ufw --force enable
else
  pkg_install firewalld
  run systemctl enable --now firewalld
  run firewall-cmd --permanent --add-service=ssh --add-service=http --add-service=https
  run firewall-cmd --reload
fi

# 4. SSH hardening, validated before it takes effect
say "4. SSH: keys only, no root login"
SSHD_MAIN="$ROOT/etc/ssh/sshd_config"
if [ -f "$SSHD_MAIN" ] && ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$SSHD_MAIN"; then
  die "sshd_config does not include sshd_config.d. Add 'Include /etc/ssh/sshd_config.d/*.conf' near the top, then rerun."
fi
put /etc/ssh/sshd_config.d/10-hardening.conf 0644 <<CONF
# managed by provision_vps.sh
PasswordAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
X11Forwarding no
MaxAuthTries 3
AllowUsers $DEPLOY_USER $ADMIN_USER
CONF
if [ "$DRY_RUN" = 0 ] && [ -z "$ROOT" ]; then
  if ! sshd -t; then
    rm -f /etc/ssh/sshd_config.d/10-hardening.conf
    die "sshd rejected the new config; the file was removed. Nothing else in SSH changed."
  fi
  if ! sshd -T | grep -qi '^passwordauthentication no'; then
    rm -f /etc/ssh/sshd_config.d/10-hardening.conf
    die "password login is still enabled after the change; the file was removed. Check for an earlier conflicting setting."
  fi
  sshd -T | grep -Ei '^(passwordauthentication|permitrootlogin|allowusers) '
  run systemctl reload ssh 2>/dev/null || run systemctl reload sshd
else
  note "would validate with sshd -t and reload sshd"
fi
note "Before you close this session: open a NEW SSH session as $ADMIN_USER and as $DEPLOY_USER."

# 5. Docker
if [ "$WITH_DOCKER" = 1 ]; then
  say "5. Docker Engine and Compose plugin"
  if [ -z "$ROOT" ] && [ "$DRY_RUN" = 0 ] && command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    ok "docker and compose already installed"
  elif [ "$FAMILY" = debian ]; then
    pkg_install ca-certificates curl
    run install -m 0755 -d /etc/apt/keyrings
    run curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc
    run chmod a+r /etc/apt/keyrings/docker.asc
    put /etc/apt/sources.list.d/docker.sources 0644 <<REPO
Types: deb
URIs: https://download.docker.com/linux/$ID
Suites: ${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
REPO
    run apt-get update
    pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    case "$ID" in
      fedora)
        pkg_install dnf-plugins-core
        run dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo
        pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin ;;
      centos|rhel)
        pkg_install dnf-plugins-core
        run dnf config-manager --add-repo "https://download.docker.com/linux/$ID/docker-ce.repo"
        pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin ;;
      *)
        note "Docker has no automated path here ($ID is not Fedora, CentOS or RHEL)."
        note "Install Docker Engine and the Compose plugin from docs.docker.com/engine/install, then rerun this script." ;;
    esac
  fi
  if [ "$DRY_RUN" = 1 ] || command -v docker >/dev/null 2>&1; then
    run systemctl enable --now docker
    run usermod -aG docker "$DEPLOY_USER"
    note "$DEPLOY_USER is in the docker group: that is root-equivalent, so keep it to this user only."
  else
    note "docker is not installed yet; install it (see docs.docker.com/engine/install), then rerun this script"
  fi
else
  note "Docker skipped (add --with-docker to install it)"
fi

# 6. unattended security updates
say "6. Unattended security updates"
if [ "$FAMILY" = debian ]; then
  pkg_install unattended-upgrades
  put /etc/apt/apt.conf.d/20auto-upgrades 0644 <<APT
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT
else
  pkg_install dnf-automatic
  run systemctl enable --now dnf-automatic-install.timer
fi

# 7. app folder (secrets are written by the owner, never by this script)
say "7. Application folder"
run install -d -m 0755 -o "$DEPLOY_USER" -g "$DEPLOY_USER" /srv/app
run install -d -m 0700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" /srv/app/secrets
note "The owner creates each secret file empty, then fills it by hand: sudo -u deploy install -m 600 /dev/null /srv/app/secrets/NAME.txt  and then  sudo -u deploy nano /srv/app/secrets/NAME.txt"

say "Done"
note "1. Confirm login in a NEW session as $ADMIN_USER and as $DEPLOY_USER before closing this one."
note "2. Run check_vps.sh on this server and fix every FAIL."
note "3. Set up the proxy and the laptop backups (see the skill's references)."
[ "$DRY_RUN" = 1 ] && note "Dry run: nothing was changed."
exit 0
