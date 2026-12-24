#!/usr/bin/env bash
# Checks for tests/server/run.sh. Runs inside the test container as root:
#   checks.sh <phase>
set -euo pipefail

setup=/kitty-ops/server/setup.sh
conf=/root/setup.conf
passphrase=/root/test-passphrase
dumps=/srv/kitty-data/dumps
backup_dir=/srv/kitty-data/backup
jobs_env=$backup_dir/kitty-jobs.env
# The fake Healthchecks.io logs one line per ping: the check's name.
pings=/root/pings.log

fail() {
  echo "FAIL [$phase]: $*" >&2
  exit 1
}
ok() { echo "ok - $*"; }

# For every SSH login to this box: never prompt, and trust its host key.
ssh_options=(-o BatchMode=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)

# ssh_as USER KEY [COMMAND...]
# Logs in over real SSH to this box and runs COMMAND, `true` by default.
ssh_as() {
  local user=$1 key=$2
  shift 2
  ssh -i "$key" "${ssh_options[@]}" "$user@127.0.0.1" "${@:-true}" 2>/dev/null
}

# Stops Docker, unmounts the volume and closes its mapping, as a shutdown
# does. The mapping lives in the host's kernel, which this container
# shares, so a container restart alone would leave it open.
shut_down_volume() {
  systemctl stop docker.socket docker.service
  umount /srv/kitty-data
  cryptsetup close kitty-data
}

# Everything a second run must leave alone, apart from file contents,
# which second-run-changes-nothing checks by modification time.
snapshot() {
  getent passwd
  getent group
  for unit in ssh.service ssh.socket docker.service containerd.service \
    systemd-journald.service kitty-backup.timer kitty-restore-test.timer \
    kitty-alive.timer; do
    systemctl show -p Id -p InvocationID -p ExecMainPID "$unit"
  done
  if command -v ufw >/dev/null; then ufw status verbose; fi
  if command -v iptables-save >/dev/null; then
    iptables-save | grep -v '^#' | sed 's/\[[0-9]*:[0-9]*\]$//' # drop counters
  fi
  if command -v docker >/dev/null; then
    docker network inspect -f '{{.Id}}' kitty 2>&1 || true
  fi
  findmnt -n -o SOURCE,TARGET,OPTIONS /srv/kitty-data || true
  # A chmod or chown changes no modification time, so list them here.
  stat -c '%n %a %U:%G' "$dumps" 2>&1 || true
}

# pings_of CHECK: how many pings the fake Healthchecks.io got for CHECK.
pings_of() {
  local count
  count=$(grep -cx "$1" "$pings" 2>/dev/null) || true
  echo "${count:-0}"
}

# snapshot_count FILE: how many restic snapshots hold /FILE.
snapshot_count() {
  kitty-jobs restic snapshots --json --host kitty --path "/$1" |
    python3 -c 'import json, sys; print(len(json.load(sys.stdin)))'
}

# job_log UNIT: the last lines a job wrote, for a failure message.
job_log() { journalctl -q -o cat -n 15 -u "$1"; }

# The runbook's search for dump files on the root disk, Verify the
# server step 7, limited to files newer than FILE.
dump_files_newer_than() {
  find / -xdev -type f -newer "$1" -not -path '/proc/*' -not -name '*.luks' \
    -exec grep -lsa -e PGDMP -e 'PostgreSQL database dump' {} + || true
}

# sql DATABASE: runs the SQL on stdin in the stand-in backend's Postgres.
sql() {
  docker exec -i kitty-backend-postgres-1 \
    psql -X -q -At -v ON_ERROR_STOP=1 -U kitty_owner -d "$1"
}

phase=${1:?usage: checks.sh <phase>}
case $phase in
  wait-for-boot)
    for _ in $(seq 90); do
      state=$(systemctl is-system-running 2>/dev/null || true)
      case $state in running | degraded) exit 0 ;; esac
      sleep 1
    done
    fail "systemd did not finish booting: $state"
    ;;

  prepare)
    # Device-mapper names are global to the kernel, which this container
    # shares with the host and with any other run of this test.
    if grep -qsx kitty-data /sys/block/dm-*/dm/name; then
      fail "the host kernel already has a kitty-data mapping. Another run of
this test may be going, or an earlier one left it behind."
    fi
    touch /root/owns-mapping
    for key in alice bob deploy; do
      ssh-keygen -q -t ed25519 -N '' -C "$key-test" -f "/root/$key-key"
    done
    head -c 24 /dev/urandom | base64 >"$passphrase"
    # Like a provider image: root can log in with a key.
    install -d -m 700 /root/.ssh
    cp /root/alice-key.pub /root/.ssh/authorized_keys
    cat >"$conf" <<EOF
# Test config, written by tests/server/checks.sh
admin alice $(cat /root/alice-key.pub)
admin bob $(cat /root/bob-key.pub)
deploy $(cat /root/deploy-key.pub)
volume /var/lib/kitty-data.luks 256M
EOF
    ssh_as root /root/alice-key || fail "root cannot log in before setup"
    ok "root logs in with a key before setup, as on a provider image"
    ;;

  first-run)
    # As on a server where nobody has logged in over SSH since boot, say
    # from the provider's console: ssh.socket listens, but sshd has not
    # run yet, so its runtime directory /run/sshd doesn't exist.
    systemctl stop ssh.service 2>/dev/null
    rm -rf /run/sshd
    # The first run formats the volume. cryptsetup asks for the
    # passphrase twice on a terminal and reads one line at a time from a
    # pipe, so feed it once for luksFormat and once for open.
    pass=$(cat "$passphrase")
    printf '%s\n%s\n' "$pass" "$pass" | "$setup" "$conf" >/tmp/run-1.log 2>&1 ||
      fail "first run failed, see /tmp/run-1.log"
    ok "first run succeeds"
    ;;

  second-run-changes-nothing)
    snapshot >/tmp/snapshot-before
    # The journal check below counts from the marker's whole second, so
    # keep the first run's last events out of that second.
    sleep 1
    touch /tmp/marker
    sleep 1
    "$setup" "$conf" </dev/null >/tmp/run-2.log 2>&1 ||
      fail "second run failed, see /tmp/run-2.log"
    snapshot >/tmp/snapshot-after
    diff /tmp/snapshot-before /tmp/snapshot-after ||
      fail "the second run changed users, services, firewall or network"
    roots=(/)
    if mountpoint -q /srv/kitty-data; then roots+=(/srv/kitty-data); fi
    # The container file holds the mounted filesystem, which the kernel
    # writes to on its own, so the files inside the volume stand in for it.
    changed=$(find "${roots[@]}" -xdev \
      \( -path /proc -o -path /sys -o -path /dev -o -path /run \
      -o -path /tmp -o -path /var/log -o -path /var/lib/kitty-data.luks \) -prune \
      -o -newer /tmp/marker -print)
    [[ -z $changed ]] || fail "the second run modified files:
$changed"
    reloads=$(journalctl -q -o cat _PID=1 --since "@$(stat -c %Y /tmp/marker)" |
      grep -E 'Reload|Start|Stop' |
      # The timers start their own jobs, such as the per-minute check.
      grep -vE 'kitty-(backup|restore-test|alive)\.service' || true)
    [[ -z $reloads ]] || fail "the second run started, stopped or reloaded units:
$reloads"
    grep -q 'No changes' /tmp/run-2.log || fail "the second run did not report 'No changes'"
    ok "a second run changes nothing"
    ;;

  never-formats-a-disk-with-data)
    truncate -s 32M /root/used-disk
    mkfs.ext4 -q /root/used-disk
    before=$(sha256sum </root/used-disk)
    sed 's|^volume .*|volume /root/used-disk|' "$conf" >/root/used-disk.conf
    if "$setup" /root/used-disk.conf </dev/null >/tmp/used-disk.log 2>&1; then
      fail "setup.sh accepted a volume that holds a filesystem"
    fi
    grep -q "won't format it" /tmp/used-disk.log || fail "no clear refusal: $(cat /tmp/used-disk.log)"
    [[ $(sha256sum </root/used-disk) == "$before" ]] || fail "setup.sh changed the disk"
    rm /root/used-disk /root/used-disk.conf
    ok "setup.sh refuses to format a volume that holds data"
    ;;

  ssh-is-keys-only)
    effective=$(sshd -T)
    for want in 'passwordauthentication no' 'kbdinteractiveauthentication no' \
      'permitrootlogin no' 'pubkeyauthentication yes'; do
      grep -qx "$want" <<<"$effective" || fail "sshd -T lacks '$want'"
    done
    # The login itself fails, so only the methods the server offers count.
    methods=$(ssh -v "${ssh_options[@]}" -o PubkeyAuthentication=no \
      nobody@127.0.0.1 true 2>&1 | tr -d '\r' |
      grep 'Authentications that can continue' | sort -u || true)
    [[ $methods == *'continue: publickey' ]] ||
      fail "the server offers more than public keys: $methods"
    ok "password login is not offered over SSH"
    ! ssh_as root /root/alice-key || fail "root can still log in over SSH"
    ok "root login over SSH fails, even with a valid key"
    ssh_as alice /root/alice-key || fail "alice cannot log in with her key"
    ssh_as bob /root/bob-key || fail "bob cannot log in with his key"
    ! ssh_as alice /root/bob-key || fail "alice can log in with bob's key"
    ok "each admin logs in with their own key"
    for user in alice bob; do
      [[ $(sudo -u "$user" sudo -n id -u) == 0 ]] || fail "$user cannot use sudo"
    done
    ok "both admins can use sudo"
    ;;

  firewall-allows-only-ssh)
    got=$(ufw status verbose)
    grep -qx 'Status: active' <<<"$got" || fail "ufw is off: $got"
    grep -q '^Default: deny (incoming), allow (outgoing)' <<<"$got" ||
      fail "ufw does not deny incoming by default: $got"
    rules=$(sed -e '1,/^--/d' -e 's/ *$//' <<<"$got" | tr -s ' ')
    [[ $rules == '22/tcp ALLOW IN Anywhere
22/tcp (v6) ALLOW IN Anywhere (v6)' ]] || fail "ufw rules are not just port 22: $rules"
    ok "ufw is on and allows only port 22 in"
    ;;

  no-automatic-reboots)
    apt=$(apt-config dump)
    for want in 'APT::Periodic::Unattended-Upgrade "1";' \
      'APT::Periodic::Update-Package-Lists "1";' \
      'Unattended-Upgrade::Automatic-Reboot "false";'; do
      grep -qxF "$want" <<<"$apt" || fail "apt-config lacks $want"
    done
    systemctl is-enabled --quiet unattended-upgrades.service ||
      fail "unattended-upgrades is not enabled"
    ok "unattended-upgrades is on, with automatic reboots off"
    ;;

  volume-is-luks-without-a-key-on-disk)
    [[ $(findmnt -n -o SOURCE /srv/kitty-data) == /dev/mapper/kitty-data ]] ||
      fail "/srv/kitty-data is not the kitty-data mapping"
    grep -q 'type: *LUKS2' <<<"$(cryptsetup status kitty-data)" ||
      fail "kitty-data is not a LUKS2 mapping"
    read -r _ _ key options < <(grep '^kitty-data ' /etc/crypttab) ||
      fail "no crypttab entry"
    [[ $key == none ]] || fail "crypttab names a key file: $key"
    [[ ,$options, == *,noauto,* ]] || fail "crypttab unlocks at boot: $options"
    grep -q '^/dev/mapper/kitty-data /srv/kitty-data ext4 [^ ]*noauto' /etc/fstab ||
      fail "fstab mounts the volume at boot"
    ok "the volume is LUKS2, mounted at /srv/kitty-data, and nothing unlocks it at boot"
    ;;

  users-and-network)
    [[ $(id -nG deploy) == 'deploy docker' ]] ||
      fail "deploy is in groups: $(id -nG deploy)"
    grep -q 'not allowed to run sudo' <<<"$(sudo -l -U deploy)" ||
      fail "deploy can use sudo"
    ! ssh_as deploy /root/alice-key || fail "an admin key logs in as deploy"
    out=$(ssh_as deploy /root/deploy-key docker network inspect -f '{{.Name}}' kitty) ||
      fail "deploy cannot log in with its key and use Docker"
    [[ $out == kitty ]] || fail "deploy does not see the kitty network: $out"
    ok "deploy logs in with its own key, uses Docker, and has no sudo"
    [[ $(docker network inspect -f '{{.Driver}} {{.Internal}}' kitty) == 'bridge false' ]] ||
      fail "kitty is not a plain bridge network"
    ok "the kitty network exists"
    ;;

  dumps-dir-on-volume)
    [[ -d $dumps ]] || fail "$dumps does not exist"
    [[ $(findmnt -n -o SOURCE -T "$dumps") == /dev/mapper/kitty-data ]] ||
      fail "$dumps is not on the LUKS volume"
    [[ $(stat -c '%a %U:%G' "$dumps") == '700 deploy:deploy' ]] ||
      fail "$dumps is not mode 700, owned by deploy: $(stat -c '%a %U:%G' "$dumps")"
    ssh_as deploy /root/deploy-key "echo dump >$dumps/probe.dump && rm $dumps/probe.dump" ||
      fail "deploy cannot write a dump into $dumps over SSH"
    ! sudo -u alice ls "$dumps" >/dev/null 2>&1 || fail "another user can read $dumps"
    ! sudo -u alice touch "$dumps/x" 2>/dev/null || fail "another user can write to $dumps"
    ok "the dumps directory is on the volume, and only deploy can use it"
    ;;

  setup-repairs-dumps-dir)
    chown root:root "$dumps"
    chmod 755 "$dumps"
    "$setup" "$conf" </dev/null >/tmp/run-repair.log 2>&1 ||
      fail "setup.sh failed, see /tmp/run-repair.log"
    [[ $(stat -c '%a %U:%G' "$dumps") == '700 deploy:deploy' ]] ||
      fail "setup.sh did not repair $dumps: $(stat -c '%a %U:%G' "$dumps")"
    "$setup" "$conf" </dev/null >/tmp/run-after-repair.log 2>&1 ||
      fail "setup.sh failed, see /tmp/run-after-repair.log"
    grep -q 'No changes' /tmp/run-after-repair.log ||
      fail "the run after the repair changed things: $(cat /tmp/run-after-repair.log)"
    ok "setup.sh puts back the dumps directory's owner and mode, then changes nothing"
    # A dumps symlink would send dumps to the root disk.
    mv "$dumps" "$dumps.real"
    install -d -m 700 /root/off-volume
    ln -s /root/off-volume "$dumps"
    if "$setup" "$conf" </dev/null >/tmp/run-symlink.log 2>&1; then
      fail "setup.sh accepted $dumps as a symlink"
    fi
    grep -q "$dumps is a symlink" /tmp/run-symlink.log ||
      fail "no clear refusal: $(cat /tmp/run-symlink.log)"
    [[ $(stat -c '%a %U:%G' /root/off-volume) == '700 root:root' ]] ||
      fail "setup.sh changed the symlink's target"
    rm "$dumps"
    rmdir /root/off-volume
    mv "$dumps.real" "$dumps"
    ok "setup.sh refuses a dumps symlink and leaves its target alone"
    ;;

  jobs-are-scheduled)
    for timer in kitty-backup.timer kitty-restore-test.timer kitty-alive.timer; do
      systemctl is-enabled --quiet "$timer" || fail "$timer is not enabled"
      systemctl is-active --quiet "$timer" || fail "$timer is not running"
    done
    [[ $(systemctl show -p TimersCalendar --value kitty-backup.timer) == *'OnCalendar=*-*-* *:00:00'* ]] ||
      fail "the backup does not run every hour: $(systemctl show -p TimersCalendar kitty-backup.timer)"
    [[ $(systemctl show -p TimersCalendar --value kitty-restore-test.timer) == *'OnCalendar=Sun *-*-* 03:30:00'* ]] ||
      fail "the restore test does not run every week"
    [[ $(systemctl show -p TimersCalendar --value kitty-alive.timer) == *'OnCalendar=*-*-* *:*:00'* ]] ||
      fail "the alive check does not run every minute"
    ok "the hourly backup, the weekly restore test and the per-minute check are scheduled"
    version=$(restic version)
    if ! [[ $version =~ ^restic\ 0\.([0-9]+)\. ]] || ((BASH_REMATCH[1] < 17)); then
      fail "restic is older than 0.17, which --stdin-from-command needs: $version"
    fi
    ok "$version is installed"
    # From here on, only this test starts the backup and the restore
    # test, so the counts below hold. The reboot below starts them again.
    systemctl stop kitty-backup.timer kitty-restore-test.timer
    ;;

  backup-stand-ins)
    # Healthchecks.io: a local server that logs each ping.
    systemd-run --quiet --unit=fake-healthchecks \
      python3 /kitty-ops/tests/server/fake-healthchecks.py 8099 "$pings"
    # The backup provider: an SFTP account on this box, reached with a key,
    # as a storage box would be.
    useradd --create-home --shell /bin/bash backup-provider
    ssh-keygen -q -t ed25519 -N '' -C provider-test -f /root/provider-key
    install -d -m 700 -o backup-provider -g backup-provider /home/backup-provider/.ssh
    install -m 600 -o backup-provider -g backup-provider /root/provider-key.pub \
      /home/backup-provider/.ssh/authorized_keys
    [[ -d $backup_dir ]] || fail "$backup_dir does not exist"
    install -m 600 /root/provider-key "$backup_dir/provider-key"
    # As the runbook says to write it, from server/kitty-jobs.env.example.
    restic_password=$(head -c 24 /dev/urandom | base64)
    install -m 600 /dev/null "$jobs_env"
    cat >"$jobs_env" <<EOF
RESTIC_REPOSITORY='sftp:backup-provider@127.0.0.1:/home/backup-provider/repo'
RESTIC_PASSWORD='$restic_password'
KITTY_SFTP_COMMAND='ssh -i $backup_dir/provider-key -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR backup-provider@127.0.0.1 -s sftp'
KITTY_BACKEND_PROJECT='kitty-backend'
KITTY_BOT_PROJECT='kitty-telegram-bot'
HC_PING_ALIVE='http://127.0.0.1:8099/alive'
HC_PING_BACKUP='http://127.0.0.1:8099/backup'
HC_PING_RESTORE_TEST='http://127.0.0.1:8099/restore-test'
EOF
    kitty-jobs restic init >/tmp/restic-init.log 2>&1 ||
      fail "restic init failed: $(cat /tmp/restic-init.log)"
    ok "a test restic repository lives with the stand-in backup provider"

    # The backend and bot stacks, which deploy brings up over SSH as CI
    # will. Postgres keeps its data on the volume, as the backend's does.
    install -d -o deploy -g deploy /home/deploy/kitty-backend /home/deploy/kitty-telegram-bot
    cat >/home/deploy/kitty-backend/compose.yaml <<'EOF'
services:
  postgres:
    image: postgres:18.7-alpine@sha256:160c9d77c84f677c94b26bd4756374f9e5a482a2d225b727776e4d8ad864bf58
    restart: unless-stopped
    environment: { POSTGRES_USER: kitty_owner, POSTGRES_PASSWORD: test-only, POSTGRES_DB: kitty }
    volumes: [/srv/kitty-data/postgres:/var/lib/postgresql]
    healthcheck: { test: [CMD, pg_isready, -U, kitty_owner, -d, kitty], interval: 2s }
    networks: [kitty]
  backend:
    image: busybox:1.37
    restart: unless-stopped
    command: sleep 100000
    healthcheck: { test: [CMD, "true"], interval: 2s }
    depends_on: { postgres: { condition: service_healthy } }
    networks: [kitty]
networks:
  kitty: { external: true }
EOF
    # The bot's image has no healthcheck yet, so neither has its stand-in.
    cat >/home/deploy/kitty-telegram-bot/compose.yaml <<'EOF'
services:
  bot:
    image: busybox:1.37
    restart: unless-stopped
    command: sleep 100000
    networks: [kitty]
networks:
  kitty: { external: true }
EOF
    for stack in kitty-backend kitty-telegram-bot; do
      ssh_as deploy /root/deploy-key \
        docker compose --project-directory "$stack" up -d --wait --quiet-pull ||
        fail "deploy cannot bring up the $stack stand-in"
    done
    sql kitty <<'EOF' || fail "cannot load the test data"
CREATE ROLE kitty_app LOGIN;
CREATE TABLE users (id uuid PRIMARY KEY DEFAULT uuidv7(), time_zone text NOT NULL DEFAULT 'Europe/Berlin');
CREATE TABLE groups (id uuid PRIMARY KEY DEFAULT uuidv7(), name text NOT NULL);
GRANT SELECT, INSERT ON users, groups TO kitty_app;
INSERT INTO users DEFAULT VALUES;
INSERT INTO users DEFAULT VALUES;
INSERT INTO users DEFAULT VALUES;
INSERT INTO groups (name) VALUES ('Flat'), ('Trip');
EOF
    ok "the stand-in backend and bot stacks run, with test data in Postgres"
    ;;

  hourly-backup-lands)
    before=$(pings_of backup)
    touch /tmp/before-backup
    sleep 1
    systemctl start kitty-backup.service ||
      fail "the backup failed:
$(job_log kitty-backup.service)"
    [[ $(snapshot_count kitty.dump) == 1 ]] || fail "no snapshot holds /kitty.dump"
    [[ $(snapshot_count globals.sql) == 1 ]] || fail "no snapshot holds /globals.sql"
    [[ $(kitty-jobs restic dump --host kitty --path /kitty.dump latest /kitty.dump |
      head -c 5) == PGDMP ]] || fail "/kitty.dump is not a pg_dump -Fc file"
    grep -q '^CREATE ROLE kitty_app;' < <(
      kitty-jobs restic dump --host kitty --path /globals.sql latest /globals.sql
    ) || fail "/globals.sql lacks the roles"
    ok "an hourly backup lands both dumps in the restic repository"
    [[ $(pings_of backup) == $((before + 1)) ]] ||
      fail "the backup sent $(($(pings_of backup) - before)) pings, not 1"
    ok "the backup pings Healthchecks.io"
    found=$(dump_files_newer_than /tmp/before-backup)
    [[ -z $found ]] || fail "the backup left dump files on the root disk: $found"
    [[ -z $(ls -A "$backup_dir/tmp") ]] || fail "the backup left temporary files on the volume"
    ok "the backup writes no dump file on the server"
    ;;

  failed-dump-saves-nothing)
    cp "$jobs_env" /root/kitty-jobs.env.good
    # The last value wins, so pg_dump asks for a database that isn't there.
    echo "KITTY_DB_NAME='no_such_database'" >>"$jobs_env"
    snapshots_before=$(snapshot_count kitty.dump) before=$(pings_of backup)
    touch /tmp/before-failed-backup
    sleep 1
    if systemctl start kitty-backup.service; then
      fail "the backup succeeded although pg_dump failed"
    fi
    install -m 600 /root/kitty-jobs.env.good "$jobs_env"
    grep -q 'no_such_database' <<<"$(job_log kitty-backup.service)" ||
      fail "the backup's log does not say pg_dump failed:
$(job_log kitty-backup.service)"
    [[ $(snapshot_count kitty.dump) == "$snapshots_before" ]] ||
      fail "restic saved a snapshot of the failed dump"
    [[ $(pings_of backup) == "$before" ]] || fail "the failed backup pinged Healthchecks.io"
    found=$(dump_files_newer_than /tmp/before-failed-backup)
    [[ -z $found ]] || fail "the failed backup left dump files: $found"
    ok "a dump command that fails leaves no new snapshot and sends no ping"
    ;;

  deploy-dumps-pruned)
    # As the backend deploy leaves them, one dated file per deploy.
    sudo -u deploy touch -d '31 days ago' "$dumps/kitty-31-days.dump"
    sudo -u deploy touch -d '29 days ago' "$dumps/kitty-29-days.dump"
    systemctl start kitty-backup.service ||
      fail "the backup failed:
$(job_log kitty-backup.service)"
    [[ ! -e $dumps/kitty-31-days.dump ]] || fail "a deploy dump older than 30 days is still there"
    [[ -e $dumps/kitty-29-days.dump ]] || fail "a deploy dump younger than 30 days was deleted"
    rm "$dumps/kitty-29-days.dump"
    ok "the hourly backup deletes deploy dumps older than 30 days"
    ;;

  retention-policy)
    # Older snapshots, as earlier hourly backups would have left them: one
    # in the middle of each of the 47 hours before this one, and one at
    # noon on each of the days 5 to 40 ago. All count back from one fixed
    # time, so no two share an hour. Each gets a tag, so the check can
    # name it.
    now=$(date +%s)
    for hours in $(seq 47); do
      printf x | kitty-jobs restic backup --quiet --host kitty --tag "hour-$hours" \
        --stdin --stdin-filename kitty.dump \
        --time "$(date -d "@$(((now / 3600 - hours) * 3600 + 1800))" '+%F %T')"
    done
    # Seconds since the epoch, since date reads "12:00 -5 days" as a time
    # zone. The server runs on UTC.
    for days in $(seq 5 40); do
      printf x | kitty-jobs restic backup --quiet --host kitty --tag "day-$days" \
        --stdin --stdin-filename kitty.dump \
        --time "$(date -d "@$(((now / 86400 - days) * 86400 + 43200))" '+%F %T')"
    done
    systemctl start kitty-backup.service ||
      fail "the backup failed:
$(job_log kitty-backup.service)"
    kept=" $(kitty-jobs restic snapshots --json --host kitty --path /kitty.dump |
      python3 -c 'import json, sys
print(" ".join(t for s in json.load(sys.stdin) for t in s.get("tags") or []))') "
    # The 48 hourly snapshots: the new backup and the hours before it. The
    # earlier phases' backups may fall in the hour before this one, and the
    # new one in the hour after, so count from 2 hours back to 46.
    for hours in $(seq 2 46); do
      [[ $kept == *" hour-$hours "* ]] || fail "the snapshot from $hours hours ago is gone"
    done
    # The 30 daily snapshots: today, the two or three days the hourly ones
    # cover, maybe one more if this test crossed midnight, then the noon
    # snapshots, which so reach back to day 29 at least and day 32 at most.
    for days in $(seq 5 29); do
      [[ $kept == *" day-$days "* ]] || fail "the daily snapshot from $days days ago is gone"
    done
    for days in $(seq 33 40); do
      [[ $kept != *" day-$days "* ]] || fail "the daily snapshot from $days days ago is still there"
    done
    removable=$(kitty-jobs restic forget --dry-run --json --host kitty \
      --keep-hourly 48 --keep-daily 30 |
      python3 -c 'import json, sys
print(sum(len(g.get("remove") or []) for g in json.load(sys.stdin)))')
    [[ $removable == 0 ]] || fail "$removable snapshots outlive the retention policy"
    ok "restic keeps 48 hourly and 30 daily snapshots, and prunes the rest"
    ;;

  restore-test-passes)
    restores=$(pings_of restore-test) backups=$(pings_of backup)
    volumes_before=$(docker volume ls --quiet | sort)
    touch /tmp/before-restore-test
    sleep 1
    systemctl start kitty-restore-test.service ||
      fail "the restore test failed:
$(job_log kitty-restore-test.service)"
    [[ $(pings_of backup) == $((backups + 1)) ]] || fail "the restore test took no fresh backup first"
    newest=$(sql kitty <<<'SELECT id FROM users ORDER BY id DESC LIMIT 1')
    log=$(journalctl -q -o cat -u kitty-restore-test.service \
      --since "@$(stat -c %Y /tmp/before-restore-test)")
    grep -q "row counts of 2 tables match" <<<"$log" ||
      fail "the restore test did not compare the row counts:
$log"
    grep -q "newest User $newest is there" <<<"$log" ||
      fail "the restore test did not find the newest User $newest:
$log"
    ok "the restore test restores the latest dump, and checks the counts and the newest User"
    [[ $(pings_of restore-test) == $((restores + 1)) ]] ||
      fail "the restore test did not ping Healthchecks.io"
    ok "the restore test pings Healthchecks.io"
    [[ -z $(docker ps --all --quiet --filter name=kitty-restore-test) ]] ||
      fail "the throwaway Postgres container is still there"
    [[ $(docker volume ls --quiet | sort) == "$volumes_before" ]] ||
      fail "the restore test left Docker volumes behind"
    [[ ! -e $backup_dir/restore-test ]] || fail "the restored data is still on the volume"
    found=$(dump_files_newer_than /tmp/before-restore-test)
    [[ -z $found ]] || fail "the restore test left dump files on the root disk: $found"
    ok "the restore test removes its container and data afterwards"
    ;;

  restore-test-catches-a-bad-restore)
    # A User who signs up after the latest backup: the restore misses
    # them, as it would miss data a broken backup dropped.
    missing=$(sql kitty <<<'INSERT INTO users DEFAULT VALUES RETURNING id')
    if kitty-jobs restore-test >/tmp/bad-restore.log 2>&1; then
      fail "the restore test passed without the newest User"
    fi
    grep -q 'public.users' /tmp/bad-restore.log ||
      fail "the restore test did not name the table whose count differs:
$(cat /tmp/bad-restore.log)"
    grep -q "newest User $missing is not there" /tmp/bad-restore.log ||
      fail "the restore test did not report the missing User:
$(cat /tmp/bad-restore.log)"
    [[ -z $(docker ps --all --quiet --filter name=kitty-restore-test) ]] ||
      fail "a failed restore test left its container behind"
    [[ ! -e $backup_dir/restore-test ]] || fail "a failed restore test left its data behind"
    ok "the restore test fails, and cleans up, when the restore misses data"
    ;;

  alive-pings-while-healthy)
    before=$(pings_of alive)
    # The timer runs the check each minute. The bot's stand-in has no
    # healthcheck, so the check also waits until it has been up a minute.
    for _ in $(seq 140); do
      (($(pings_of alive) > before)) && break
      sleep 1
    done
    (($(pings_of alive) > before)) || fail "no per-minute ping in 140 seconds:
$(job_log kitty-alive.service)"
    ok "while the backend and the bot are healthy, Healthchecks.io gets a ping every minute"
    ;;

  alive-stops-when-a-service-stops)
    docker stop kitty-backend-backend-1 >/dev/null
    before=$(pings_of alive)
    sleep 70
    [[ $(pings_of alive) == "$before" ]] || fail "the ping went on with the backend stopped"
    grep -q 'backend of kitty-backend is exited' <<<"$(job_log kitty-alive.service)" ||
      fail "the check does not say the backend stopped:
$(job_log kitty-alive.service)"
    ok "stopping the backend container stops the per-minute ping"
    docker start kitty-backend-backend-1 >/dev/null
    for _ in $(seq 30); do
      systemctl start kitty-alive.service 2>/dev/null && break
      sleep 1
    done
    (($(pings_of alive) > before)) || fail "the ping did not come back with the backend"
    # A bot that crash-loops is up for moments at a time. Without a
    # healthcheck, only a minute up counts as healthy.
    docker restart kitty-telegram-bot-bot-1 >/dev/null
    if systemctl start kitty-alive.service 2>/dev/null; then
      fail "the check passed for a bot that started moments ago"
    fi
    grep -q 'bot of kitty-telegram-bot has been up less than a minute' <<<"$(job_log kitty-alive.service)" ||
      fail "the check does not say the bot just started:
$(job_log kitty-alive.service)"
    ok "a bot without a healthcheck counts as healthy only after a minute up"
    ;;

  container-logs-go-to-journald)
    [[ $(docker info -f '{{.LoggingDriver}}') == journald ]] ||
      fail "Docker's default log driver is not journald"
    # A Compose stack that stands in for a service, here and across the
    # reboot below. deploy brings it up over SSH, as CI will, and it sets
    # no logging driver, as the service repos' stacks set none.
    install -d -o deploy -g deploy /home/deploy/probe
    cat >/home/deploy/probe/compose.yaml <<'EOF'
services:
  probe:
    image: busybox:1.37
    restart: unless-stopped
    command: sh -c 'echo probe-says-hello; sleep 100000'
    volumes: [/srv/kitty-data/probe:/data]
    healthcheck: { test: [CMD, "true"], interval: 2s }
    networks: [kitty]
networks:
  kitty: { external: true }
EOF
    ssh_as deploy /root/deploy-key \
      docker compose --project-directory probe up -d --wait --quiet-pull ||
      fail "deploy cannot bring up a Compose stack over SSH"
    grep -qx probe-says-hello <<<"$(journalctl -q -o cat CONTAINER_NAME=probe-probe-1)" ||
      fail "the container's output is not in the journal"
    grep -qx probe-says-hello <<<"$(docker logs probe-probe-1 2>&1)" ||
      fail "docker logs shows nothing"
    ok "container output lands in the journal, and docker logs still works"
    # journald drops a journal file once its newest entry passes
    # MaxRetentionSec, so an entry can live MaxRetentionSec plus one file's
    # span (MaxFileSec), plus up to a day until the next daily rotation.
    # That must stay a day under 30, as a margin for clock and timer drift.
    config=$(systemd-analyze cat-config systemd/journald.conf)
    # The value journald uses: the last one it reads.
    journald_setting() { grep "^$1=" <<<"$config" | tail -n1 | cut -d= -f2; }
    [[ $(journald_setting Storage) == persistent ]] || fail "the journal is not kept on disk"
    retention=$(journald_setting MaxRetentionSec) file_span=$(journald_setting MaxFileSec)
    [[ $retention =~ ^([0-9]+)day$ ]] || fail "MaxRetentionSec is not in days: $retention"
    days=${BASH_REMATCH[1]}
    [[ $file_span == 1day ]] || fail "MaxFileSec is not 1day: $file_span"
    ((days + 1 + 1 <= 29)) || fail "entries can live past 29 days: $retention"
    ok "the journal keeps no entry past 29 days, a day under the 30-day cap"
    ;;

  power-off)
    [[ -d /srv/kitty-data/probe ]] || fail "the probe's bind mount is not on the volume"
    echo written-before-reboot >/srv/kitty-data/probe/marker
    shut_down_volume
    ;;

  stays-locked-after-boot)
    ! grep -qsx kitty-data /sys/block/dm-*/dm/name || fail "the volume was unlocked at boot"
    ! mountpoint -q /srv/kitty-data || fail "something is mounted at /srv/kitty-data"
    ok "the volume stays locked after boot"
    ! systemctl is-active --quiet docker.service || fail "Docker started without the volume"
    ! systemctl is-active --quiet docker.socket || fail "docker.socket listens without the volume"
    ! sudo -u deploy docker ps >/dev/null 2>&1 || fail "deploy can reach Docker"
    ok "Docker and every container stay down until the volume is unlocked"
    ! mkdir /srv/kitty-data/probe 2>/dev/null || fail "jobs can write to the bare mount point"
    ok "nothing can write to the root disk at /srv/kitty-data"
    if "$setup" "$conf" </dev/null >/tmp/run-locked.log 2>&1; then
      fail "setup.sh succeeded with the volume locked"
    fi
    grep -q 'volume is locked. Unlock it as docs/runbook.md says' /tmp/run-locked.log ||
      fail "setup.sh did not point to the runbook: $(cat /tmp/run-locked.log)"
    ! grep -q '^changed:' /tmp/run-locked.log || fail "setup.sh changed things while locked"
    ok "setup.sh with the volume locked changes nothing and points to the runbook"
    ;;

  dumps-fail-while-locked)
    [[ ! -e $dumps ]] || fail "$dumps exists while the volume is locked"
    # A deploy's dump step, and one that tries to make the directory first.
    ! sudo -u deploy sh -c "echo dump >$dumps/deploy.dump" 2>/dev/null ||
      fail "deploy wrote a dump while the volume is locked"
    ! sudo -u deploy sh -c "mkdir -p $dumps && echo dump >$dumps/deploy.dump" 2>/dev/null ||
      fail "deploy made $dumps and wrote a dump while the volume is locked"
    [[ -z $(ls -A /srv/kitty-data) ]] ||
      fail "files landed on the root disk: $(ls -A /srv/kitty-data)"
    ok "with the volume locked, a dump fails and writes nothing"
    ;;

  jobs-fail-while-locked)
    # The fake Healthchecks.io went with the reboot. Bring it back, so a
    # ping would land if a job sent one.
    systemd-run --quiet --unit=fake-healthchecks \
      python3 /kitty-ops/tests/server/fake-healthchecks.py 8099 "$pings"
    before=$(grep -c . "$pings")
    touch /tmp/before-locked-jobs
    sleep 1
    for job in kitty-backup kitty-restore-test kitty-alive; do
      if systemctl start "$job.service" 2>/dev/null; then
        fail "$job succeeded with the volume locked"
      fi
    done
    grep -q '/srv/kitty-data is not mounted' <<<"$(job_log kitty-backup.service)" ||
      fail "the backup does not say the volume is not mounted:
$(job_log kitty-backup.service)"
    [[ $(grep -c . "$pings") == "$before" ]] || fail "a job pinged with the volume locked"
    [[ -z $(ls -A /srv/kitty-data) ]] ||
      fail "files landed on the root disk: $(ls -A /srv/kitty-data)"
    found=$(dump_files_newer_than /tmp/before-locked-jobs)
    [[ -z $found ]] || fail "a job left dump files on the root disk: $found"
    ok "with the volume locked, the backup, the restore test and the check fail, write nothing, and send no ping"
    ;;

  runbook-unlock)
    # The runbook's unlock step, with the passphrase on stdin.
    kitty-unlock <"$passphrase" >/tmp/unlock.log 2>&1 ||
      fail "kitty-unlock failed: $(cat /tmp/unlock.log)"
    ok "kitty-unlock unlocks the volume"
    ;;

  services-come-back)
    [[ $(cat /srv/kitty-data/probe/marker) == written-before-reboot ]] ||
      fail "the data written before the reboot is gone"
    ok "the data on the volume survived the reboot"
    # The runbook's checks, step 3.
    grep -q '^probe ' <<<"$(docker compose ls --all)" ||
      fail "docker compose ls does not list the probe stack"
    for _ in $(seq 30); do
      status=$(docker ps --all --filter label=com.docker.compose.project=probe \
        --format 'table {{.Names}}\t{{.Status}}')
      [[ $status == *'(healthy)'* ]] && break
      sleep 1
    done
    [[ $status == *'probe-probe-1'*'(healthy)'* ]] ||
      fail "the probe stack did not come back healthy: $status"
    [[ $(grep -cx probe-says-hello < <(journalctl -q -o cat CONTAINER_NAME=probe-probe-1)) == 2 ]] ||
      fail "the journal does not hold the probe's output from both boots"
    ok "containers come back healthy once the volume is unlocked"
    ;;

  jobs-come-back)
    before=$(pings_of alive)
    for _ in $(seq 140); do
      (($(pings_of alive) > before)) && break
      sleep 1
    done
    (($(pings_of alive) > before)) || fail "no per-minute ping after the unlock:
$(job_log kitty-alive.service)"
    ok "after the unlock, the per-minute ping comes back"
    before=$(pings_of backup)
    systemctl start kitty-backup.service ||
      fail "the backup failed after the unlock:
$(job_log kitty-backup.service)"
    [[ $(pings_of backup) == $((before + 1)) ]] || fail "the backup did not ping after the unlock"
    ok "after the unlock, the backup works again"
    ;;

  teardown)
    # Leave the mapping alone if prepare found it belonged to someone else.
    [[ -e /root/owns-mapping ]] || exit 0
    # Bash ignores set -e inside a function called before ||, so every
    # step runs even if an earlier one finds nothing to stop.
    shut_down_volume 2>/dev/null || true
    ;;

  *) fail "unknown phase" ;;
esac
