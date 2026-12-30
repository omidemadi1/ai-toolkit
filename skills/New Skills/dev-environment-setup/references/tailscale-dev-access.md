# Reaching Dev Mode Over Tailscale

Use this when you want to open a local development environment from your other devices (phone, tablet, second laptop) without exposing anything to the LAN or public internet.

## Recommended method: `tailscale serve`

Keep every Docker port bound to `127.0.0.1` and let `tailscale serve` proxy tailnet-only HTTPS traffic to your app entry points.

Benefits:
- **Zero Docker changes:** `docker-compose.dev.yml` stays `127.0.0.1`-only, and both check scripts pass with default settings.
- **Automatic HTTPS:** Tailscale terminates TLS using your MagicDNS name (`https://<machine>.<tailnet>.ts.net`), so `Secure` cookies and browser APIs behave like production.
- **Tailnet-only:** Only devices allowed by your Tailscale ACLs can reach it.
- **No startup race:** Containers start even when Tailscale is down or its IP changes.

### Expose app entry points only

Expose only the user-facing services (`landing`, `web`, and the public `api` port):

```sh
# Example matching docker-compose-dev.md
tailscale serve --bg --https=3001 http://127.0.0.1:3001   # landing
tailscale serve --bg --https=3002 http://127.0.0.1:3002   # web
tailscale serve --bg --https=4000 http://127.0.0.1:4000   # api (public port only)
```

Or serve the main web app on default HTTPS (`443`) and proxy `/api` to the public API port so everything shares one origin (avoids CORS setup):

```sh
tailscale serve --bg http://127.0.0.1:3002
tailscale serve --bg --set-path=/api http://127.0.0.1:4000
```

Check what is exposed, and turn it off when you are done:

```sh
tailscale serve status    # confirm each entry says "(tailnet only)"
tailscale serve reset     # stop serving everything
```

> **Never use `tailscale funnel` for development.** Funnel publishes your dev server to the public internet, exposing detailed stack traces, debug panels, seed data, and developer docs.

### What must stay local or internal

Do **not** serve or publish these over Tailscale:
- **Database (`db`):** no published port; stays on the internal `data` network only.
- **Database relay (`db-access-relay`):** stays strictly on `127.0.0.1:15432` and off by default.
- **Internal API port (`4100`):** stays bound to `172.29.10.20` on the `backend` network only.

## App settings to adjust for remote dev devices

When your browser runs on another device, `127.0.0.1` points to that device, not the dev host:

- **Browser API base URL:** point the frontend's public API URL to `https://<machine>.<tailnet>.ts.net:4000` (or `/api` if proxied on one origin). Keep server-side `web -> api` calls on `http://172.29.10.20:4100` inside Docker.
- **CORS / allowed origins:** when `APP_ENV=development`, allow your exact `https://<machine>.<tailnet>.ts.net` origin (do not combine `*` with credentials).
- **Dev server host checks & HMR:** frameworks like Vite (`server.allowedHosts`) or Next.js (`allowedDevOrigins`) may block `.ts.net` Host headers or break hot reload WebSockets. Add your `.ts.net` hostname in dev config only, and keep production config untouched.
- **MagicDNS & HTTPS certificates:** enable MagicDNS and HTTPS certificates in the Tailscale admin console so `tailscale serve` can issue certs for `<machine>.<tailnet>.ts.net`.
- **Tailscale ACLs:** keep access scoped to your own devices/user (avoid sharing dev ports broadly). Dev mode shows full error traces and developer docs.

## Quick check

1. Run `tailscale serve status` and confirm every route is marked `(tailnet only)` (no Funnel).
2. Confirm Docker ports are still loopback-only (`docker compose -f docker-compose.dev.yml ps`, or run `bash scripts/verify_dev_health.sh --no-start`).
3. Open `https://<machine>.<tailnet>.ts.net:<port>` from a second device on your tailnet and confirm the app loads (and dev-only API requests reach the API).

## Alternative (opt-in only): direct Tailscale IP binding

Use this only when a tool cannot run behind `tailscale serve`. Bind that specific app service port in Compose to your host's Tailscale IP (`100.64.0.0/10`, RFC 6598 CGNAT) — never `0.0.0.0` or a LAN IP:

```yaml
ports: ["100.x.y.z:3002:3000"]   # replace with your host's tailscale ip -4
```

Then run the checks with opt-in enabled:

```sh
ALLOW_TAILSCALE=1 bash scripts/check_dev_setup.sh <project>
ALLOW_TAILSCALE=1 bash scripts/verify_dev_health.sh   # or set ALLOW_TAILSCALE=1 in verify.conf
```

Trade-offs compared to `tailscale serve`:
- Traffic is plain HTTP (no automatic TLS cert).
- Containers fail to start if `tailscale0` is not up or the IP changes.
- Both check scripts still **FAIL** on `0.0.0.0`, `::`, LAN IPs, and any database/relay service (`db`, `db-access-relay`, etc.) bound beyond `127.0.0.1`.
