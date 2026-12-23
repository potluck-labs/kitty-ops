# kitty-ops

Server setup and release tooling for Kitty. This repo holds no app code.

## Run both services locally

`local/compose.yaml` runs the `develop` images of the backend and the bot together, with Postgres, a one-off `migrate` service, and Redis, on one private network. No port is published. The bot long-polls Telegram with the shared test bot and reaches the backend at `http://backend:3000`. Use it for the [smoke checklist](docs/smoke-checklist.md) before each release.

You need Docker with Compose 2.24 or later.

### One-time setup

1. Both GHCR packages are private for now, so log in with a GitHub personal access token that has `read:packages`. Skip this once both packages are public.

   ```sh
   docker login ghcr.io -u <your GitHub username>
   ```

2. Copy `local/.env.example` to `local/.env` and fill in every value. Git ignores `local/.env`. The test bot's token and the Telegram user ids are in the shared password manager. Never commit them.

Only one process can long-poll a bot token at a time. If you both run the stack, the second bot gets `409 Conflict`, so agree who runs it.

### Commands

Run these in the `local` directory.

```sh
docker compose pull              # pull the latest develop images
docker compose up -d --wait      # start, and wait until the backend is healthy
docker compose logs -f bot       # follow the bot's logs
docker compose down              # stop, and keep the database
docker compose down --volumes    # stop, and delete the database
```

`up` starts Postgres, runs `migrate`, and starts the backend only if `migrate` exits 0. The bot starts once the backend is healthy.

From the repo root, `bash local/check.sh` runs the static checks that CI also runs. They need Docker and Node, start nothing, and check that the Compose file is valid, no service publishes a port, migrations run before the backend, all services share one network, the env file is ignored, and the example holds no values.

### Known gaps

The stack doesn't start yet, because of two things in the backend:

- The backend `develop` image ships neither dbmate nor `db/migrations`, so `migrate` exits 1 and the backend never starts. The `migrate` command in `local/compose.yaml` mirrors the backend's `db:migrate` script. Update it when kitty-backend#13 ships migrations in the image.
- Nothing sets the `kitty_app` password. The migration creates the role with no password, so even after migrating, the backend's health check fails with `password authentication failed for user "kitty_app"`. How the password is set is still open.
