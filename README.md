# kitty-ops

Server setup and tooling that both Kitty services share. This repo holds no app code.

## Run both services locally

`local/compose.yaml` runs the `develop` images of `kitty-backend` and `kitty-telegram-bot` on your machine, with Postgres, Redis, and the shared test bot. It publishes no port. Use it to try both services together, or to test a release by hand with the [manual test checklist](docs/manual-test-checklist.md). The [smoke checklist](docs/smoke-checklist.md) uses it too, but no PR runs that checklist. Its first run is before going to production, in milestone 8.

Set it up once: copy `local/.env.example` to `local/.env` and fill in the values. Git ignores `local/.env`. Never commit a token, a key, or a Telegram id.

Run each command from the repo root.

To run a release instead of `develop`, set `BACKEND_VERSION` and `BOT_VERSION` in `local/.env`, such as `BACKEND_VERSION=1.2.0`. Reset the database when you change to an older version, because migrations only go forward. Leave both empty to go back to `develop`, which the smoke checklist needs.

Pull the images:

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

Before the backend starts, the `migrate` service runs the migrations from the same `kitty-backend` image that the backend runs, logging in as `kitty_owner`, as the production stack does.
