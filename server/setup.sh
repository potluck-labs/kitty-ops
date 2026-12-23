#!/usr/bin/env bash
# Sets up a Kitty server on a fresh Ubuntu 24.04 machine (local ADR 0001).
# It can run more than once: a second run changes nothing.
#
# Usage: sudo ./setup.sh USERS_FILE
#
# USERS_FILE has one line per SSH public key: "<name> <public key>".
# See users.example. The name "deploy" is the CI deploy user. Every other
# name becomes a developer with sudo.
#
# Each step prints "ok" when it found things as they should be, or
# "changed" when it had to change something. The last line counts the
# changes. The LUKS volume is set up apart from this, with kitty-volume.
set -euo pipefail

# shellcheck source=server/lib.sh
. "$(dirname "$0")/lib.sh"

changes=0
ok() { echo "ok       $*"; }
changed() {
  echo "changed  $*"
  changes=$((changes + 1))
}

# write_file PATH MODE OWNER:GROUP < CONTENT
# Writes the file only if its content, mode or owner differ.
# Sets file_changed to 1 if it wrote, else 0.
file_changed=0
write_file() {
  local path=$1 mode=$2 owner=$3 tmp
  tmp=$(mktemp)
  cat >"$tmp"
  if [[ -f $path ]] && cmp -s "$tmp" "$path" &&
    [[ $(stat -c '%a %U:%G' "$path") == "$mode $owner" ]]; then
    rm -f "$tmp"
    file_changed=0
    ok "$path"
  else
    install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$path"
    rm -f "$tmp"
    file_changed=1
    changed "$path"
  fi
}

# ensure_dir PATH MODE OWNER:GROUP
ensure_dir() {
  local path=$1 mode=$2 owner=$3
  if [[ -d $path && $(stat -c '%a %U:%G' "$path") == "$mode $owner" ]]; then
    ok "$path/"
  else
    install -d -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$path"
    changed "$path/"
  fi
}

# ensure_packages PACKAGE...: installs the ones that are missing
ensure_packages() {
  local missing=() pkg
  for pkg in "$@"; do
    if [[ $(dpkg-query -W -f '${Status}' "$pkg" 2>/dev/null) != "install ok installed" ]]; then
      missing+=("$pkg")
    fi
  done
  if ((${#missing[@]} == 0)); then
    ok "packages: $*"
    return
  fi
  # On a fresh server, the daily apt job may hold the lock for a while.
  apt-get -q -o DPkg::Lock::Timeout=600 update
  DEBIAN_FRONTEND=noninteractive apt-get -y -q -o DPkg::Lock::Timeout=600 install "${missing[@]}"
  changed "installed ${missing[*]}"
}

# ensure_user NAME
ensure_user() {
  if id "$1" >/dev/null 2>&1; then
    ok "user $1"
  else
    # No password: the account logs in only with an SSH key.
    useradd --create-home --user-group --shell /bin/bash "$1"
    changed "user $1"
  fi
}

# ensure_in_group USER GROUP
ensure_in_group() {
  if in_group "$1" "$2"; then
    ok "$1 in group $2"
  else
    usermod -aG "$2" "$1"
    changed "$1 in group $2"
  fi
}

# ensure_not_in_group USER GROUP
ensure_not_in_group() {
  if in_group "$1" "$2"; then
    gpasswd -d "$1" "$2" >/dev/null
    changed "$1 not in group $2"
  else
    ok "$1 not in group $2"
  fi
}

# ensure_keys USER: authorized_keys holds exactly the user's listed keys
ensure_keys() {
  local user=$1 home
  home=$(getent passwd "$user" | cut -d: -f6)
  ensure_dir "$home/.ssh" 700 "$user:$user"
  printf '%s' "${USER_KEYS[$user]:-}" | write_file "$home/.ssh/authorized_keys" 600 "$user:$user"
}

setup_developers() {
  local user
  for user in "${ADMINS[@]}"; do
    ensure_user "$user"
    ensure_in_group "$user" sudo
    ensure_keys "$user"
  done

  # Developers sudo without a password. They have none: they log in only
  # with SSH keys (local ADR 0001).
  local tmp
  tmp=$(mktemp)
  {
    echo "# Written by kitty-ops server/setup.sh. Developers sudo without a password."
    for user in "${ADMINS[@]}"; do echo "$user ALL=(ALL:ALL) NOPASSWD: ALL"; done
  } >"$tmp"
  visudo -cqf "$tmp" || die "the sudoers file for developers doesn't parse"
  write_file /etc/sudoers.d/90-kitty-developers 440 root:root <"$tmp"
  rm -f "$tmp"
}

# The deploy user that CI logs in as. Docker access, which equals root on
# the server (ADR 0006), and no sudo.
setup_deploy_user() {
  ensure_user "$KITTY_DEPLOY_USER"
  ensure_not_in_group "$KITTY_DEPLOY_USER" sudo
  ensure_in_group "$KITTY_DEPLOY_USER" docker
  ensure_keys "$KITTY_DEPLOY_USER"
}

setup_ssh() {
  # sshd uses the first value it reads for each option, and this file sorts
  # before cloud-init's 50-cloud-init.conf, which turns password login on.
  write_file /etc/ssh/sshd_config.d/00-kitty.conf 644 root:root <<'EOF'
# Written by kitty-ops server/setup.sh. SSH keys only, and no root login.
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
EOF
  if [[ $file_changed == 1 ]]; then
    install -d -m 0755 /run/sshd
    if ! sshd -t; then
      rm -f /etc/ssh/sshd_config.d/00-kitty.conf
      die "sshd rejects the new config, so it was removed again"
    fi
    systemctl try-reload-or-restart ssh.service
  fi
}

# Only port 22 is open (ADR 0006). No compose file publishes a port,
# because Docker's published ports bypass ufw.
setup_firewall() {
  ensure_packages ufw

  local added
  added=$(ufw show added | tail -n +2)
  if [[ $added == "ufw allow 22/tcp" ]]; then
    ok "ufw rules: allow 22/tcp only"
  else
    if [[ $added != "(None)" ]]; then ufw --force reset >/dev/null; fi
    ufw allow 22/tcp >/dev/null
    changed "ufw rules: allow 22/tcp only"
  fi

  local direction policy want
  for direction in incoming outgoing routed; do
    case $direction in
      incoming) policy=DEFAULT_INPUT_POLICY want=DROP ;;
      outgoing) policy=DEFAULT_OUTPUT_POLICY want=ACCEPT ;;
      routed) policy=DEFAULT_FORWARD_POLICY want=DROP ;;
    esac
    if grep -qx "$policy=\"$want\"" /etc/default/ufw; then
      ok "ufw default $direction policy"
    else
      if [[ $want == DROP ]]; then ufw default deny "$direction"; else ufw default allow "$direction"; fi
      changed "ufw default $direction policy"
    fi
  done

  if [[ $(ufw status) == "Status: active"* ]]; then
    ok "ufw active"
  else
    ufw --force enable >/dev/null
    changed "ufw active"
  fi
}

setup_updates() {
  ensure_packages unattended-upgrades
  # This file sorts after 20auto-upgrades and 50unattended-upgrades, so its
  # values win.
  write_file /etc/apt/apt.conf.d/52kitty-unattended-upgrades 644 root:root <<'EOF'
// Written by kitty-ops server/setup.sh.
// Install updates every day, but never reboot. After a reboot the LUKS
// volume stays locked until one of us unlocks it (ADR 0010), so we schedule
// reboots, and with them kernel updates, ourselves.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Automatic-Reboot "false";
// Docker's own repository too, for fixes to Docker and containerd. An
// upgrade restarts Docker, and with it the containers, but doesn't reboot.
// Docker's Release file has no Codename field, so match the archive.
Unattended-Upgrade::Origins-Pattern {
  "origin=Docker,label=Docker CE,archive=${distro_codename}";
};
EOF
  if systemctl is-enabled --quiet apt-daily-upgrade.timer; then
    ok "apt-daily-upgrade.timer enabled"
  else
    systemctl enable --now apt-daily-upgrade.timer apt-daily.timer
    changed "apt-daily-upgrade.timer enabled"
  fi
}

# Logs are kept at most 30 days, for every container. Docker's size-based
# rotation doesn't limit age, so containers log to journald, which deletes
# whole files older than MaxRetentionSec (local ADR 0001).
setup_logs() {
  # journald reads drop-ins in name order and the last value wins. The name
  # sorts after rsyslog's /usr/lib/systemd/journald.conf.d/syslog.conf,
  # which turns ForwardToSyslog on.
  write_file /etc/systemd/journald.conf.d/zz-kitty.conf 644 root:root <<'EOF'
# Written by kitty-ops server/setup.sh. Keep logs at most 30 days.
# journald deletes only whole files, so it starts a new file every day.
# It doesn't forward to rsyslog, whose files logrotate keeps for weeks.
[Journal]
Storage=persistent
MaxRetentionSec=30day
MaxFileSec=1day
ForwardToSyslog=no
EOF
  if [[ $file_changed == 1 ]]; then systemctl restart systemd-journald.service; fi
}

# The primary key fingerprint of the OpenPGP key in a file.
key_fingerprint() {
  local home fingerprint
  home=$(mktemp -d)
  fingerprint=$(GNUPGHOME=$home gpg --show-keys --with-colons "$1" 2>/dev/null |
    awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; exit }')
  rm -rf "$home"
  echo "$fingerprint"
}

# Docker Engine and the Compose plugin from Docker's apt repository.
readonly DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
setup_docker() {
  ensure_packages ca-certificates curl gnupg

  local key=/etc/apt/keyrings/docker.asc tmp
  if [[ -f $key ]]; then
    ok "$key"
  else
    tmp=$(mktemp)
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o "$tmp"
    install -D -m 644 "$tmp" "$key"
    rm -f "$tmp"
    changed "$key"
  fi
  [[ $(key_fingerprint "$key") == "$DOCKER_KEY_FINGERPRINT" ]] ||
    die "$key isn't Docker's apt key: its fingerprint isn't $DOCKER_KEY_FINGERPRINT"

  write_file /etc/apt/sources.list.d/docker.sources 644 root:root <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: noble
Components: stable
Architectures: amd64
Signed-By: $key
EOF

  # Written before the install, so Docker's first start already uses it.
  # The tag makes the container name the journal's SYSLOG_IDENTIFIER.
  write_file /etc/docker/daemon.json 644 root:root <<'EOF'
{
  "log-driver": "journald",
  "log-opts": {
    "tag": "{{.Name}}"
  }
}
EOF
  local daemon_changed=$file_changed

  ensure_packages docker-ce docker-ce-cli containerd.io docker-compose-plugin

  if systemctl is-enabled --quiet docker.service && systemctl is-active --quiet docker.service; then
    if [[ $daemon_changed == 1 ]]; then
      # Containers that exist keep their old log driver until recreated.
      systemctl restart docker.service
      changed "restarted Docker to load daemon.json"
    else
      ok "docker.service enabled and running"
    fi
  else
    systemctl enable --now docker.service
    changed "docker.service enabled and running"
  fi

  # The external network both stacks join (ADR 0006).
  if docker network inspect "$KITTY_DOCKER_NETWORK" >/dev/null 2>&1; then
    ok "Docker network $KITTY_DOCKER_NETWORK"
  else
    docker network create "$KITTY_DOCKER_NETWORK" >/dev/null
    changed "Docker network $KITTY_DOCKER_NETWORK"
  fi
}

# Where the deploys put each service's compose file and secrets
# (local ADR 0001).
setup_project_dirs() {
  local dir
  for dir in "${KITTY_PROJECT_DIRS[@]}"; do
    ensure_dir "$dir" 700 "$KITTY_DEPLOY_USER:$KITTY_DEPLOY_USER"
  done
}

is_immutable() {
  [[ $(lsattr -d "$1" 2>/dev/null | cut -d' ' -f1) == *i* ]]
}

# The LUKS volume itself is made once with kitty-volume create, which asks
# for the passphrase. This installs the tools and guards the mount point.
setup_volume() {
  ensure_packages cryptsetup-bin
  write_file /usr/local/sbin/kitty-volume 755 root:root <"$(dirname "$0")/kitty-volume.sh"

  local mp=$KITTY_MOUNT_POINT
  if mountpoint -q "$mp"; then
    ok "$mp is mounted, so its mount point is left alone"
    return
  fi
  if [[ -d $mp && -n $(ls -A "$mp") ]]; then
    die "$mp isn't mounted, yet it holds files. They are on the root disk, unencrypted. Find out what wrote them before going on"
  fi
  # While the volume is locked, the mount point is an empty folder on the
  # root disk. Immutable, nothing can create files in it, so Postgres can't
  # start a new, unencrypted database there. Mounting over it still works.
  if [[ -d $mp && $(stat -c '%a %U:%G' "$mp") == "755 root:root" ]] && is_immutable "$mp"; then
    ok "$mp/ empty and immutable"
  else
    if [[ -d $mp ]]; then chattr -i "$mp"; fi
    install -d -m 755 -o root -g root "$mp"
    chattr +i "$mp"
    changed "$mp/ empty and immutable"
  fi
}

main() {
  require_root
  [[ $# == 1 ]] || die "usage: $0 USERS_FILE"
  require_supported_os
  read_users "$1"

  ensure_packages sudo openssh-server
  setup_developers
  setup_ssh
  setup_firewall
  setup_updates
  setup_logs
  setup_docker
  setup_deploy_user
  setup_project_dirs
  setup_volume

  echo "Done: $changes changes."
}

main "$@"
