# Backups to Your Laptop

The server holds no backups, and it has no way to reach your laptop. Your laptop connects to the server over SSH with a dedicated key and pulls the data down. A compromised server can't reach, delete, or encrypt your backups, and it holds no backup credentials.

## What is backed up

| Item | Format | Where |
|---|---|---|
| Database | Postgres custom dump (`.dump`), checksummed | `LOCAL_DIR` |
| App config | `.tar.gz` of compose file, Caddyfile, `deploy.conf`, `.env` | `LOCAL_DIR` |
| Secrets (optional) | `age`-encrypted archive | `LOCAL_DIR`, never plaintext |

**Read this:** the database dumps are not encrypted, because they must be restorable without extra steps. Keep `LOCAL_DIR` on an encrypted disk (FileVault on macOS, BitLocker on Windows, LUKS on Linux). Secrets are the only item that is encrypted by the script.

## One-time setup

1. **Create a backup key on your laptop**, used only for this:
   ```sh
   ssh-keygen -t ed25519 -f ~/.ssh/vps_backup_key -C "laptop-backup" -N ""
   ```
   Add the public key to the deploy user's `authorized_keys` on the server. The deploy user is in the docker group, so this key can run `pg_dump`. Treat the key as a deploy key.

2. **Create the encryption key** (only if you back up secrets):
   ```sh
   mkdir -p ~/backup-keys && age-keygen -o ~/backup-keys/app-backup.key
   ```
   The public key line (`age1...`) goes into `backup.conf` as `AGE_RECIPIENT`. **The private key file goes in your password manager,** plus one other safe place. Without it, the encrypted secrets cannot be recovered, and a lost laptop takes the key with it.

3. **Write `backup.conf`** next to `backup_pull.sh`:
   ```sh
   VPS_HOST=203.0.113.10
   VPS_USER=deploy
   SSH_KEY=$HOME/.ssh/vps_backup_key
   APP_DIR=/srv/app
   COMPOSE_FILE=docker-compose.prod.yml
   DB_USER=app_user
   DB_NAME=app_prod
   LOCAL_DIR=$HOME/backups/app
   KEEP_COUNT=30
   INCLUDE_SECRETS=1
   AGE_RECIPIENT=age1...replace-with-your-public-key
   PG_IMAGE=postgres:16.4-alpine
   ```
   `PG_IMAGE` must match the production Postgres major version.

4. **Run a backup and a restore test by hand** before you trust it:
   ```sh
   ./backup_pull.sh run
   ./restore_test.sh
   ```
   Both must print PASS.

## Scheduling on your laptop

The laptop must be on for a backup to happen. Schedule it, then check the status whenever you open a terminal.

- **macOS:** a `launchd` agent running `backup_pull.sh run` every 6 hours (`cron` also works, but `launchd` catches up after sleep).
- **Linux:** `0 */6 * * * /path/to/backup_pull.sh run >> ~/backups/app/cron.log 2>&1`
- **Windows:** run it inside WSL with the same cron line, or use Task Scheduler to start `bash backup_pull.sh run`.

Check the age of the newest backup at any time:

```sh
./backup_pull.sh status      # PASS, or WARN when older than STALE_HOURS (default 36)
```

Run `restore_test.sh` once a month and write the date in your notes. A backup you have never restored is a hope, not a backup.

## Retention

`KEEP_COUNT=30` keeps the 30 newest dumps, which is roughly a month at 6-hour intervals. Pruning removes the matching config and secrets files with each dump. Pruning never removes the newest backup.

## A second copy

A laptop can be lost, stolen, or fail. For a real safety margin, copy `LOCAL_DIR` to a second location at least weekly: an external drive, or a cloud-synced folder. The dumps are plaintext, so only copy them to places you already trust with the data.

## Disaster recovery, step by step

1. Create a new server with the provisioning script, or with the same steps.
2. Start the database container with the production image: `docker compose -f docker-compose.prod.yml up -d db`.
3. Restore the newest dump into it:
   ```sh
   docker compose -f docker-compose.prod.yml exec -T db createdb -U app_user app_prod
   docker compose -f docker-compose.prod.yml exec -T db pg_restore -U app_user -d app_prod --no-owner < db-YYYYMMDD-HHMMSS.dump
   ```
4. Restore the config from `config-*.tar.gz`, and the secrets from the encrypted archive:
   ```sh
   age -d -i ~/backup-keys/app-backup.key secrets-YYYYMMDD-HHMMSS.tar.age | tar -xf - -C /srv/app
   chmod 600 /srv/app/secrets/*.txt
   ```
5. Deploy the release that was running, then check the health endpoints.

Practise these steps once on a throwaway server. The first real recovery should not be the first time you do it.
