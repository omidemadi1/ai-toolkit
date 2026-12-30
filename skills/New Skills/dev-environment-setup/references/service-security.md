# Service Security: Networks, Exposure, and Keys

This answers how services should authenticate each other and what is exposed. The same design runs in development and production. Only exposure and sandbox settings differ.

## The options, and the recommendation

**Option 1 (recommended): private networks, per-caller keys, and the proxy as the only public door.**
- Network membership is the first control. A service that isn't on a network can't reach it, whatever its credentials.
- Each caller gets its own key. A leaked key exposes one caller's routes, not everything, and it can be rotated alone.
- The proxy is the only public entry point. It does TLS, routing, rate limits, and security headers.
- Cost: one key per caller pair, and a rotation step. Low.

**Option 2 (reject): one shared internal key, and service ports exposed directly.**
- One leak opens every internal route. Rotation touches every service at once.
- Direct service ports bypass the proxy's TLS, limits, and headers. In production that is an open door.
- Development can publish service ports to 127.0.0.1 for debugging. That's acceptable, because the keys and the network layout stay the same.

**Option 3 (later, not day one): a gateway plus per-service signed tokens (JWT).**
- Adds a component that must be run, scaled, and secured, plus key management for signing.
- Worth it when services must carry the end user's identity through calls, or when many teams share services. Until then it adds failure points without removing a real risk.
- Keep the gateway as a future step. The network layout here still applies under it.

Recommendation: start with option 1, and move to option 3 only when a concrete need appears.

## The internal port needs its own address

Network membership controls reachability between containers, not reachability to a port. A container on the same network can reach every port a service listens on. If the API's internal port listens on all addresses, a frontend on the public network can reach it even though it is not meant to.

So the internal listener binds to the address of the internal network only. The internal network gets a fixed subnet, and the API gets a fixed address on it. The API's internal port is then reachable only from containers attached to that network.

## Two different authentication problems

- **Browser to API.** The user's session or token is checked by the API on every request. This is user authentication. The proxy (Caddy) never does it, not even partly: a request that arrives through the proxy without a valid user token is rejected by the API.
- **Service to service.** Each caller presents its own key to the API's internal port. This is service authentication.

Don't mix them. A user token is not a service key, and a service key never reaches a browser.

## Development vs. production

| Concern | Development | Production |
|---|---|---|
| Network layout | same four networks | same four networks |
| Public entry | services published to 127.0.0.1 for debugging; optional tailnet-only `tailscale serve` for app entry points (see `tailscale-dev-access.md`) | only the reverse proxy, on 80 and 443 |
| Internal port | bound to the backend network's address only, not published | bound to the backend network's address only, not routed by the proxy |
| Database | on the internal `data` network only; no internet route; no published port | same |
| Local database access | `docker compose exec db ...`; optional relay bound to a specific 127.0.0.1 port, off by default | none; no public access |
| Keys | per-caller, sandbox values in `secrets/` | per-caller, real values written once on the server |
| Swagger or developer docs | served only when `APP_ENV=development` | not served |
| TLS | plain HTTP on 127.0.0.1 (HTTPS via `tailscale serve` for other tailnet devices) | HTTPS at the proxy, HSTS on |
| Rate limits and headers | optional | required at the proxy |

Keep the topology identical so that promotion changes configuration, not structure.

## Keys

- One key per caller pair, for example `api_key_web` and `api_key_worker`.
- Mount each key only into its caller and into the API that checks it.
- The API compares keys in constant time, and never logs them.
- Rotate by accepting the new key alongside the old one, deploying the caller, then removing the old key.
- Frontend build configuration must not expose internal keys, including through "public" environment prefixes.

## What the dev check covers

`check_dev_setup.sh` and `verify_dev_health.sh` check that secrets stay out of the environment and that ports are bound to 127.0.0.1 (or `100.64.0.0/10` for non-DB/relay services when `ALLOW_TAILSCALE=1`). They do not check the topology. Confirm it by hand with the test in `docker-compose-dev.md`.

## Rotation

**Policy: rotate immediately after any suspected exposure.** Don't wait to confirm. Suspected exposure includes a key pasted into a chat or a document, committed to Git, printed to a terminal someone else could see, written to a log, copied to a machine you no longer control, or a machine that held it being lost or reset.

Procedure:
1. Create the new key with a cryptographically secure generator (for example `openssl rand -base64 32`).
2. Write the new value into the caller's secret file by hand (`references/entering-secrets.md`).
3. Revoke the old key now: remove it from the API's accepted keys and restart the API. For a suspected exposure there is no overlap window, because the old key must stop working immediately.
4. Restart the caller so it reads the new key. The caller's requests fail briefly.
5. Verify: the caller succeeds, and the old key is rejected. Check the status code only, and never print either key.
6. If the key belongs to an external service, rotate it there too.
7. Find where the old value may have spread: shell history (`check_dev_setup.sh` reports it), logs, Git history, and chat transcripts. Remove the copies. A key that was already rotated and removed is no longer a live risk, but the copies still should not stay around.
8. Keep a private note of the date and reason. Never record the key.

**Planned rotation** is not needed while only you have access. When more people get access, choose an interval, for example every few months. Use the same procedure, with one change: accept the new key alongside the old one while the caller is redeployed, then remove the old key. Keep that overlap to minutes, not days.
