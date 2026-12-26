# Networks, Exposure, and Service Authentication (Production)

## Topology

Four networks. Each service joins only the networks it needs.

| Network | Internal? | Who joins | Purpose |
|---|---|---|---|
| `edge` | no | `caddy`, public apps, the API's public port | Public ingress |
| `backend` | **yes**, fixed subnet | `web`, `api`, `worker` | Service-to-service calls |
| `data` | **yes** | `api`, `worker`, `db` | Database access only |
| `egress` | no | `api`, `worker` | Outbound calls to external services |

Rules:
- Only the reverse proxy publishes ports (80 and 443). Every other service uses `expose:` or nothing.
- Data services (database, cache, queue) join only internal networks. `preflight_prod.sh` fails when they don't.
- Frontends are not on `data`, so they cannot reach the database.

## The internal port needs its own address

Network membership controls which containers can reach each other. It does not protect a port. A container on `edge` can reach any port that the API listens on, on any network the API is attached to. So if the API's internal port listens on all addresses, `landing` (on `edge`) can reach it.

The fix is to bind the internal listener to the address of the `backend` network only:

- `backend` gets a fixed subnet, so the API can have a fixed address on it.
- The API listens on the public port on all addresses (reachable on `edge`), and on the internal port **only at its `backend` address** (`INTERNAL_BIND`).
- `landing` is on `edge` but not on `backend`, so it has no route to the internal address at all.

The proxy routes to the public port only, and also answers `/internal/*` with 404 as a second layer.

## Service-to-service authentication

- Each caller gets its own key. A shared key means one leaked key opens every route.
- The API validates the caller's key on every internal request, in a header such as `X-Api-Key`.
- Keys are secrets: files in `secrets/`, mounted only into the caller and the API that checks them.
- Browsers never receive an internal key. Frontend build configuration must not expose one, including through "public" environment prefixes.
- Rotate immediately after any suspected exposure, with no overlap window. Revoke the old key, restart the API, then restart the caller with the new key. The full procedure is in `dev-environment-setup/references/service-security.md`, section "Rotation". Planned rotation (when more people have access) uses a short overlap window.

## Browser-to-API authentication

This is separate. The user's session or token is checked by the API itself, on every request.

Caddy does TLS, routing, the `/internal/*` block, and (when configured) rate limits and security headers. Caddy never checks a session, token, or cookie, and it must not be relied on for that. A request that reaches the API without a valid user token must be rejected by the API, even though it came through the proxy.

## Example

```yaml
services:
  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    ports: ["80:80", "443:443"]
    networks: [edge]

  landing:
    image: ghcr.io/acme/app/landing:${APP_TAG:?set APP_TAG}
    restart: unless-stopped
    expose: ["3000"]
    networks: [edge]

  web:
    image: ghcr.io/acme/app/web:${APP_TAG:?set APP_TAG}
    restart: unless-stopped
    expose: ["3000"]
    networks: [edge, backend]
    environment:
      API_BASE_URL: http://172.28.10.20:4100
      API_KEY_FILE: /run/secrets/api_key
    secrets:
      - source: api_key_web
        target: api_key

  api:
    image: ghcr.io/acme/app/api:${APP_TAG:?set APP_TAG}
    restart: unless-stopped
    expose: ["4000"]
    networks:
      edge: {}
      backend:
        ipv4_address: 172.28.10.20
      data: {}
      egress: {}
    environment:
      PUBLIC_PORT: "4000"
      INTERNAL_BIND: "172.28.10.20"
      INTERNAL_PORT: "4100"
      CALLER_KEY_WEB_FILE: /run/secrets/api_key_web
      CALLER_KEY_WORKER_FILE: /run/secrets/api_key_worker
    secrets:
      - api_key_web
      - api_key_worker

  worker:
    image: ghcr.io/acme/app/worker:${APP_TAG:?set APP_TAG}
    restart: unless-stopped
    networks: [backend, data, egress]
    environment:
      API_BASE_URL: http://172.28.10.20:4100
      API_KEY_FILE: /run/secrets/api_key
    secrets:
      - source: api_key_worker
        target: api_key

  db:
    image: postgres:16.4-alpine
    restart: unless-stopped
    networks: [data]

networks:
  edge: {}
  egress: {}
  backend:
    internal: true
    ipam:
      config:
        - subnet: 172.28.10.0/24
  data:
    internal: true

secrets:
  api_key_web:
    file: ./secrets/api_key_web.txt
  api_key_worker:
    file: ./secrets/api_key_worker.txt
```

Caddyfile:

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

## Checks

`scripts/preflight_prod.sh` enforces:
- No service runs under a development profile (`dev`, `development`, `debug`, `local`, `test`, `tools`, `devtools` as a profile name), and `.env` doesn't activate one through `COMPOSE_PROFILES`.
- Data services (names such as `db`, `postgres`, `redis`, `mongo`) join only internal networks and declare their networks. If the networks can't be read, the check fails rather than passing.
- Only the reverse proxy publishes ports.

The check reads networks written as a list (`[a, b]`), as a mapping (`name:`), or as a single name. It cannot read every YAML layout, so keep to these forms.

It does not check the binding of the internal listener. Confirm it with the test in `dev-environment-setup/references/docker-compose-dev.md`, and run the same test in production after the first deploy.
