# Docker Compose Reference (Development)

The same four-network layout as production (see `service-security.md`), with development publishing. Paths follow an `apps/` and `services/` split; replace them with your own.

The backend subnet and the API's internal address are fixed so that the internal port can be bound to the backend network only (see `service-security.md`, "The internal port needs its own address").

```yaml
# docker-compose.dev.yml
services:
  landing:
    build: { context: ./apps/landing, target: dev }
    ports: ["127.0.0.1:3001:3000"]
    networks: [edge]
    environment:
      APP_ENV: development
      LOG_LEVEL: debug

  web:
    build: { context: ./apps/web, target: dev }
    ports: ["127.0.0.1:3002:3000"]
    networks: [edge, backend]
    environment:
      APP_ENV: development
      LOG_LEVEL: debug
      API_BASE_URL: http://172.29.10.20:4100
      API_KEY_FILE: /run/secrets/api_key
    secrets:
      - source: api_key_web
        target: api_key

  api:
    build: { context: ./services/api, target: dev }
    ports: ["127.0.0.1:4000:4000"]           # public port only; developer docs are served in development
    expose: ["4000"]
    networks:
      edge: {}
      backend:
        ipv4_address: 172.29.10.20           # the internal port listens only here
      data: {}
      egress: {}
    environment:
      APP_ENV: development
      LOG_LEVEL: debug
      PUBLIC_PORT: "4000"
      INTERNAL_BIND: "172.29.10.20"
      INTERNAL_PORT: "4100"
      DB_HOST: db
      DB_PASSWORD_FILE: /run/secrets/db_password
      CALLER_KEY_WEB_FILE: /run/secrets/api_key_web
      CALLER_KEY_WORKER_FILE: /run/secrets/api_key_worker
    secrets:
      - db_password
      - api_key_web
      - api_key_worker
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:4000/healthz"]
      interval: 5s
      timeout: 3s
      retries: 10

  worker:
    build: { context: ./services/worker, target: dev }
    networks: [backend, data, egress]        # no published ports
    environment:
      APP_ENV: development
      LOG_LEVEL: debug
      API_BASE_URL: http://172.29.10.20:4100
      API_KEY_FILE: /run/secrets/api_key
      DB_HOST: db
      DB_PASSWORD_FILE: /run/secrets/db_password
    secrets:
      - db_password
      - source: api_key_worker
        target: api_key
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:4200/healthz"]
      interval: 5s
      timeout: 3s
      retries: 10

  db:
    image: postgres:16.4-alpine              # pinned
    networks: [data]                         # no internet route, no published port
    environment:
      POSTGRES_USER: app_user
      POSTGRES_DB: app_dev
      POSTGRES_PASSWORD_FILE: /run/secrets/db_password
    secrets:
      - db_password
    volumes:
      - dev_db_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U app_user -d app_dev"]
      interval: 5s
      timeout: 3s
      retries: 10

  # Optional, OFF by default. Local access to the database, only when you need it.
  # Start with: COMPOSE_PROFILES=dev-db-access docker compose -f docker-compose.dev.yml up -d db-access-relay
  # It listens only on 127.0.0.1:15432 and forwards to the database. Stop it when done.
  db-access-relay:
    image: alpine/socat:1.8.0.3              # pinned; its entrypoint is socat
    profiles: ["dev-db-access"]
    command: ["TCP-LISTEN:5432,fork,reuseaddr", "TCP:db:5432"]
    networks: [data, dev-access]             # data reaches the database; dev-access receives host traffic
    ports: ["127.0.0.1:15432:5432"]

networks:
  edge: {}
  egress: {}
  backend:
    internal: true
    ipam:
      config:
        - subnet: 172.29.10.0/24
  data:
    internal: true
  dev-access: {}

secrets:
  db_password:
    file: ./secrets/db_password.txt
  api_key_web:
    file: ./secrets/api_key_web.txt
  api_key_worker:
    file: ./secrets/api_key_worker.txt

volumes:
  dev_db_data:
```

## Notes

- **The database has no internet route and no published port.** It is on `data` only. You don't need a port to query it: `docker compose -f docker-compose.dev.yml exec db psql -U app_user app_dev`.
- **Local access, only if you need it:** the `db-access-relay` service is off by default. When you start it, it listens on `127.0.0.1:15432` only, never on all interfaces, and it stops when you stop it. Its profile name starts with `dev-`, so the production preflight rejects it if it ever reaches a production file.
- **`dev-access`** exists only for that relay. The database never joins it.
- **Developer docs:** the API serves its Swagger or equivalent only when `APP_ENV=development`. The published port in development is what makes them reachable.
- **Internal port:** `4100` is never published. It listens only at `172.29.10.20`, on the `backend` network.
- **Access from other devices (Tailscale):** keep every `ports:` entry above bound to `127.0.0.1` and use `tailscale serve` (tailnet-only HTTPS, never Funnel) for `landing`, `web`, and the public `api` port `4000` only. Never expose `db-access-relay` (`127.0.0.1:15432`) or internal port `4100`. See `tailscale-dev-access.md`.

## Test the topology after `docker compose up`

Run these from inside containers. They check the layout, not the code.

```sh
# landing is on edge only: no name resolution for the database, no route to the internal address
docker compose -f docker-compose.dev.yml exec landing sh -c 'getent hosts db || echo "db not visible: expected"'
docker compose -f docker-compose.dev.yml exec landing sh -c 'wget -T 3 -qO- http://172.29.10.20:4100/healthz || echo "internal port unreachable: expected"'

# web is on backend: it reaches the internal port
docker compose -f docker-compose.dev.yml exec web sh -c 'wget -T 3 -qO- http://172.29.10.20:4100/healthz && echo "reachable: expected"'
```

If the landing page reaches the internal port, the `backend` subnet or the binding is wrong. Fix it before handing the environment over.

## Health

Every service needs a healthcheck. `verify_dev_health.sh` checks that they pass.
