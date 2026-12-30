---
name: dev-environment-setup
description: Set up a secure, production-like local development environment for any software project that runs in Docker Compose. Covers secrets kept in files and entered by hand (never in environment variables, command lines, or shell history), a health test that proves every container is healthy and locked down, safe access from other devices over Tailscale, sandbox or test credentials only, seed data with reserved domains, developer-only debugging features, verbose logs, and detailed errors for developers. Use this whenever the user starts or scaffolds a project; writes or fixes a docker-compose.yml or docker-compose.dev.yml; asks where to put an API key, password, or token for local development; moves secrets out of a .env file; wants to reach a dev server from another device via Tailscale; sets up seed or test data; asks how development should differ from production (errors, logging, builds, keys, debug tools, uptime); wants to check that containers are healthy; or says "local setup", "docker dev environment", or "my .env has passwords in it". Works with any language, framework, or third-party service.
---

# Dev Environment Setup

Build a development environment that is safe by default, behaves like production where it matters, and is easy to debug. Everything the app depends on is a local service or a sandbox, so a mistake in development can't touch real users, real money, or real data.

These rules apply to every stack and every service. Specific tools appear only as examples.

## Security rules

1. **Secrets live in files, never in environment variables.** Each secret is `./secrets/<name>.txt` holding only the raw value. Mount it with Compose `secrets:` at `/run/secrets/<name>`. Values under `environment:` show up in `docker inspect` and in logs.
2. **Secrets are entered by hand in an editor, never typed into a command.** See `references/entering-secrets.md`.
3. **`.env` holds non-sensitive settings only.** The test: if leaking this value would hurt, it is a secret. `*_FILE` pointers are paths, so they may go anywhere.
4. **One secret helper, file-only.** The app reads `<NAME>_FILE`, opens that path, and never falls back to a raw variable. Examples: `references/secret-helper.md`.
5. **Development uses sandbox or test credentials only.** Live credentials and private keys never enter a development project. `check_dev_setup.sh` fails on live-looking values anywhere in the project.
6. **Development talks only to local stand-ins or sandboxes.** When the app calls an external service, use that service's test mode or a local stand-in.
7. **Published ports bind to 127.0.0.1 by default.** Nothing in development listens on the LAN or public internet, and internal ports are not published at all. To reach dev mode from your other devices, keep ports on `127.0.0.1` and expose only app entry points (`landing`, `web`, public `api`) with `tailscale serve` — never `tailscale funnel` (see `references/tailscale-dev-access.md`). Direct binding to a Tailscale IP (`100.64.0.0/10`) for non-DB/relay services is opt-in only via `ALLOW_TAILSCALE=1`.
8. **Secrets stay out of git and build contexts.** `secrets/` is in `.gitignore` and `.dockerignore`, and is never tracked.
9. **Pinned images only.** No untagged images and no `:latest`.
10. **Secrets never appear in logs, error messages, or history.** The logger redacts secret-named fields and credentials.
11. **Services are split by network, and call each other with per-caller keys.** Use the four networks in `references/service-security.md`. Keep the public entry point separate from the internal port, and give each caller its own key. Rotate immediately after any suspected exposure (see `references/service-security.md`, "Rotation"). The proxy never authenticates users; the API checks every user request itself. The database has no internet route and no published port.

## Development standards

These separate development from production. Practices and the test for each are in `references/dev-standards.md`.

| Area | Development | Production (for contrast) |
|---|---|---|
| Users | Developers only | Real users |
| Data | Seed and mock data on reserved domains; no real records | Real, sensitive data |
| Errors | Message, file, line, and stack trace | Generic message and request ID; details in the server log |
| Build | Readable and unminified; source maps stay local | Minified, cached, optimized |
| Keys | Sandbox or test credentials | Live credentials, HTTPS mandatory, restricted access |
| Uptime | May restart at any time | Critical; downtime costs users and revenue |
| Logging | Verbose (debug) | Errors, warnings, and key events only |
| Debug tools | Hot reload and debug panels on | Off, and absent from the production build |

12. **Seed and test data use reserved domains** (`example.com`, `example.org`, `example.net`, `.test`, `.invalid`). A production dump never enters development unless it is anonymized first.
13. **Errors are detailed in development.** The error handler returns message, file, line, and stack only when `APP_ENV=development`.
14. **One environment switch: `APP_ENV`.** Frameworks with their own variable (`NODE_ENV`, `RAILS_ENV`, `DJANGO_SETTINGS_MODULE`, `ASPNETCORE_ENVIRONMENT`) get the same value.
15. **Verbose logs in development** (`LOG_LEVEL=debug`). Logs never contain passwords, tokens, or personal data. Production uses `error` or `warn`.
16. **Developer-only features are gated and kept out of production.** Hot reload, debug panels, and developer routes sit behind `APP_ENV=development` or a dev-only build stage, and are absent from the production image. Optional developer helper services start only under a Compose profile such as `dev-tools`.
17. **Development starts from cold with one command.** The stack comes up the same way every time. State is recreated by seeding, not carried over by hand.

## Workflow

1. **Inventory the config.** List every setting the app reads, and classify each as secret or non-secret (rule 3). When in doubt, treat it as a secret.
2. **Create each secret file empty, then fill it by hand.** Run `install -m 600 /dev/null secrets/<name>.txt`, then open it in an editor and paste the sandbox value. Details and the shell-history question: `references/entering-secrets.md`.
3. **List `secrets/` in both `.gitignore` and `.dockerignore`.**
4. **Add the secret helper** from `references/secret-helper.md` to the config module.
5. **Write the dev compose file** from `references/docker-compose-dev.md`. Give every service a healthcheck, publish only to 127.0.0.1, and put optional developer tools behind a profile. If the developer needs to open dev mode from other devices, set up `tailscale serve` for app entry points only (`references/tailscale-dev-access.md`).
6. **Make the runtime environment-aware:** error handler, logger, and adapters pointed at test mode or local stand-ins (rules 6, 13, 15).
7. **Add seed or test data** on reserved domains with no real records (rule 12). Make the seed step repeatable.
8. **Run the static check:** `bash scripts/check_dev_setup.sh <project>`. Fix every FAIL. Read every WARN, then fix it or record why it stays.
9. **Run the health test:** `bash scripts/verify_dev_health.sh`. It starts the stack from cold and checks health, port bindings, environment contents, file readability, and `APP_ENV`. Fix every FAIL and run it again. Don't hand the environment over until it passes. Optional developer profiles are included with `COMPOSE_PROFILES=dev-tools`. (With `tailscale serve`, no extra flag is needed; only if you opt into direct `100.64.0.0/10` binding for app services, pass `ALLOW_TAILSCALE=1` to both scripts.)
10. **Check behavior, not only configuration.** Trigger a test error in the running dev stack and confirm the full details appear. Confirm that a production build returns a generic message, and that developer-only routes return 404 there (see `references/dev-standards.md`).

## Gotchas

- Never put a secret under `environment:`, even in development.
- A secrets file holds only the value. `KEY=VALUE` inside it means the wrong text was pasted.
- `chmod 600` lets only the owner read the file. If the container runs as another user it can't read it either. Fix the UID as described in `docker-compose-dev.md`, and never loosen the mode.
- Any secret that was ever stored in plain text in `.env`, a committed file, or a chat must be rotated.
- Real-looking emails in seed data are a privacy risk even in development.
- Code editors keep their own copies of files. Check the editor's local-history and sync settings for the `secrets/` folder.
- Never use `tailscale funnel` for development; it exposes dev errors, debug panels, and developer docs to the public internet. Keep `db-access-relay` and internal API ports strictly local/internal.

## Out of scope

Application-level security (authentication, authorization, input validation, dependency and image vulnerability scanning) is not covered here.

## Output

Report the files created or changed, the secrets the user must fill in by hand, and the results of the static check and the health test. Keep the reply short; the files carry the detail.
