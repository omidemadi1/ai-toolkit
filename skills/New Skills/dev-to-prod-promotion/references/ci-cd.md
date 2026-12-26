# CI/CD for Production (Pattern A)

The pipeline runs in this order: **test, build, deploy (after approval), verify**. Images are tagged with the commit SHA. Only the `main` branch deploys.

CI holds only what it needs to reach the server. The application's secrets stay in `/srv/app/secrets` on the VPS.

## What CI holds, and what it does not

| Holds (GitHub `production` environment secrets) | Does not hold |
|---|---|
| `VPS_SSH_KEY`: a deploy-only private key | Database passwords |
| `VPS_HOST`, `VPS_USER` | Application secrets |
| `VPS_KNOWN_HOSTS`: the server's host key | Other application secrets |
| `GITHUB_TOKEN` (built in, for pushing the image) | Anything in `secrets/` |

## Setup, once

1. **Create a deploy key** on your machine, used only for CI:
   ```sh
   ssh-keygen -t ed25519 -f ci_deploy_key -C "ci-deploy" -N ""
   ```
   Add `ci_deploy_key.pub` to `/home/deploy/.ssh/authorized_keys` on the VPS. Store the private key in the `VPS_SSH_KEY` secret. Then delete the local copy.

2. **Record the server's host key** and check its fingerprint on the server itself:
   ```sh
   ssh-keyscan -t ed25519 your.vps.example          # output goes into VPS_KNOWN_HOSTS
   # on the server:
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```
   The fingerprints must match before you save the line. Pinning the key blocks man-in-the-middle attacks on deploy.

3. **Create the environment.** GitHub → Settings → Environments → New environment named `production`. Add yourself under **Required reviewers**. Put `VPS_SSH_KEY`, `VPS_KNOWN_HOSTS`, `VPS_HOST`, and `VPS_USER` here, not at repository level, so only approved production runs can read them.

4. **Lowercase image names.** Registry image names must be lowercase. If the repository name has capitals, use a lowercase name for each image.

5. **Server login to the registry** (only if the image is private). Run once on the VPS, as `deploy`, with a token that has `read:packages`. The token stays in Docker's credential store.

## Workflow

`.github/workflows/ci-cd.yml`:

```yaml
name: ci-cd

on:
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: production-deploy
  cancel-in-progress: false      # never cancel a deploy that is halfway through

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Run tests
        run: <your test command>   # e.g. npm test, pytest, go test ./...

  build:
    needs: test
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    steps:
      - uses: actions/checkout@v4
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      # One build step per service image. Adjust the context folders to your layout.
      # All images carry the same commit SHA, so one release is one tag across services.
      - uses: docker/build-push-action@v6
        with:
          context: ./web
          target: prod
          push: true
          tags: ghcr.io/${{ github.repository }}/web:${{ github.sha }}
      - uses: docker/build-push-action@v6
        with:
          context: ./api
          target: prod
          push: true
          tags: ghcr.io/${{ github.repository }}/api:${{ github.sha }}

  deploy:
    needs: build
    runs-on: ubuntu-latest
    environment: production        # waits for a required reviewer to approve
    steps:
      - uses: actions/checkout@v4
      - uses: webfactory/ssh-agent@v0.10.0   # pin to a current release
        with:
          ssh-private-key: ${{ secrets.VPS_SSH_KEY }}
      - name: Trust the server (pinned host key)
        run: |
          mkdir -p ~/.ssh
          printf '%s\n' "$VPS_KNOWN_HOSTS" >> ~/.ssh/known_hosts
        env:
          VPS_KNOWN_HOSTS: ${{ secrets.VPS_KNOWN_HOSTS }}
      - name: Copy compose file and deploy script
        run: |
          ssh "$VPS_USER@$VPS_HOST" 'mkdir -p /srv/app/scripts'
          scp docker-compose.prod.yml "$VPS_USER@$VPS_HOST:/srv/app/"
          if [ -f Caddyfile ]; then scp Caddyfile "$VPS_USER@$VPS_HOST:/srv/app/"; fi
          scp scripts/deploy.sh "$VPS_USER@$VPS_HOST:/srv/app/scripts/"
        env:
          VPS_USER: ${{ secrets.VPS_USER }}
          VPS_HOST: ${{ secrets.VPS_HOST }}
      - name: Deploy the new tag
        run: ssh "$VPS_USER@$VPS_HOST" "cd /srv/app && chmod +x scripts/deploy.sh && ./scripts/deploy.sh '$IMAGE_TAG'"
        env:
          VPS_USER: ${{ secrets.VPS_USER }}
          VPS_HOST: ${{ secrets.VPS_HOST }}
          IMAGE_TAG: ${{ github.sha }}
      - name: Verify the public endpoint
        run: curl --fail --silent --show-error --retry 5 --retry-delay 5 "$PUBLIC_URL/healthz"
        env:
          PUBLIC_URL: ${{ vars.PUBLIC_URL }}   # e.g. https://api.example.com
```

`VPS_HOST`, `VPS_USER`, and `VPS_KNOWN_HOSTS` are shown as secrets above for simplicity. Store `VPS_HOST` and `VPS_USER` as environment variables if you prefer.

## What happens when something fails

- **Tests fail:** nothing is built or deployed.
- **Build fails:** nothing is deployed.
- **Reviewer does not approve:** the deploy job waits. You can reject it.
- **New version fails its health check:** `deploy.sh` rolls back to the previous tag, and the job fails. The red job is the signal to look at `deploy.log` on the server.
- **Migration fails:** the new version is never started. The backup from before the migration is on the server.

## Rules that keep it safe

- Never add an application secret to this workflow. If a deploy needs one, it lives in the server's `secrets/` folder.
- Do not add `StrictHostKeyChecking=no` to any step.
- Pin third-party actions to a release. For stricter setups, pin to the full commit SHA.
- Keep `deploy.conf` (with `SERVICES`, `MIGRATE_SERVICE`, `MIGRATE_CMD`) on the server. Changing a migration command should be a reviewed change in the repo, not a secret.
