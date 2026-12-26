# Docker Compose and the Proxy: One Application, Several Services

One server runs one application, which can have several services: the landing page, a web app, an API, a worker, a database, and the reverse proxy. They run in one Compose project in `/srv/app`.

The network layout and the service-key design are the same as in `dev-to-prod-promotion/references/network-and-auth.md`. Summary:

| Network | Internal? | Who joins |
|---|---|---|
| `edge` | no | `caddy`, `landing`, `web`, the API's public port |
| `backend` | **yes** | `web`, `api`, `worker` (service-to-service calls) |
| `data` | **yes** | `api`, `worker`, `db` |
| `egress` | no | `api`, `worker` (outbound calls to external services) |

Only `caddy` publishes ports (80 and 443). The `backend` network has a fixed subnet, and the API's internal listener binds to its address on that subnet only. The proxy never routes to it. Without that binding, a container on `edge` could reach the internal port, because network membership does not restrict individual ports.

## Who checks what

- **Caddy** terminates HTTPS, routes each hostname to its service, blocks `/internal/*`, and keeps the internal port unreachable from the public network.
- **Caddy does not authenticate users.** It never checks a session, a token, or a cookie. Every user request is authenticated by the API itself, and an unauthenticated request must be rejected there, even though it passed through Caddy.
- **Service-to-service calls** use per-caller keys on the `backend` network. They never pass through Caddy.

## Caddyfile

One block per public hostname. Caddy gets and renews certificates once the DNS records point at the server.

```
www.example.com {
    reverse_proxy landing:3000
}

app.example.com {
    reverse_proxy web:3000
}

api.example.com {
    @internal path /internal/*
    respond @internal 404
    reverse_proxy api:4000
}
```

## Order of operations

1. Point the DNS A records at the server's IPv4 address, and wait until they resolve.
2. Deploy the stack with `dev-to-prod-promotion/scripts/deploy.sh`. Set `SERVICES` in `deploy.conf` to every application service (for example `"landing web api worker"`).
3. Start Caddy after DNS resolves, or it will fail to get certificates: `docker compose -f docker-compose.prod.yml up -d caddy`.
4. Check: `curl -I https://www.example.com`, `curl -I https://api.example.com/healthz`, and `curl -I https://api.example.com/internal/anything` (must return 404).

## Rules

- Only `caddy` publishes ports. A `ports:` entry on any other service opens it to the internet, whatever the firewall says.
- Caddy does not authenticate users. Don't treat the proxy as the login check for the API.
- The database is on `data` only. Frontends are not on `data`, so they cannot reach it.
- The API's internal listener binds to its `backend` address only (see `network-and-auth.md`). Test it after the first deploy: from `landing`, the internal address must be unreachable.
- `caddy_data` holds the certificates. Back it up, or a rebuild can hit certificate rate limits.
