---
name: vps-server-setup
description: Prepare any Linux VPS, from any provider and on Debian, Ubuntu, Fedora, RHEL, Rocky or Alma, to host one production app. Covers an admin user and a deploy user with key-only SSH, a firewall that allows only 22, 80 and 443, Docker, automatic security updates, an HTTPS reverse proxy, and database backups pulled to the owner's laptop with encrypted secrets and restore tests. Use this whenever the user gets, buys, rents, or sets up a server or VPS; pastes an IP address and asks what to do next; asks to harden, secure, or lock down SSH or a firewall; wants Docker installed on a server; asks how to back up a server's database to their own computer; wants a restore test; or wants an audit of an existing server. Works when the one app has several parts (frontend, backend, worker, database). Use it before dev-to-prod-promotion whenever the server does not exist or is not set up yet.
---

# VPS Server Setup

Prepare a server once, correctly, and prove it. The result is a locked-down host that the `dev-to-prod-promotion` skill can deploy to, with backups that live on the owner's laptop.

## Scope

- **One application per server.** The application can have several services (frontend, backend, worker, database) in one Compose project under `/srv/app`.
- **Any provider.** The steps use only SSH and the Linux system, never a vendor API or control panel.
- **Supported systems:** Debian, Ubuntu, Fedora, CentOS Stream, RHEL 9, Rocky Linux, AlmaLinux. Anything else: stop and ask the owner before changing anything.

## Rules

1. **Never lock the owner out.** Key-only SSH is switched on only after an admin key is in place. `provision_vps.sh` refuses to run without one. Keep the current session open until a new session works.
2. **No passwords, no root login over SSH.** The admin is a named user with sudo. The deploy user is a named user with no sudo.
3. **Only 22, 80 and 443 accept traffic.** Only the reverse proxy publishes ports. The database and the app never publish ports.
4. **The deploy user is not an admin.** It is in the docker group, which is root-equivalent. Tell the owner this.
5. **The server holds no backups and no backup credentials.** Backups are pulled from the owner's laptop.
6. **Secrets never sit unencrypted outside the server.** Any copy taken to the laptop is encrypted with `age`. The owner writes the real secret values on the server, once.
7. **Nothing is done until the audit passes and a restore test passes.**

## Workflow

1. **Intake.** Get the system (`cat /etc/os-release`), the provider, the admin public key, the deploy public key (from CI or the laptop), the domain names, and whether the script should install Docker. Ask for anything missing.
2. **Provider preparation**, per `references/os-and-provider.md`. Create the server with an SSH key, not a password. Note the public IP and where the web console is. Optionally paste `assets/cloud-init.yaml` as user data.
3. **Provision.** Copy `scripts/provision_vps.sh` to the server. Run `--dry-run` first and show the owner the list of actions. Then, as root:
   ```sh
   sudo bash provision_vps.sh --admin-user NAME --admin-pubkey "ssh-ed25519 ..." \
     --deploy-pubkey "ssh-ed25519 ..." --with-docker
   ```
   The script is idempotent. If it stops, fix the stated reason and rerun.
4. **Confirm access.** Open a new session as the admin user and as the deploy user before closing the first session.
5. **Audit.** Copy `scripts/check_vps.sh` to the server and run `sudo bash check_vps.sh`. Fix every FAIL. For each WARN, either fix it or tell the owner why it stays.
6. **Proxy and layout**, per `references/docker-and-proxy.md`. Create the `proxy` network, write a Caddyfile block for each public hostname, and start `caddy` only after DNS resolves.
7. **Backups**, per `references/backups-local.md`. Set up `backup.conf` and the keys on the laptop. Run `backup_pull.sh run`, then `restore_test.sh`. Both must PASS. Schedule the backup on the laptop and record the restore-test date.
8. **Hand off** to `dev-to-prod-promotion`. It expects what this skill creates: `/srv/app`, the deploy user, and `secrets/` with mode 700 and files at mode 600.

## Gotchas

- Docker publishes ports through its own firewall rules, which bypass ufw and firewalld. Never publish a database or internal port.
- Caddy never authenticates users. The API must reject unauthenticated requests, even when they come through Caddy.
- Laptop backups happen only while the laptop is on. `backup_pull.sh status` reports how stale the newest backup is.
- The database dumps on the laptop are not encrypted. The laptop's disk must be encrypted.
- Restore with the same Postgres major version as production (`PG_IMAGE` in `backup.conf`).
- The audit reads the live system, so run it on the server.
- Adding a user later means adding it to `AllowUsers`, or that user is refused.

## Output

Report the system and provider, what the provisioning changed, the audit result (counts, plus each WARN with its reason), the backup and restore-test results with dates, and what the owner still has to do: write the secret values, and confirm console access.
