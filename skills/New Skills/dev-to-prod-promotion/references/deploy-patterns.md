# Deploy Patterns

Pick one pattern per project and write it in the deploy notes. All three keep secrets on the server, record the rollback point, and back up before migrating.

| Pattern | Use when | Who builds | Image moves via | Automatic on push |
|---|---|---|---|---|
| **A. CI pipeline** | Code is on GitHub or GitLab and you want automatic, reviewed deploys | CI | Container registry | Yes (with approval gate) |
| **C. Laptop ships the image** | Solo project, VPS, no CI wanted | Your machine | SSH pipe (`docker save`) | No, you run one command |
| **B. Server builds from git** | No registry and no CI, and you want the server to build | The server | Git checkout | No |

Patterns A and C both call `scripts/deploy.sh`, which handles the backup, migration, health gate, automatic rollback, and deploy log. Pattern B builds on the server and then calls the same script.

Set up the server first with the `vps-server-setup` skill, once, before using any pattern.

## Pattern A: CI pipeline

Full setup, including the GitHub workflow, the secrets to store, and the production approval gate, is in `ci-cd.md`.

## Pattern C: deploy from your own machine

No registry, no CI. Build locally for the server's CPU type, send the image over SSH, and run the deploy script.

```sh
# on your machine, in the project folder
SHA=$(git rev-parse --short=12 HEAD)
docker buildx build --platform linux/amd64 --target prod -t app:$SHA --load .
docker save app:$SHA | gzip | ssh deploy@your.vps 'gunzip | docker load'
scp docker-compose.prod.yml deploy@your.vps:/srv/app/
scp scripts/deploy.sh deploy@your.vps:/srv/app/scripts/
ssh deploy@your.vps "cd /srv/app && chmod +x scripts/deploy.sh && ./scripts/deploy.sh $SHA"
```

- **Apple Silicon:** `--platform linux/amd64` is required when the VPS is x86. Without it the image runs on your laptop and fails on the server with an "exec format error".
- **Compose image line:** use `image: app:${APP_TAG:?set APP_TAG}` so it matches the local name. The script's registry pull is skipped automatically, and the local image is used.
- Keep `deploy.conf` on the server with `MIGRATE_CMD`. It is not sent with each deploy.

## Pattern B: server builds from git

```sh
cd /srv/app                              # a git checkout on the server
git fetch origin && git checkout <commit-sha>
APP_TAG=<commit-sha> docker compose -f docker-compose.prod.yml build app
./scripts/deploy.sh <commit-sha>
```

The checkout pins the code to one commit, so rollback still means redeploying a known SHA. Builds on the server are slower and less reproducible than A or C.

## Never in any pattern

- Copying `secrets/` from your laptop or from CI.
- Storing application secrets (database, external-service, or others) in CI variables. Those values are written once on the server.
- Running `docker compose up` without `-f docker-compose.prod.yml`.
- Disabling SSH host key checking (`StrictHostKeyChecking=no`) in a deploy job.
