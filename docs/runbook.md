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

3. Docker now starts every container that was running before the reboot. Check the backend stack first, then the bot stack. List the stacks and their Compose files:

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

4. Do the same for the bot stack once the backend is healthy.
5. Check that the Healthchecks.io check for the backend and the bot turns green again within a few minutes.

If `kitty-unlock` says Docker is not installed yet, the root disk was reinstalled. Finish with [Build the server from scratch](#build-the-server-from-scratch), step 4 on.

## What lives on the volume

The volume is mounted at `/srv/kitty-data`. Only data that ADR 0010 must keep encrypted goes there:

- the Postgres data directory, at the path the backend's deploy settings name, under `/srv/kitty-data`.

Never copy anything from it to another path on the server. While the volume is not mounted, `/srv/kitty-data` is an empty directory that nobody can write to, not even root, so nothing falls back to the unencrypted root disk.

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

### What the script sets up

- Personal sudo users for the admins in `setup.conf`, who log in with their keys only. They sudo without a password, since they have none.
- SSH with password login and root login off.
- `ufw` allowing only port 22 in. Compose files must not publish ports, since Docker-published ports bypass `ufw` (ADR 0006).
- `unattended-upgrades`, with automatic reboots off.
- The journal keeps container logs for at most 29 days, under the 30-day cap, and Docker's default log driver is `journald`.
- The LUKS volume at `/srv/kitty-data`, listed in `/etc/crypttab` and `/etc/fstab` with `noauto`, so nothing unlocks or mounts it at boot, and with no key file.
- Docker from Ubuntu's packages, starting only while the volume is mounted.
- The `deploy` user that CI logs in as. It is in the `docker` group, which equals root on this server, and has no sudo.
- The Docker network `kitty`, where the backend and bot stacks meet.
- `kitty-unlock`, in `/usr/local/sbin`.

### Change admins or keys

Edit `setup.conf` and run the script again. It rewrites each `authorized_keys` file to match. To remove an admin, delete their lines, run the script, then `sudo deluser --remove-home <name>`.

## Test the script without a server

`tests/server/run.sh` runs the script twice in a systemd Ubuntu 24.04 container, simulates a reboot, and unlocks with `kitty-unlock`. It needs Docker with privileged containers. It can't show what only a real server shows: a real reboot, a provider's block storage volume, and SSH from outside.
