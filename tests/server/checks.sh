#!/usr/bin/env bash
# Checks for tests/server/run.sh. Runs inside the test container as root:
#   checks.sh <phase>
set -euo pipefail

setup=/kitty-ops/server/setup.sh
conf=/root/setup.conf
passphrase=/root/test-passphrase
dumps=/srv/kitty-data/dumps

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
    systemd-journald.service; do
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
volume /var/lib/kitty-data.luks 64M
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
      grep -E 'Reload|Start|Stop' || true)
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

  teardown)
    # Leave the mapping alone if prepare found it belonged to someone else.
    [[ -e /root/owns-mapping ]] || exit 0
    # Bash ignores set -e inside a function called before ||, so every
    # step runs even if an earlier one finds nothing to stop.
    shut_down_volume 2>/dev/null || true
    ;;

  *) fail "unknown phase" ;;
esac
