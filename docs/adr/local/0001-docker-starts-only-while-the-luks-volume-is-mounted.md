# Docker starts only while the LUKS volume is mounted

ADR 0010 keeps the Postgres data on a LUKS volume that one of us unlocks by hand after a reboot, and says the backend and the bot don't run until then. Docker starts at boot and restarts its containers by their restart policies, so on its own it would bring the bot and a broken backend up on a locked server. The server setup gives `docker.service` and `docker.socket` the systemd condition `ConditionPathIsMountPoint=/srv/kitty-data`. After a reboot Docker stays down, so no container runs and the `deploy` user can't reach Docker. `sudo kitty-unlock` unlocks and mounts the volume and starts Docker, and the restart policies bring the containers back.

The volume mounts at `/srv/kitty-data`, and every path that must be encrypted at rest, such as the Postgres data directory, lives under it. While the volume is not mounted, `/srv/kitty-data` is an empty immutable directory, so neither a bind mount nor a dump job can create files there on the unencrypted root disk.

## Consequences

- A deploy or backup that runs while the server is locked fails at its first Docker command, and Healthchecks.io alerts us.
- Nothing else can use Docker on this server while the volume is locked.
- The service repos' deploy settings must put their encrypted paths under `/srv/kitty-data`. That path is shared only by agreement, like the `kitty` network name (ADR 0006).
- The Postgres data stays encrypted only if the service stacks bind-mount paths under `/srv/kitty-data`. A named Docker volume would land in `/var/lib/docker`, on the unencrypted root disk, so no stack may keep that data in one.

## Considered Options

- The immutable mount point alone. Postgres would fail to start, but the bot and the backend would start and run without a database, which ADR 0010 rules out.
- Disabling Docker at boot. A `systemctl start docker`, or socket activation when CI connects, would start it on a locked server.
- Docker's data root on the volume. It also keeps Docker down, but puts images and build cache on the 10 GB volume sized for the data.
