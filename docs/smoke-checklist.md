# Smoke checklist

Run this by hand before each release PR from `develop` into `main`, with the shared test bot and the local Compose stack. See "Run both services locally" in the [README](../README.md) for the setup. Every step must pass. Note the image digests from step 1 in the release PR.

You need two Telegram accounts: one whose id is in `ALLOWED_USERS` in `local/.env`, and one whose id is not.

Run the commands in the `local` directory.

1. Pull the latest `develop` images and start from an empty database.

   ```sh
   docker compose down --volumes
   docker compose pull
   docker compose up -d --wait
   docker compose images            # note the image digests
   ```

   `up` exits 0, and the backend shows as healthy in `docker compose ps`.

2. From the account on `ALLOWED_USERS`, send `/start` to the test bot in a private chat. The bot shows the privacy notice, and its last message has an "I agree" button.

3. Tap "I agree". The bot signs you up and replies "You're signed up. Welcome to Kitty!"

4. Tap "I agree" again. The bot replies "You're already signed up."

5. From the account not on `ALLOWED_USERS`, send `/start`. The bot doesn't reply. `docker compose logs bot` shows no line for it.

When you're done, stop the stack with `docker compose down --volumes`, so the shared test bot stops polling.
