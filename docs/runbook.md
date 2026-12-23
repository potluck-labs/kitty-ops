# Runbook

How to build the Kitty server, and how to bring it back after a reboot. Either developer can follow each section alone. The decisions behind it are in ADR 0006, ADR 0010 and local ADR 0001.

Never put the server's address, a password, the volume passphrase or a Telegram id in this repo. In the commands below, `<server>` is the server's address and `<you>` is your user name on it.

## Build a server from scratch

You need:

- A fresh Ubuntu 24.04 LTS server on x86_64, with root or `sudo` access over SSH.
- A separate block storage volume of about 10 GB, attached but not formatted. If the provider has none, use the fallback file on the root disk (below).
- Your SSH public key, the other developer's, and the deploy pipelines' keys if they exist yet.
- The shared password manager.

1. Write the users file on your own machine, outside this repo. Copy `server/users.example` and fill in the public keys.
2. Copy this repo and the users file to the server, and run the setup script as root:

   ```sh
   git clone https://github.com/potluck-labs/kitty-ops.git
   sudo kitty-ops/server/setup.sh ~/users
   ```

   It prints `ok` or `changed` per step, and `Done: N changes.` at the end. It turns off root and password login over SSH, so **keep this session open** until step 3 works.
3. In a second terminal, log in as yourself and check sudo: `ssh <you>@<server> sudo -n true`. If that fails, fix it from the first session.
4. Run the script again. It must end with `Done: 0 changes.`
5. Run the checks. Every line must say `PASS`:

   ```sh
   sudo kitty-ops/server/check.sh ~/users
   ```

6. Create the LUKS volume, below.

To add or remove a developer or a deploy key later, change the users file and run the script again. A key that isn't in the file is removed from that user's `authorized_keys`. A user who isn't in the file is not deleted: remove the account by hand with `sudo deluser --remove-home <name>`.

## Create the LUKS volume

Once per server. It erases the device you name. `kitty-volume` refuses a device or file that already holds data or a LUKS volume.

1. Generate a passphrase of at least 20 characters in the shared password manager and save it there first. It goes nowhere else: not in a file, a note, a chat or this repo.
2. Find the block storage volume. It's the disk of about 10 GB with no partitions and no mount point:

   ```sh
   lsblk
   ```

3. Create the volume. It asks you to type `erase`, then the passphrase twice:

   ```sh
   sudo kitty-volume create /dev/<device>
   ```

   **Fallback, with no block storage:** make a 10 GB file on the root disk and use that. A reinstall of the root disk deletes this file, and the data with it.

   ```sh
   sudo fallocate -l 10G /var/lib/kitty-data.luks
   sudo kitty-volume create /var/lib/kitty-data.luks
   ```

4. Check: `sudo kitty-volume status` says it's mounted, and `sudo kitty-ops/server/check.sh ~/users` passes.

The volume is mounted at `/srv/kitty-data`. Postgres keeps its data in `/srv/kitty-data/postgres`.

**After a reinstall of the root disk**, the block storage volume still holds the data. Run the setup script, then `sudo kitty-volume attach /dev/<device>` and unlock it as below. Don't run `create`.

## After a reboot: unlock the volume and start the services

After every reboot, the volume stays locked and Kitty is down until one of us unlocks it. This is on purpose (ADR 0010). Telegram keeps updates for 24 hours, so unlock within a day.

1. Log in: `ssh <you>@<server>`
2. Check the state. It should say the volume is locked:

   ```sh
   sudo kitty-volume status
   ```

3. Unlock and mount the volume. Paste the passphrase from the shared password manager when asked:

   ```sh
   sudo kitty-volume unlock
   ```

4. Start the backend stack first, then the bot stack. Run them as `deploy`, like the deploy pipelines do:

   ```sh
   sudo -iu deploy
   cd /srv/backend && docker compose up -d --wait
   cd /srv/bot && docker compose up -d --wait
   ```

   `--wait` returns only when the containers are running and healthy, and fails if one isn't.
5. Check that both are healthy, still as `deploy`:

   ```sh
   cd /srv/backend && docker compose ps
   cd /srv/bot && docker compose ps
   exit
   ```

   Every backend container must show `(healthy)`. Until the bot image has a healthcheck, check the bot's log instead: `docker compose logs --since 5m` in `/srv/bot` shows "The bot starts polling" and no "Failed to fetch updates".

If `unlock` fails with "No key available with this passphrase", the passphrase is wrong. It allows three tries per run. Nothing is lost by trying again.

## Logs

Container logs go to the journal and are deleted after 30 days, for every container (local ADR 0001). Read them with `docker compose logs` in the stack's folder, or with `journalctl`:

```sh
sudo journalctl CONTAINER_NAME=<container> --since today
```

To check the retention:

```sh
systemd-analyze cat-config systemd/journald.conf   # the last MaxRetentionSec= is 30day
sudo journalctl --list-boots | head -n 3           # the oldest boot is at most about 31 days old
```

## Rehearse on a throwaway server

Before production day, run this whole runbook on a throwaway x86_64 Ubuntu 24.04 server. Keep the server afterwards: the deploy pipelines and the backup setup are rehearsed on it too.

The automated test (`test/server/run.sh`, below) already runs the script twice in a container and checks the results. A container can't show the rest, so check these by hand on the rehearsal server and tick them in the ticket:

- [ ] **A second run changes nothing:** the second run ends with `Done: 0 changes.`, and `check.sh` passes.
- [ ] **Root and password login fail**, tried from your own machine:
  - `ssh root@<server>` fails with `Permission denied (publickey)`.
  - `ssh -o PubkeyAuthentication=no <you>@<server>` fails with `Permission denied (publickey)`, without asking for a password.
- [ ] **Only port 22 is open**, seen from your own machine, not from the server: `nmap -Pn -p- <server>` lists only `22/tcp open`. If you have no nmap, `nc -zv <server> 22` connects and `nc -zv -w 3 <server> 80` doesn't.
- [ ] **Automatic reboots are off:** `check.sh` says so. Also `apt-config dump Unattended-Upgrade::Automatic-Reboot` shows `"false"`.
- [ ] **The `kitty` network and the `deploy` user exist:** `check.sh` says so. Also `ssh deploy@<server> docker network inspect kitty` works with a deploy key, and `sudo -n true` as `deploy` fails.
- [ ] **Logs older than 30 days are deleted:** nobody waits 30 days. Check the journald settings with `check.sh`, and that a container's log is in the journal: `sudo docker run --rm --name logtest busybox echo hello`, then `sudo journalctl CONTAINER_NAME=logtest`. Come back after a month on the rehearsal server: `sudo journalctl --list-boots` and `sudo journalctl -o short-iso | head -n 1` show nothing older than about 31 days.
- [ ] **The volume stays locked after a reboot**, on the real block storage volume:
  1. Create the volume, and start a Postgres container on it, or the backend stack once it exists.
  2. `sudo reboot`. Log in again.
  3. `sudo kitty-volume status` says locked, and `sudo docker ps -a` shows that Postgres isn't running. `ls -A /srv/kitty-data` is empty.
  4. The developer who didn't write this runbook follows "After a reboot" alone, and the services come back.
- [ ] **The server still boots with the volume detached** (try once in the provider's panel): SSH works, `kitty-volume status` says locked, and nothing waits for a passphrase at boot.

## Test the scripts

Both run in Docker. In Git Bash on Windows, run them as written. In PowerShell, replace `$PWD` with `${PWD}`.

- Static checks, which CI also runs:

  ```sh
  docker run --rm -v "$PWD:/mnt" -w /mnt koalaman/shellcheck:v0.11.0 --severity=warning $(git ls-files '*.sh')
  ```

- The setup test: builds a systemd Ubuntu 24.04 container, runs `setup.sh` twice, and checks the second run changes nothing. Then it runs `check.sh`, tries SSH logins and ports, and tests the container logs. Last, it creates, locks and unlocks a LUKS volume (a file), and runs Postgres on it. It takes a few minutes, and the container runs privileged:

  ```sh
  test/server/run.sh
  ```

  It can't test a real reboot, the firewall seen from the internet, a real block device or 30 days of logs. The rehearsal covers those.
