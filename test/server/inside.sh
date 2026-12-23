#!/usr/bin/env bash
# Runs inside the test container as root (see run.sh). Uses the scripts
# the way the runbook does and checks the results.
set -uo pipefail

repo=/opt/kitty-ops
keys=/root/test-keys
users=/root/users
failed=0

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failed=1; }
expect() { # expect DESCRIPTION COMMAND...: passes if the command succeeds
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi
}
expect_not() { # expect_not DESCRIPTION COMMAND...: passes if the command fails
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then fail "$what"; else pass "$what"; fi
}

ssh_as() { # ssh_as KEY USER COMMAND...: key login to this server
  local key=$1 user=$2; shift 2
  ssh -i "$keys/$key" -o BatchMode=yes -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o PasswordAuthentication=no \
    -o ConnectTimeout=5 "$user@127.0.0.1" "$@"
}
password_login() { # password_login USER PASSWORD
  sshpass -p "$2" ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
    -o ConnectTimeout=5 "$1@127.0.0.1" true
}
random() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

# Everything the script may change. A second run must leave all of it alone,
# including modification times.
snapshot() {
  find /etc /srv /home /root/.ssh /usr/local /var/lib/ufw \
    -path /srv/kitty-data -prune -o -printf '%p %M %u:%g %s %T@\n' 2>/dev/null | sort
  lsattr -d /srv/kitty-data 2>/dev/null
  getent passwd; getent group
  ufw status verbose 2>/dev/null
  docker network ls --format '{{.Name}} {{.ID}}' 2>/dev/null
  systemctl list-unit-files --no-legend 2>/dev/null
}

echo "== Test users and keys"
mkdir -p "$keys"
for u in alice bob deploy; do ssh-keygen -q -t ed25519 -N '' -C "$u-test" -f "$keys/$u"; done
{
  echo "# Test users. The format is <name> <public key>."
  echo "alice $(cat "$keys/alice.pub")"
  echo ""
  echo "bob $(cat "$keys/bob.pub")"
  echo "deploy $(cat "$keys/deploy.pub")"
} >"$users"

echo "== Control: before the script, root and password logins work"
install -d -m 0700 /root/.ssh
cp "$keys/alice.pub" /root/.ssh/authorized_keys
useradd -m carol
carol_pw=$(random)
echo "carol:$carol_pw" | chpasswd
expect "root key login works before setup" ssh_as alice root true
expect "password login works before setup" password_login carol "$carol_pw"
syslog_marker=syslog-marker-$(random)
logger "$syslog_marker"
sleep 2
expect "journal lines reach /var/log/syslog before setup" grep -q "$syslog_marker" /var/log/syslog

echo "== First run"
if "$repo/server/setup.sh" "$users" >/root/run1.log 2>&1; then
  pass "first run succeeds"
else
  fail "first run succeeds"; cat /root/run1.log
  exit 1
fi
snapshot >/root/snapshot1

echo "== Second run"
if "$repo/server/setup.sh" "$users" >/root/run2.log 2>&1; then
  pass "second run succeeds"
else
  fail "second run succeeds"; cat /root/run2.log
fi
snapshot >/root/snapshot2
if grep -qx 'Done: 0 changes.' /root/run2.log; then
  pass "second run reports no changes"
else
  fail "second run reports no changes"; grep -v '^ok' /root/run2.log
fi
if diff -u /root/snapshot1 /root/snapshot2; then
  pass "second run changes no file, user, rule or network"
else
  fail "second run changes no file, user, rule or network"
fi

echo "== check.sh"
if "$repo/server/check.sh" "$users"; then pass "check.sh passes"; else fail "check.sh passes"; fi

echo "== SSH"
expect "alice logs in with her key" ssh_as alice alice true
expect "alice can sudo" ssh_as alice alice sudo -n true
expect "bob logs in with his key" ssh_as bob bob true
expect_not "alice's key doesn't open bob's account" ssh_as alice bob true
expect_not "root login with a key fails" ssh_as alice root true
expect_not "password login fails" password_login carol "$carol_pw"
expect "deploy logs in with its key" ssh_as deploy deploy true
expect_not "deploy can't sudo" ssh_as deploy deploy sudo -n true

expect "deploy sees the kitty network" ssh_as deploy deploy docker network inspect kitty

echo "== Updates"
# The test image installs the packages ahead, so the lists may be missing.
apt-get -qq update >/dev/null 2>&1
expect "apt knows Docker's repository" grep -q download.docker.com <(apt-cache policy docker-ce)
uu_log=$(unattended-upgrade --dry-run -d 2>&1)
expect "unattended-upgrades allows Docker's repository" grep -q 'origin=Docker' <<<"$uu_log"
expect_not "unattended-upgrades doesn't skip Docker's repository" grep -q 'Marking not allowed.*o=Docker' <<<"$uu_log"

echo "== Container logs"
marker=log-marker-$(random)
docker run --name logtest busybox:1.37 echo "$marker" >/dev/null 2>&1
sleep 2 # let journald and rsyslog catch up
expect "a container's log is in the journal" grep -q "$marker" <(journalctl CONTAINER_NAME=logtest --no-pager)
expect "docker logs still shows it" grep -q "$marker" <(docker logs logtest 2>&1)
expect_not "it isn't copied to /var/log/syslog" grep -rq "$marker" /var/log/syslog
docker rm logtest >/dev/null

echo "== Volume locked: nothing can use the empty mount point"
mp=/srv/kitty-data
expect "the mount point exists" test -d "$mp"
expect_not "kitty-volume status says it's not unlocked" kitty-volume status
expect_not "nobody can create the postgres folder on the root disk" mkdir "$mp/postgres"
expect_not "a short-syntax bind mount can't start" docker run --rm -v "$mp/postgres:/var/lib/postgresql" busybox:1.37 true
expect_not "a long-syntax bind mount can't start" docker run --rm --mount "type=bind,src=$mp/postgres,dst=/var/lib/postgresql" busybox:1.37 true

echo "== Volume: create, as on the rehearsal (the fallback file on the root disk)"
volume_file=/var/lib/kitty-data.luks
pass_phrase=$(random)$(random)
truncate -s 256M "$volume_file"
if printf '%s\n%s\n' "$pass_phrase" "$pass_phrase" | kitty-volume create --yes "$volume_file"; then
  pass "kitty-volume create succeeds"
else
  fail "kitty-volume create succeeds"
fi
expect "kitty-volume status says it's mounted" kitty-volume status
expect "the mount is the LUKS volume" grep -q 'type: *LUKS2' <(cryptsetup status kitty-data)
expect "the passphrase isn't on disk" bash -c "! grep -rqsF '$pass_phrase' /etc /root /var/lib/kitty-data.luks /srv/kitty-data"
expect "check.sh passes with the volume mounted" "$repo/server/check.sh" "$users"
"$repo/server/setup.sh" "$users" >/root/run3.log 2>&1
expect "setup.sh changes nothing with the volume mounted" grep -qx 'Done: 0 changes.' /root/run3.log

echo "== Postgres runs on the volume"
pg_ready() { # wait up to 60 s for the pg container
  local _
  for _ in $(seq 60); do
    docker exec pg pg_isready -q -U postgres 2>/dev/null && return 0
    sleep 1
  done
  return 1
}
docker run -d --name pg -e POSTGRES_PASSWORD="$(random)" \
  --mount "type=bind,src=$mp/postgres,dst=/var/lib/postgresql" postgres:18-alpine >/dev/null
expect "Postgres starts on the volume" pg_ready
docker exec pg psql -q -U postgres -c "create table marker (note text); insert into marker values ('kept')" >/dev/null 2>&1
expect "its data is on the volume" test -f "$mp/postgres/18/docker/PG_VERSION"
docker stop pg >/dev/null

echo "== Reboot, as far as a container can: unmount and close"
umount "$mp" && cryptsetup close kitty-data
expect_not "kitty-volume status says it's locked" kitty-volume status
expect "the mount point is empty" test -z "$(ls -A "$mp")"
expect "check.sh passes with the volume locked" "$repo/server/check.sh" "$users"
expect_not "Postgres can't start while the volume is locked" docker start pg
expect_not "a wrong passphrase doesn't unlock it" bash -c "printf 'wrong-passphrase\n' | kitty-volume unlock"
expect_not "it stays locked" kitty-volume status

echo "== Unlock with the runbook's command"
expect "kitty-volume unlock succeeds" bash -c "printf '%s\n' '$pass_phrase' | kitty-volume unlock"
expect "kitty-volume status says it's mounted" kitty-volume status
expect "unlocking again does nothing and succeeds" kitty-volume unlock </dev/null
expect "Postgres starts again" docker start pg
expect "Postgres is ready" pg_ready
expect "the data survived" grep -q kept <(docker exec pg psql -At -U postgres -c 'select note from marker')
docker stop pg >/dev/null

echo "== create never erases the volume"
expect_not "kitty-volume create refuses a second time" bash -c "printf 'x\nx\n' | kitty-volume create --yes $volume_file"
umount "$mp" && cryptsetup close kitty-data
mv /etc/kitty/volume.conf /root/volume.conf.bak
expect_not "kitty-volume create refuses a LUKS file even without its config" bash -c "printf 'x\nx\n' | kitty-volume create --yes $volume_file"

echo "== After a reinstall of the root disk: attach, then unlock"
expect "kitty-volume attach succeeds" kitty-volume attach "$volume_file"
expect "kitty-volume unlock succeeds" bash -c "printf '%s\n' '$pass_phrase' | kitty-volume unlock"
expect "Postgres starts again" docker start pg
expect "Postgres is ready" pg_ready
expect "the data survived" grep -q kept <(docker exec pg psql -At -U postgres -c 'select note from marker')
docker rm -f pg >/dev/null

echo "== setup.sh stops if files appeared on the bare mount point"
umount "$mp" && cryptsetup close kitty-data
chattr -i "$mp" && touch "$mp/stray"
expect_not "setup.sh refuses to go on" "$repo/server/setup.sh" "$users"
expect "and leaves the file for a person to look at" test -f "$mp/stray"
rm "$mp/stray"
expect "once it's gone, setup.sh guards the mount point again" "$repo/server/setup.sh" "$users"
expect "check.sh passes" "$repo/server/check.sh" "$users"

if [[ $failed == 0 ]]; then echo "inside.sh: all passed"; fi
exit "$failed"
