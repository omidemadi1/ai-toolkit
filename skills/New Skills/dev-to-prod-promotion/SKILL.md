---
name: dev-to-prod-promotion
description: Promote any Dockerized application from development to production on a server or VPS, with Docker Compose, file-based Docker Secrets (chmod 600), pinned images, a database backup before every migration, and automatic rollback when a new version fails its health check. Use this whenever the user deploys, releases, ships, goes live, or moves an app to a server or VPS; sets up CI/CD (GitHub Actions, GitLab CI, or similar) that tests, builds, and deploys; deploys from their own machine; writes or hardens a docker-compose.prod.yml or production Dockerfile stage; writes or runs a deploy script; prepares a VPS for hosting; runs migrations against a live database; plans or performs a rollback; or asks for a pre-launch checklist. Works with any language or framework.
---

# Dev to Prod Promotion

Promote a project from development to production with no secret leaks, no data loss, and a rollback point recorded before anything changes.

The rules below apply to every stack. Where a framework has its own migration tool or environment variable, use it and keep the rule.

## Rules

1. **Secrets stay on the production host.** CI, the deploy script, and `git pull` update code and images only. They never touch `secrets/` or copy real values. A person writes the real values on the server once, with `chmod 600`.
2. **One environment switch.** Production sets `APP_ENV=production` and `LOG_LEVEL=error` (or `warn`). The config keys match development. Behavior changes come from configuration, never from editing source for production.
3. **Generic errors for users.** Production responses contain no stack traces or internal details. The full error goes to the server log with a request ID.
4. **Minimal exposure.** The database publishes no ports. The app is reached only through a reverse proxy that enforces HTTPS. Only the proxy publishes ports.
5. **Data first.** Back up before every migration. Never seed test data. Write migrations so the previous version keeps working during a rollback (add before you remove).
6. **Pinned, traceable images.** Deploy a tag that identifies one commit (a git SHA or release version). Never deploy `latest`.
7. **A human runs any test that touches a real external system** (live credentials, real messages, anything irreversible). The agent never performs those tests.
8. **Network exposure is narrow.** Only the reverse proxy publishes ports. Data services join internal networks only. Services call each other with per-caller keys, and the API's internal port is never routed by the proxy. The proxy (Caddy) never authenticates users; the API checks every user request itself. Rotate any key immediately after a suspected exposure. Details: `references/network-and-auth.md`.
9. **No development-only profile ships.** A service under a profile such as `dev-tools` or `debug` fails the preflight, and so does `COMPOSE_PROFILES` in `.env`.

## Workflow

1. **Preflight.** Run `bash scripts/preflight_prod.sh <project-dir>`. Fix every FAIL before continuing, and read every WARN.
2. **Choose a deploy path** in `references/deploy-patterns.md`:
   - **A, CI pipeline:** tests, build, and deploy run on GitHub or GitLab, with a manual approval gate. Use when the code is on GitHub or GitLab and the owner wants automatic, reviewed deploys. Setup: `references/ci-cd.md`.
   - **C, laptop ships the image:** build locally, send the image to the VPS over SSH, run the deploy script. Use for a solo project with no CI.
   - **B, server builds from git:** only when the server is the only machine and nothing else is available.
   Record the choice in the deploy notes.
3. **Prepare the server** once with the `vps-server-setup` skill. It works with any provider and supported OS, and creates the layout this skill expects: the deploy user, `/srv/app`, `secrets/` at mode 600, and the firewall. Skip it if the server is already set up and the audit passes.
4. **Prepare the production compose file** from `references/docker-compose-prod.md`. Keep service and secret names identical to the dev file.
5. **Deploy** with `scripts/deploy.sh <tag>` (patterns A and C) or the pattern's commands (B). The script does the rest: records the current tag, backs up the database, runs the migration, starts the new version, waits for the health check, rolls back automatically if it fails, and writes `deploy.log`. Non-secret settings go in `deploy.conf` on the server: `SERVICES` (for example `"web api"`), `MIGRATE_SERVICE`, and `MIGRATE_CMD`. To return to the previous version, run `./scripts/deploy.sh --rollback`.
6. **Verify.** Check the health endpoint, confirm no secret values appear in `docker inspect`, confirm HTTPS works, and confirm a forced error returns a generic message. Then give the owner the smoke-test list (payment and email) to run personally.

## Gotchas

- Never copy dev secrets to the server, and never commit them to trigger CI.
- `docker compose down -v` deletes the database volume. Do not run it on production.
- Always pass `-f docker-compose.prod.yml` explicitly on the server.
- Do not run a migration without a backup, even with `deploy.sh`. The script backs up first; if that step fails, the deploy stops.
- The script rolls back the code automatically, but not the data. A migration that dropped or changed data needs a restore from the backup, which the owner must approve.
- A migration that drops or renames a column breaks the running version. Split it into two releases.
- On Apple Silicon, build with `--platform linux/amd64` for an x86 server.
- Docker bypasses ufw for published ports. Publish only the reverse proxy's ports.

## Output

Report the preflight result, the deploy path, the tag deployed, the previous tag (the rollback point), the backup file's location, the verification results, and the owner's smoke-test list. Keep the reply short; `deploy.log` carries the detail.
