# Development Standards

Each standard says what development does, what it must never do, and how it is checked. The checks are in `scripts/check_dev_setup.sh` (static) and `scripts/verify_dev_health.sh` (running stack), or are behavior tests you run by hand as described below.

## 1. Users

**Development is for the developer and the technical team.** Nothing in development is for end users, so the dev environment never needs real accounts, real contact details, or real sessions.

- Do: create local test accounts with reserved email addresses.
- Don't: connect development to the production identity provider or to real user accounts.
- Check: the static check warns on real-looking email domains in test data (section 2).

## 2. Data

**Development uses seed and mock data.** Real and sensitive user data belongs only in production.

- Do: write a seed script that creates fake records on reserved domains (`example.com`, `example.org`, `example.net`, `.test`, `.invalid`). Make it repeatable, so a fresh start recreates the same data.
- Do: keep the development database separate from production, with its own credentials.
- Don't: restore a production dump into development. A backup from production is anonymized first, or not used.
- Check: `check_dev_setup.sh` warns when seed or fixture files contain email addresses on other domains.

Reset the development data with `docker compose down -v` followed by `up`, then seed again. Run `down -v` only against development, never production.

## 3. Errors

**Development shows full detail. Production shows a polite message and records the detail on the server.**

- Development: the response includes the message, the file, the line, and the stack trace. This is what makes debugging fast.
- Production: the response includes a generic message and a request ID. The full detail goes to the server log, under the same request ID.
- Test by hand: trigger an error route in development and confirm the detail appears. Then run the production setting (`APP_ENV=production`) and confirm only the generic message appears.

Pattern (any language):

```
if APP_ENV == "development":
    respond { message, file, line, stack }
else:
    log { message, file, line, stack, request_id }
    respond { message: "Something went wrong.", request_id }
```

## 4. Build and speed

**Development code stays readable. Production code is optimized.**

- Development: unminified, with source maps kept local and hot reload on.
- Production: minified, cached, and built in a separate stage.
- Dockerfile: one base, a `dev` stage for development tools and the watcher, a `build` stage, and a `prod` stage that copies only the built output. The production image must not contain development dependencies or tools.
- Check: `check_dev_setup.sh` warns when the Dockerfile has no separate `dev` and `prod` stages.

## 5. Keys and access

**Development uses sandbox keys. Production uses real keys, HTTPS, and restricted access.**

- Do: use the test or sandbox credentials that each service provides. Keep them in `secrets/`.
- Do: use different credentials for development and production, and never copy production credentials into development.
- Don't: put live credentials, private keys, or access tokens in any project file.
- HTTPS: development may use plain HTTP on 127.0.0.1 only. For access from other devices over Tailscale, keep ports on 127.0.0.1 and use `tailscale serve` (tailnet-only HTTPS; never `tailscale funnel`; see `references/tailscale-dev-access.md`). Production requires HTTPS at the proxy (see the `vps-server-setup` skill).
- Check: `check_dev_setup.sh` fails on live-looking credentials in any project file or in `secrets/`.

## 6. Uptime

**Development may stop, restart, and rebuild at any time. Production is critical.**

- Do: write services so a fresh start recovers the state. Don't rely on a container that has been running for a long time.
- Do: keep the healthchecks, so a restart is visible as a failure rather than as a silent problem.
- Check: `verify_dev_health.sh` starts from cold and checks health.

## 7. Logging

**Development logs everything useful. Production logs only what matters and never fills the disk.**

- Development: `LOG_LEVEL=debug`. Log the requests, queries, and state changes needed to trace a problem.
- Production: `error` or `warn`, plus key business events. Rotate logs (the production compose reference caps log size).
- Always, both environments: never log passwords, tokens, cookies, `Authorization` headers, or personal data. Redact fields named like secrets. Mask email addresses in production logs.
- Check: `verify_dev_health.sh` warns when a service doesn't set `LOG_LEVEL`.

## 8. Developer-only features

**Hot reload, debug panels, and developer routes exist only in development.**

- Gate them with `APP_ENV=development`, or build them only in the `dev` stage, so the production build never contains them.
- Put optional developer helper services under a Compose profile (`profiles: ["dev-tools"]`). They start only when asked, and production never starts them.
- Test by hand: build the production image, run it, and request a developer route. It must return 404.

```sh
docker build --target prod -t myapp:prod-check .
docker run -d --rm --name prod-check -p 127.0.0.1:18080:3000 -e APP_ENV=production myapp:prod-check
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18080/<developer-route>   # expect 404
docker stop prod-check
```

## 9. Environment switch

**One variable, `APP_ENV`, decides the behavior.** Code never branches on the host name, on whether a file exists, or on a flag that only one developer knows about. Frameworks with their own variable get the same value.

## Summary table

| Standard | Development | Enforced by |
|---|---|---|
| Users | developers only | review (section 1) |
| Data | seed on reserved domains | `check_dev_setup.sh`, seed script |
| Errors | detailed when `APP_ENV=development` | manual test (section 3) |
| Build | unminified, dev stage | `check_dev_setup.sh` (Dockerfile stages) |
| Keys | sandbox only | `check_dev_setup.sh` (live-credential scan) |
| Uptime | cold start works | `verify_dev_health.sh` |
| Logging | `LOG_LEVEL=debug` | `verify_dev_health.sh` (warning) |
| Developer features | gated, not in prod image | manual test (section 8) |
