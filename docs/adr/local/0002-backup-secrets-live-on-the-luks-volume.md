# Backup secrets live on the LUKS volume, and the jobs can write only there

The hourly backup runs unattended, so the server must hold restic's password, the backup provider's credentials, and the Healthchecks.io ping URLs. ADR 0010 keeps the database encrypted at rest so that a snapshot of the server holds only unreadable data. A snapshot that also held restic's password and the provider's key would let whoever took it download and read every backup, which defeats ADR 0010. So `kitty-jobs` reads its settings and secrets only from `/srv/kitty-data/backup/kitty-jobs.env` on the LUKS volume, owned by root with mode `0600`. restic's cache and temporary files, and the restore test's throwaway database, live in that directory too.

systemd runs every job with `ProtectSystem=strict` and only `/srv/kitty-data` writable, so a job can't write a dump or a temporary copy to the root disk even by mistake.

## Consequences

- While the volume is locked, every job fails and sends no ping, so Healthchecks.io alerts us. Postgres is down then anyway, so no backup is lost.
- Root access on the running server can read the backup secrets, as it can read the data (ADR 0010).
- The secrets also live in the shared password manager. After a rebuild of the root disk, the volume still holds them. After a loss of the volume, one of us writes the file again from the password manager.
- The restore test's throwaway Postgres keeps its data on the volume, and logs nowhere, since Postgres logs the rows of a failed COPY and the journal is on the root disk.

## Considered Options

- A root-only file in `/etc` or `/root`. Simple, but any snapshot of the root disk carries the key to every backup.
- `systemd-creds`. VPS plans offer no TPM, and without one it seals the secrets with a key file on the root disk, which a snapshot carries too.
- Typing the restic password after each unlock, kept only in memory. It gives no more than the volume does, since the volume is itself unlocked by hand, and it adds a step to the runbook.
