# Smoke checklist

No PR runs this checklist, release PRs included. Its first run is before going to production, in milestone 8.

Run it by hand with the shared test bot against the current `develop` images of `kitty-backend` and `kitty-telegram-bot`. Every step must pass. If one fails, fix it before going to production.

You need:

- `local/.env` filled in, as in "Run both services locally" in the README. It holds the test bot's token.
- Two Telegram accounts. The first is on `ALLOWED_USERS` in `local/.env`. The second is not.

Run each command from the repo root.

## Steps

1. **Pull the latest `develop` images and start from an empty database.**

   ```sh
   docker compose -f local/compose.yaml down -v
   docker compose -f local/compose.yaml pull
   docker compose -f local/compose.yaml up -d --wait
   ```

   Passes when `up` exits 0, `migrate` exited 0, and the backend shows `healthy` in `docker compose -f local/compose.yaml ps -a`.

2. **From the account on `ALLOWED_USERS`, `/start` shows the privacy notice with an "I agree" button.**

   Send `/start` to the test bot in a private chat. Passes when the bot sends the privacy notice, which starts "Kitty privacy notice, version 1", and its last message has one button, **I agree**.

3. **"I agree" signs up, and the bot confirms it.**

   Tap **I agree**. Passes when the bot replies "You're signed up. Welcome to Kitty!"

4. **A second "I agree" says "You're already signed up."**

   Tap the same **I agree** button again. Passes when the bot replies "You're already signed up."

5. **From the account not on `ALLOWED_USERS`, `/start` gets no reply.**

   Send `/start` to the test bot in a private chat. Passes when the bot sends nothing, not even an error, within a minute.

When you are done, stop the stack with `docker compose -f local/compose.yaml down`.

## When a step fails

- The reply "Something went wrong on our side. Please send /start again shortly." means the bot couldn't reach the backend or got an error from it.
- No reply at all in steps 2 to 4 can mean the account isn't on `ALLOWED_USERS`, or the bot isn't running. The bot exits at start if a setting is missing or wrong, or if the test bot has privacy mode off.

Read the logs with `docker compose -f local/compose.yaml logs backend bot`.
