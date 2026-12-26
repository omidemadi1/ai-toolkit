# Migrations, Backups, and Rollback

Run every production deploy in this order: record the rollback point, back up the database, migrate, deploy, verify, log. If any step fails, stop and leave the running version alone.

All commands assume Postgres in the `db` service, the `app_user` role, and the `app_prod` database. For another database, use its dump and restore tools.

## 1. Record the rollback point

```sh
cd /srv/app
PREV=$(docker compose -f docker-compose.prod.yml images app --format json | grep -o '"Tag":"[^"]*"' | head -1 | cut -d'"' -f4)
echo "current tag: $PREV"
```

If that output is unclear, read the tag from `deploy.log` (see step 6).

## 2. Back up the database

```sh
mkdir -p /srv/backups
TS=$(date +%Y%m%d-%H%M%S)
BACKUP=/srv/backups/app_prod-$TS.dump
docker compose -f docker-compose.prod.yml exec -T db \
  pg_dump -U app_user -d app_prod -Fc > "$BACKUP"

# The backup must exist, be non-empty, and be readable by pg_restore
test -s "$BACKUP" && \
  docker compose -f docker-compose.prod.yml exec -T db pg_restore --list < "$BACKUP" > /dev/null \
  && echo "backup ok: $BACKUP"
```

If the backup check fails, stop. Do not migrate.

## 3. Run the migration

The project must name its migration command. Write it in the deploy notes, for example `MIGRATE_CMD="alembic upgrade head"` or `MIGRATE_CMD="python manage.py migrate"`. Run it as a one-off container that uses the same image, secrets, and environment as the app:

```sh
docker compose -f docker-compose.prod.yml run --rm app $MIGRATE_CMD
```

If the migration fails, do not start the new version. Investigate, or restore the backup (step 5) if the database was partly changed.

## 4. Deploy

Start the new version using the pattern in `deploy-patterns.md`. Then check that the health endpoint responds and that the logs show no errors.

## 5. Roll back

**Code only** (the usual case). Redeploy the previous tag, as recorded in the deploy log:

```sh
APP_TAG=<previous-tag> docker compose -f docker-compose.prod.yml up -d app
```

**Data** (only if a migration changed or removed data). Stop the app, then restore:

```sh
docker compose -f docker-compose.prod.yml stop app
docker compose -f docker-compose.prod.yml exec -T db \
  pg_restore -U app_user -d app_prod --clean --if-exists < "$BACKUP"
APP_TAG=<previous-tag> docker compose -f docker-compose.prod.yml up -d app
```

Restoring data loses everything written since the backup. Tell the owner before doing it.

## 6. Deploy log

Append one line per deploy to `/srv/app/deploy.log`:

```
2026-01-15T10:32:00Z deploy tag=<new> previous=<old> migrate="<MIGRATE_CMD>" backup=<file>
```

The log is the source for the rollback tag. Keep it on the server, outside the repository.

## Migration rules that keep rollback safe

- **Expand, then contract.** Add a column or table in one release. Start using it in the next. Remove the old column only in a later release. The previous version then keeps working during a rollback.
- **No destructive change in the same release as the code that needs it.** Dropping a column the running version still reads breaks the rollback.
- **Migrations must be idempotent or tracked.** The migration tool should record which migrations have run, so re-running a deploy is safe.
