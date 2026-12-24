# kitty-ops

Server setup and tooling that both Kitty services share. This repo holds no app code.

## Run both services locally

`local/compose.yaml` runs the `develop` images of `kitty-backend` and `kitty-telegram-bot` on your machine, with Postgres, Redis, and the shared test bot. It publishes no port. Use it before a release and for the [smoke checklist](docs/smoke-checklist.md).

Set it up once: copy `local/.env.example` to `local/.env` and fill in the values. Git ignores `local/.env`. Never commit a token, a key, or a Telegram id.

Run each command from the repo root.

Pull the latest `develop` images:

```sh
docker compose -f local/compose.yaml pull
```

Start the stack. Migrations run first, and the command returns once the backend is healthy:

```sh
docker compose -f local/compose.yaml up -d --wait
```

Watch the logs:

```sh
docker compose -f local/compose.yaml logs -f backend bot
```

Stop the stack and keep the database:

```sh
docker compose -f local/compose.yaml down
```

Reset the database. This deletes the Postgres volume, so the next start begins empty:

```sh
docker compose -f local/compose.yaml down -v
```

For now, migrations run in a temporary `migrate` service: the pinned `dbmate` image, with the migrations from kitty-backend's `develop` branch on GitHub. It rebuilds on each start, so it always runs `develop`'s latest migrations. kitty-ops#13 replaces it with the backend image.
