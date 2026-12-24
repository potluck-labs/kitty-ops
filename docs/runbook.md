# Server runbook

How to build the Kitty server from scratch, and how to bring it back after a reboot. Either developer can follow it alone. No server address, password, or passphrase goes in this repo. They live in the shared password manager.

The server runs Ubuntu 24.04. The Postgres data lives on a LUKS-encrypted volume that one of us unlocks by hand after every reboot (ADR 0010). Until then, Docker and every Kitty container stay down (local ADR 0001).

## Bring the server back after a reboot

1. Log in as yourself: `ssh <you>@<server>`. Root login is off.
2. Unlock the volume, mount it, and start Docker:

   ```sh
   sudo kitty-unlock
   ```

   Paste the passphrase from the shared password manager entry "Kitty LUKS volume" when it asks. It shows nothing as you type. A wrong passphrase prints "No key available with this passphrase". Run it again.

3. Docker now starts every container that was running before the reboot, the backend and bot stacks together. The bot may start alongside the backend. It doesn't wait: if the backend doesn't answer yet, the bot logs "The backend gave no usable answer to GET /health", starts anyway, and retries each call to the backend for up to 30 seconds. Still check the backend stack first, then the bot stack. List the stacks and their Compose files:

   ```sh
   sudo docker compose ls --all
   ```

   Then look at the backend's containers. Use the backend's name from the list in place of `<backend>`:

   ```sh
   sudo docker ps --all --filter label=com.docker.compose.project=<backend> \
     --format 'table {{.Names}}\t{{.Status}}'
   ```

   Wait until the backend shows `(healthy)`. If a container shows `Exited`, start the stack's containers as they were deployed:

   ```sh
   sudo docker start $(sudo docker ps --all --quiet \
     --filter label=com.docker.compose.project=<backend> \
     --filter label=com.docker.compose.oneoff=False)
   ```

   Don't run `docker compose up` here. The deploy sets which image tag runs, and `up` without its settings may start a different one.

4. Once the backend is healthy, look at the bot stack the same way, with the bot's name from the list in place of `<backend>`. The bot's image has no healthcheck yet, so it never shows `(healthy)`. Run the `docker ps` command twice, a minute apart: the bot must show `Up` both times, with its time growing, and never `Restarting`. Then check that it reached Telegram. Use the bot's container name from the `docker ps` output:

   ```sh
   sudo docker logs <bot-container> 2>&1 | grep 'The bot starts polling'
   ```

   If it shows `Exited`, start it as in step 3. Once kitty-telegram-bot#11 gives the image a healthcheck, wait for `(healthy)` as for the backend instead.

5. Check that the Healthchecks.io check "Kitty alive" turns green again within a few minutes. It needs the bot up for a minute. "Kitty backup" turns green after the next full hour. See [Backups and Healthchecks.io](#backups-and-healthchecksio).

Known gap: kitty-ops#7 asks for the backend to start before the bot, but Docker's restart policies bring both stacks back at once when `kitty-unlock` starts Docker, so nothing here enforces that order. The bot's retries cover it.

If `kitty-unlock` says Docker is not installed yet, the root disk was reinstalled. Finish with [Build the server from scratch](#build-the-server-from-scratch), step 4 on.

## What lives on the volume

The volume is mounted at `/srv/kitty-data`. Only data that ADR 0010 must keep encrypted goes there:

- the Postgres data directory, at the path the backend's deploy settings name, under `/srv/kitty-data`.
- `/srv/kitty-data/dumps`, owned by `deploy` with mode `0700`. It holds only the `pg_dump` files the backend deploy takes before it migrates, one dated file per deploy. The backend's deploy settings name this path. The hourly backup deletes deploy dumps older than 30 days, so no copy of the data outlives the backups. Nothing else goes in it.
- `/srv/kitty-data/backup`, owned by `root` with mode `0700`. It holds `kitty-jobs.env`, the settings and secrets of the backup jobs, and the restic cache and temporary files. The restore test keeps its throwaway database here while it runs (local ADR 0002).

The Postgres data stays encrypted only if the service stacks bind-mount paths under `/srv/kitty-data`. A named Docker volume would land in `/var/lib/docker`, on the unencrypted root disk, so no stack may keep that data in one.

No copy of the database goes anywhere else on the server: not `/tmp`, not the `deploy` user's home, not any other path on the root disk. The hourly backup streams each dump straight into restic and writes no dump file. systemd lets the backup jobs write only to `/srv/kitty-data`.

Never copy anything from the volume to another path on the server. While the volume is not mounted, `/srv/kitty-data` is an empty directory that nobody can write to, not even root, so nothing falls back to the unencrypted root disk.

## Reboot on purpose

Automatic reboots are off, so kernel updates wait for us. `unattended-upgrades` installs the other updates every day. When `/var/run/reboot-required` exists, pick a quiet time, then:

```sh
sudo reboot
```

and follow [Bring the server back after a reboot](#bring-the-server-back-after-a-reboot). Kitty is down until then. The bot loses no message if we unlock within 24 hours (ADR 0010).

## Logs

Every container logs to the systemd journal. The journal keeps an entry at most 29 days, a day under the 30-day cap: it drops each daily journal file once its newest entry is 27 days old.

```sh
sudo docker logs <container>
sudo journalctl CONTAINER_NAME=<container> --since -1h
sudo journalctl --output short-iso | head -n 1   # the oldest entry kept
```

## Backups and Healthchecks.io

Three systemd timers run `kitty-jobs`. Each job pings its Healthchecks.io check only as its last step, so a job that fails sends no ping, and Healthchecks.io alerts the developers' private Telegram chat when a ping is late.

| Timer | When | What it does | Check |
|---|---|---|---|
| `kitty-backup.timer` | every hour, on the hour | Deletes deploy dumps older than 30 days, even while the backups fail. Streams `pg_dump -Fc` of the Kitty database and `pg_dumpall --globals-only` into restic, as `/kitty.dump` and `/globals.sql`. Keeps 48 hourly and 30 daily snapshots, and prunes the rest. | Kitty backup |
| `kitty-restore-test.timer` | Sundays at 03:30, server time | takes a fresh backup, restores the latest dump into a throwaway Postgres, compares every table's row count with the live database, checks that the newest User is there, then removes the container and its data | Kitty restore test |
| `kitty-alive.timer` | every minute | checks that the backend container is healthy and the bot container is healthy. The bot has no healthcheck yet, so until it gets one it counts as healthy once it has been up a minute | Kitty alive |

The jobs read their settings and secrets from `/srv/kitty-data/backup/kitty-jobs.env` on the volume (local ADR 0002). While the volume is locked, every job fails and writes nothing.

### Turn on the backups

Do this once the server is built and the backend and bot stacks run, on production day (kitty-ops#9).

1. In Healthchecks.io, create three checks. Each alerts the private Telegram chat:
   - "Kitty alive": period 1 minute, grace 3 minutes.
   - "Kitty backup": cron `0 * * * *`, time zone UTC, grace 30 minutes.
   - "Kitty restore test": cron `30 3 * * 0`, time zone UTC, grace 2 hours.

   Keep each check's ping URL for step 4.
2. Check the backup provider: it must not be the VPS provider, and its storage must be in a different country from the server. In the shared password manager, create the entry "Kitty restic repository" with a new random password of at least 32 characters, and store the backup provider's login there too.
3. For a repository over SFTP, make the key the server logs in to the provider with, on the volume:

   ```sh
   sudo ssh-keygen -t ed25519 -N '' -C kitty-backup -f /srv/kitty-data/backup/provider-key
   sudo cat /srv/kitty-data/backup/provider-key.pub
   ```

   Add the public key at the provider. Then save the provider's host key, and check its fingerprint against the one the provider publishes. Add `-p <port>` if the provider takes SFTP on another port:

   ```sh
   ssh-keyscan <provider-host> | sudo tee /srv/kitty-data/backup/provider-known-hosts
   ssh-keygen -lf /srv/kitty-data/backup/provider-known-hosts
   ```

   The key needs no entry in the password manager. If the volume is lost, make a new one.
4. Write the settings file from `server/kitty-jobs.env.example`. It must stay on the volume, owned by root with mode `0600`:

   ```sh
   sudo install -m 600 /dev/null /srv/kitty-data/backup/kitty-jobs.env
   sudo nano /srv/kitty-data/backup/kitty-jobs.env
   ```

   Fill in the repository, restic's password, the SFTP command or the access key, the Compose project names from `sudo docker compose ls`, and the three ping URLs.
5. Create the repository: `sudo kitty-jobs restic init`. For the first setup, point `RESTIC_REPOSITORY` at a test path, such as `/kitty-test`, and rehearse with it through step 7. Then point it at the real path, run `restic init` again, and repeat step 6.
6. Take the first backup and the first restore test. Both must finish without an error:

   ```sh
   sudo systemctl start kitty-restore-test.service
   sudo journalctl -u kitty-backup.service -u kitty-restore-test.service -n 30
   sudo kitty-jobs restic snapshots
   ```

   The restore test takes a backup first. The journal must end with "The row counts of … tables match the live database." and "The newest User … is there.", and the snapshots must list `/kitty.dump` and `/globals.sql`. All three checks turn green in Healthchecks.io.
7. Check that each alert reaches the private Telegram chat:
   - Stop the backend: `sudo docker stop <backend-container>`. "Kitty alive" must alert within about 4 minutes. Start it again as in [Bring the server back after a reboot](#bring-the-server-back-after-a-reboot), step 3.
   - Make the backup fail: add the line `KITTY_DB_NAME='no_such_database'` to the end of `kitty-jobs.env`, then run `sudo systemctl start kitty-backup.service`. It must fail, and `sudo kitty-jobs restic snapshots` must show no new snapshot. Leave the line in. The next hourly backup fails too, and "Kitty backup" must alert once its 30-minute grace time ends. Then remove the line, and run the backup again.

### When Healthchecks.io alerts

Each job's journal says why it failed:

```sh
sudo journalctl -u kitty-alive.service -n 20
sudo journalctl -u kitty-backup.service -n 50
sudo journalctl -u kitty-restore-test.service -n 50
```

- **Kitty alive:** after a reboot, the volume is locked: [bring the server back](#bring-the-server-back-after-a-reboot). Otherwise the journal names the container that isn't healthy.
- **Kitty backup:** fix the cause, then run `sudo systemctl start kitty-backup.service` and check that it finishes.
- **Kitty restore test:** the journal lists the live and the restored row counts. A User who signed up during the test can make one count differ, so run `sudo systemctl start kitty-restore-test.service` again. If it fails again, the backups are broken: treat it as an incident.

### Restore after losing the server

The restore test runs these same steps every week, into a throwaway container.

1. Build the server with [Build the server from scratch](#build-the-server-from-scratch), and write `kitty-jobs.env` as in [Turn on the backups](#turn-on-the-backups) steps 3 and 4, with the existing repository and restic password. Don't run `restic init`.
2. Deploy the backend with its "Deploy version" workflow, at the version that ran before. Then stop the backend container, so nothing writes while you restore. Use the names from `sudo docker ps`:

   ```sh
   sudo docker stop <backend-container>
   ```

3. Restore the roles, then the database, from the latest snapshot:

   ```sh
   sudo kitty-jobs restic dump --host kitty --path /globals.sql latest /globals.sql |
     sudo docker exec -i <postgres-container> psql -X -U kitty_owner -d postgres
   sudo kitty-jobs restic dump --host kitty --path /kitty.dump latest /kitty.dump |
     sudo docker exec -i <postgres-container> pg_restore -U kitty_owner -d kitty \
       --clean --if-exists --exit-on-error
   ```

   The roles exist already, so `psql` reports "role … already exists" for each. That is expected. Each dump streams from restic into Postgres, and no file lands on the server. Never `restic restore` to a path on the server.

4. Start the backend: `sudo docker start <backend-container>`. Then deploy the bot, and check both stacks as in [Bring the server back after a reboot](#bring-the-server-back-after-a-reboot), steps 3 to 5.

## Build the server from scratch

You need:

- a fresh Ubuntu 24.04 VPS that you can log in to as root, or as a user with sudo,
- a block storage volume of about 10 GB attached to it and left empty. Without one, use a container file on the root disk instead (see `server/setup.conf.example`),
- each admin's SSH public key and the CI deploy key's public half.

Steps:

1. In the shared password manager, create the entry "Kitty LUKS volume" with a new random passphrase of at least 32 characters. It never goes on the server's disk.
2. Log in to the server and get this repo:

   ```sh
   git clone https://github.com/potluck-labs/kitty-ops.git
   cd kitty-ops/server
   ```

3. Find the volume's stable path. It's the one without `-part` in its name:

   ```sh
   ls -l /dev/disk/by-id/
   ```

4. Copy `setup.conf.example` to `setup.conf` and fill it in: the admins, the deploy key, and the volume's path.
5. Run the setup script:

   ```sh
   sudo ./setup.sh setup.conf
   ```

   On the first run it formats the volume. It asks for the passphrase twice to format, then once more to unlock. Paste it from the password manager each time. The script refuses to format a volume that already holds data.

6. Keep your session open. In a second terminal, check that you can log in as yourself and use sudo:

   ```sh
   ssh <you>@<server> sudo true
   ```

   Then check that root login fails: `ssh root@<server>` must say "Permission denied".

7. Run the script again. It must print `No changes.`
8. If the provider's image came with a default user, such as `ubuntu`, remove it once your own login works: `sudo deluser --remove-home ubuntu`.
9. Run the checks in [Verify the server](#verify-the-server).
10. Once the backend and bot stacks run, [turn on the backups](#turn-on-the-backups).

### What the script sets up

- Personal sudo users for the admins in `setup.conf`, who log in with their keys only. They sudo without a password: SSH keys are the only way in, and the `deploy` user's Docker access already equals root.
- SSH with password login and root login off.
- `ufw` allowing only port 22 in. Compose files must not publish ports, since Docker-published ports bypass `ufw` (ADR 0006).
- `unattended-upgrades`, with automatic reboots off.
- The journal keeps container logs for at most 29 days, under the 30-day cap, and Docker's default log driver is `journald`.
- The LUKS volume at `/srv/kitty-data`, listed in `/etc/crypttab` and `/etc/fstab` with `noauto`, so nothing unlocks or mounts it at boot, and with no key file.
- Docker from Ubuntu's packages, starting only while the volume is mounted.
- The `deploy` user that CI logs in as. It is in the `docker` group, which equals root on this server, and has no sudo.
- The `dumps` directory on the volume, at `/srv/kitty-data/dumps`, for the backend deploy's dumps. Only `deploy` can use it.
- The Docker network `kitty`, where the backend and bot stacks meet.
- The `backup` directory on the volume, at `/srv/kitty-data/backup`, for the backup jobs' settings and secrets. Only root can use it.
- restic, pinned to one release and checked against its checksum, in `/usr/local/bin`. Ubuntu's own restic is too old.
- `kitty-unlock` and `kitty-jobs`, in `/usr/local/sbin`.
- The timers for the hourly backup, the weekly restore test, and the per-minute check. See [Backups and Healthchecks.io](#backups-and-healthchecksio).

### Change admins or keys

Edit `setup.conf` and run the script again. It rewrites each `authorized_keys` file to match. To remove an admin, delete their lines, run the script, then `sudo deluser --remove-home <name>`.

## Verify the server

Run these after each build from scratch, and before Launch as part of #15. Each says what you must see.

1. Password login fails. From your machine:

   ```sh
   ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password <you>@<server>
   ```

   It must say `Permission denied (publickey).` without asking for a password.

2. Root login fails, even with your key. From your machine:

   ```sh
   ssh root@<server> true
   ```

   It must say `Permission denied (publickey).`

3. Only port 22 is open. On the server:

   ```sh
   sudo ufw status verbose
   ```

   It must show `Status: active`, `Default: deny (incoming), allow (outgoing)`, and only the rules `22/tcp ALLOW IN Anywhere` and `22/tcp (v6) ALLOW IN Anywhere (v6)`. Docker-published ports bypass `ufw`, so also scan every TCP port from your machine:

   ```sh
   nmap -Pn -p- <server>
   ```

   Only `22/tcp open ssh` may show. It takes several minutes, since `ufw` drops the other probes without an answer. If the server has an IPv6 address, scan that too, with `nmap -6 -Pn -p- <server-ipv6>`.

4. Automatic reboots are off. On the server:

   ```sh
   apt-config dump | grep -i Automatic-Reboot
   systemctl is-enabled unattended-upgrades
   ```

   The first must show `Unattended-Upgrade::Automatic-Reboot "false";`, and the second `enabled`.

5. The `kitty` network and the `deploy` user exist. On the server:

   ```sh
   sudo docker network inspect -f '{{.Name}} {{.Driver}}' kitty
   id deploy
   sudo -l -U deploy
   ```

   The first must show `kitty bridge`. `id` must list only the groups `deploy` and `docker`, and `sudo -l` must say `User deploy is not allowed to run sudo`.

6. The journal retention is set. On the server:

   ```sh
   systemd-analyze cat-config systemd/journald.conf | grep -E '^(Storage|MaxRetentionSec|MaxFileSec)='
   sudo docker info -f '{{.LoggingDriver}}'
   ```

   The last line for each setting must be `Storage=persistent`, `MaxRetentionSec=27day`, and `MaxFileSec=1day`, and Docker's log driver must be `journald`. Once the server has run for 30 days, `sudo journalctl --output short-iso | head -n 1` must show no entry older than 29 days.

7. The `dumps` directory is on the volume and only `deploy` can use it. On the server:

   ```sh
   sudo stat -c '%a %U:%G' /srv/kitty-data/dumps
   findmnt -n -o SOURCE -T /srv/kitty-data/dumps
   ```

   The first must show `700 deploy:deploy`, and the second `/dev/mapper/kitty-data`.

   Once the backend deploy (kitty-backend#13) exists, also check that no dump landed on the root disk. Within two hours after a deploy and a backup, on the server:

   ```sh
   sudo find / -xdev -type f -mmin -120 -not -path '/proc/*' -not -name '*.luks' \
     -exec grep -lsa -e PGDMP -e 'PostgreSQL database dump' {} +
   ```

   It must print nothing. `-xdev` stays off the mounted volume, so the dumps in `/srv/kitty-data/dumps` don't show, and `-not -name '*.luks'` skips the encrypted container file of the fallback. `PGDMP` starts every `pg_dump -Fc` file, and the other text heads every plain `pg_dump`.

8. The volume stays locked after a reboot. Follow [Reboot on purpose](#reboot-on-purpose). Before you unlock, `sudo docker ps` must fail with "Cannot connect to the Docker daemon", and `ls /dev/mapper` must not list `kitty-data`. `ls -A /srv/kitty-data` must show nothing, not even `dumps`. `sudo systemctl start kitty-backup.service` must fail with "/srv/kitty-data is not mounted", and leave `/srv/kitty-data` empty. Then [bring the server back](#bring-the-server-back-after-a-reboot).

9. The backup jobs are scheduled and the backups exist. On the server:

   ```sh
   systemctl list-timers 'kitty-*'
   sudo kitty-jobs restic snapshots --latest 2
   ```

   The first must list `kitty-alive.timer`, `kitty-backup.timer`, and `kitty-restore-test.timer`, each with a next run. The second must show `/kitty.dump` and `/globals.sql` from within the last hour. In Healthchecks.io, all three Kitty checks must be green.

## Test the script without a server

`tests/server/run.sh` runs the script twice in a systemd Ubuntu 24.04 container, simulates a reboot, and unlocks with `kitty-unlock`. It also runs the backup jobs against stand-in backend and bot stacks, a restic repository over SFTP on the same container, and a fake Healthchecks.io. It needs Docker with privileged containers. It can't show what only a real server shows: a real reboot, a provider's block storage volume, the real backup provider and Healthchecks.io, and SSH from outside.
