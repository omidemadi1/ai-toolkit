# Docker Compose Reference (Production)

Use this pattern for the **production** environment. Secrets are host-resident Docker Secrets with `chmod 600`. Non-sensitive settings may come from `.env` on the host.

Keep service names (`app`, `db`) and secret names identical to `docker-compose.dev.yml`.

```yaml
# docker-compose.prod.yml
services:
  app:
    # Pattern A: image pulled from the registry. APP_TAG is a commit SHA or release tag.
    # Pattern B (build on the server): replace this with
    #   build: { context: ., target: prod }
    # and keep the same image name as a local tag.
    image: ghcr.io/your-org/your-app:${APP_TAG:?set APP_TAG to a release tag or commit SHA}
    restart: unless-stopped
    expose:
      - "3000"                 # reached only through the reverse proxy
    env_file:
      - path: .env             # non-sensitive production settings only
        required: false
    environment:
      APP_ENV: production
      LOG_LEVEL: error
      DB_HOST: db
      DB_PORT: "5432"
      DB_USER: app_user
      DB_NAME: app_prod
      # Pointers to secret files. Never put the values here.
      DB_PASSWORD_FILE: /run/secrets/db_password
      EXTERNAL_API_KEY_FILE: /run/secrets/external_api_key
      OTHER_SERVICE_PASSWORD_FILE: /run/secrets/other_service_password
    secrets:
      - db_password
      - external_api_key
      - other_service_password
    healthcheck:
      # The app must expose a health endpoint. Use a command the image actually contains.
      test: ["CMD", "<health-check-command>"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 20s
    mem_limit: 512m           # set per app
    security_opt:
      - no-new-privileges:true
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    depends_on:
      db:
        condition: service_healthy
    networks:
      - internal              # database access
      - proxy                 # reverse proxy access and outbound calls (external services)

  db:
    image: postgres:16.4-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: app_user
      POSTGRES_DB: app_prod
      POSTGRES_PASSWORD_FILE: /run/secrets/db_password
    secrets:
      - db_password
    volumes:
      - prod_db_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U app_user -d app_prod"]
      interval: 10s
      timeout: 5s
      retries: 5
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    # No ports: section. The database is reachable only on the internal network.
    networks:
      - internal

secrets:
  db_password:
    file: ./secrets/db_password.txt
  external_api_key:
    file: ./secrets/external_api_key.txt
  other_service_password:
    file: ./secrets/other_service_password.txt

volumes:
  prod_db_data:

networks:
  internal:
    internal: true            # no route to the internet
  proxy:
    name: proxy
    external: true            # create once: docker network create proxy
```

## Notes

- **Placeholders:** replace `<health-check-command>` and `your-org/your-app`. The check script fails on any leftover `<...>`.
- **Pin every image,** including the database. Check the registry for the current patch release.
- **`mem_limit`** is a starting point. Measure the app under load before settling on a value.
- **The reverse proxy** is Caddy. It joins the `edge` network, handles TLS and routing, and forwards to the app services. It does not authenticate users. The proxy is defined in `network-and-auth.md`.

## Security checklist for production

- `chmod 600 ./secrets/*.txt` on the server, and the files are not tracked by git.
- `./secrets/` is not overwritten by `git pull` or by CI.
- `db` has no `ports:` and sits only on the `internal` network.
- No service runs under a development profile, and `.env` doesn't activate one.
- Every image has a pinned tag, and the app image has the commit SHA or release tag.
- The app container has a healthcheck and `no-new-privileges`.
- `docker compose down -v` has never been run against this project.

## Several app services (for example a frontend and a backend)

Give each app service its own image name, and tag them all with the same `${APP_TAG}`. A release is one commit, so one tag covers every service built from it:

```yaml
  web:
    image: ghcr.io/acme/app/web:${APP_TAG:?set APP_TAG}
  api:
    image: ghcr.io/acme/app/api:${APP_TAG:?set APP_TAG}
```

Then list them in `deploy.conf`: `SERVICES="web api"` and `MIGRATE_SERVICE=api`. `scripts/deploy.sh` deploys, health-checks, and rolls back all of them together. Every service needs its own healthcheck. The database is not in `SERVICES`, because its image is pinned separately.

For the full network layout (edge, backend, data, egress), the internal-address binding, per-caller service keys, and the Caddyfile for several hostnames, see `network-and-auth.md`.
