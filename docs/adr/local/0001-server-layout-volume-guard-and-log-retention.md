# The server runs Ubuntu 24.04, keeps Postgres data under /srv/kitty-data, and keeps logs 30 days in journald

The Kitty server is Ubuntu 24.04 LTS on x86_64. `server/setup.sh` refuses anything else, because nothing else is tested, and both service images are built for amd64 only. The LUKS volume from ADR 0010 is mounted at `/srv/kitty-data`, and Postgres keeps its data in `/srv/kitty-data/postgres`, owned by uid 70 (the `postgres` user in the alpine image) with mode 700. Each service's Compose project lives in `/srv/backend` and `/srv/bot`, owned by `deploy` with mode 700. `kitty-volume` (from `server/kitty-volume.sh`) creates, unlocks and mounts the volume. Its config, `/etc/kitty/volume.conf`, names the device by UUID, or the file for the fallback on the root disk. Nothing in `/etc/crypttab` or `/etc/fstab` touches the volume, so a locked volume can never stop the server from booting.

While the volume is locked, `/srv/kitty-data` is an empty folder on the root disk. Docker starts every container with a restart policy at boot, so Postgres could run `initdb` there and start an empty, unencrypted database on the root disk. To stop that, the setup script makes the empty mount point immutable (`chattr +i`): nothing can create a file or folder in it, and mounting the volume over it still works. The runbook starts the stacks only after `kitty-volume unlock`. If files ever appear in the unmounted folder, the setup script stops and asks a person to look.

All logs, container logs included, are kept at most 30 days. Docker's daemon default is the `journald` log driver, with the container name as the tag. journald keeps logs on disk with `MaxRetentionSec=30day` and starts a new file every day (`MaxFileSec=1day`), because it deletes only whole files. It doesn't forward to rsyslog, whose files logrotate keeps for weeks. This follows kitty-ops#7 and kitty#54. kitty#15 said Docker uses the `local` log driver, but that driver rotates by size, not age, so it doesn't meet the 30 days.

Developers log in only with SSH keys and have no password, so they sudo without one. An SSH key for a developer or for `deploy` is therefore as good as root on the server, which ADR 0006 already accepts for `deploy`. Docker comes from Docker's apt repository, and unattended-upgrades installs its updates as well as Ubuntu's. Such an update restarts Docker and the containers, but never reboots the server.

## What the service repos' compose files must do

- Mount the Postgres data as a bind mount from `/srv/kitty-data/postgres` to `/var/lib/postgresql` (Postgres 18's layout), in the long syntax with host path creation off. A missing path is then an error, not a new empty folder:

  ```yaml
  volumes:
    - type: bind
      source: /srv/kitty-data/postgres # a setting in the backend deploy
      target: /var/lib/postgresql
      bind:
        create_host_path: false
  ```

  Not a named Docker volume: that lives in `/var/lib/docker` on the root disk.
- Put the compose file at `/srv/backend/compose.yaml` and `/srv/bot/compose.yaml`, so the Compose project names are `backend` and `bot`, and the runbook's commands find them.
- Set no `logging:`, so the daemon's journald default applies, and publish no `ports:` (ADR 0006).
- Join the external network `kitty`, which the setup script creates.

## Consequences

- After a reboot, Docker still starts and tries to start every container with a restart policy. Postgres can't start, so the backend has no database and fails its healthcheck. The bot container may start and poll Telegram while the backend is down, so a message sent then may get an error reply rather than wait for the unlock. ADR 0010 says the bot doesn't run until the unlock. Keeping it down too would need more, such as not starting Docker at boot. That is not decided here.
- Old syslog-style files such as `/var/log/auth.log` stop growing. The same lines are in the journal, for 30 days.
- A container created before `daemon.json` changes keeps its old log driver until it is recreated. On a fresh server no container exists before the setup script runs.
- A key that isn't in the users file is removed from that user's `authorized_keys` on the next run. A user who is no longer in the file is not deleted. Remove that account by hand.

## Considered Options

- The `local` log driver (kitty#15). It rotates by size only, so busy containers keep days and quiet ones keep months.
- Not starting Docker at boot, so nothing runs until the unlock. It would keep the bot down too, but a deploy couldn't run until someone starts Docker. We picked the immutable mount point plus the runbook's order. This can be added later.
- An `/etc/crypttab` entry with `noauto`. It would let the standard tools open the volume, but a wrong option could make boot wait for a passphrase that only the provider's console can type.
- A sudo password per developer. The setup script would need someone to type every developer's password, and keys stay the real login.
