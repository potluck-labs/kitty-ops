#!/usr/bin/env bash
# Checks that this server is set up the way setup.sh sets it up.
# Changes nothing. Run it after setup.sh, and again after a reboot.
#
# Usage: sudo ./check.sh USERS_FILE
#
# Prints PASS or FAIL per check, and exits 1 if any check fails.
set -uo pipefail

# shellcheck source=server/lib.sh
. "$(dirname "$0")/lib.sh"

failed=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; failed=1; }
check() { # check DESCRIPTION COMMAND...: passes if the command succeeds
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi
}

keys_match() { # keys_match USER: authorized_keys holds exactly the listed keys
  local home
  home=$(getent passwd "$1" | cut -d: -f6)
  [[ $(cat "$home/.ssh/authorized_keys") == "${USER_KEYS[$1]%$'\n'}" ]]
}
sshd_option() { # sshd_option NAME VALUE: the effective sshd setting
  local config
  config=$(sshd -T 2>/dev/null) && grep -qix "$1 $2" <<<"$config"
}

require_root
[[ $# == 1 ]] || die "usage: $0 USERS_FILE"
read_users "$1"

check "the OS is Ubuntu 24.04 on amd64" require_supported_os

for user in "${ADMINS[@]}"; do
  check "$user exists" id "$user"
  check "$user is in the sudo group" in_group "$user" sudo
  check "$user can sudo without a password" runuser -u "$user" -- sudo -n true
  check "$user's authorized_keys holds exactly the listed keys" keys_match "$user"
done

check "$KITTY_DEPLOY_USER exists" id "$KITTY_DEPLOY_USER"
if id "$KITTY_DEPLOY_USER" >/dev/null 2>&1; then
  if [[ -n ${USER_KEYS[$KITTY_DEPLOY_USER]+set} ]]; then
    check "$KITTY_DEPLOY_USER's authorized_keys holds exactly the listed keys" keys_match "$KITTY_DEPLOY_USER"
  fi
  check "$KITTY_DEPLOY_USER can't sudo" bash -c "! runuser -u $KITTY_DEPLOY_USER -- sudo -n true"
fi

install -d -m 0755 /run/sshd # sshd -T needs it; it's gone after a reboot
check "SSH refuses root login" sshd_option permitrootlogin no
check "SSH refuses password login" sshd_option passwordauthentication no
check "SSH refuses keyboard-interactive login" sshd_option kbdinteractiveauthentication no

ufw_status() { ufw status verbose 2>/dev/null; }
ufw_rules() { # the rules, one per line, with single spaces
  ufw_status | awk '/^--/ { rules = 1; next } rules && NF { $1 = $1; print }'
}
check "ufw is active" grep -qx 'Status: active' <(ufw_status)
check "ufw denies incoming traffic by default" grep -q '^Default: deny (incoming)' <(ufw_status)
check "ufw allows only port 22" test "$(ufw_rules)" == $'22/tcp ALLOW IN Anywhere\n22/tcp (v6) ALLOW IN Anywhere (v6)'

apt_setting() { # apt_setting NAME VALUE: the effective apt setting
  local config
  config=$(apt-config dump) && grep -qx "$1 \"$2\";" <<<"$config"
}
check "unattended-upgrades is installed" dpkg-query -W unattended-upgrades
check "unattended-upgrades runs daily" apt_setting APT::Periodic::Unattended-Upgrade 1
check "package lists update daily" apt_setting APT::Periodic::Update-Package-Lists 1
check "the upgrade timer is on" systemctl is-enabled apt-daily-upgrade.timer
check "automatic reboots are off" apt_setting Unattended-Upgrade::Automatic-Reboot false

check "Docker's packages are also updated automatically" grep -q 'origin=Docker' <(apt-config dump Unattended-Upgrade::Origins-Pattern)

check "Docker is installed" dpkg-query -W docker-ce docker-ce-cli containerd.io docker-compose-plugin
check "Docker starts at boot" systemctl is-enabled docker.service
check "Docker is running" systemctl is-active docker.service
check "Docker Compose works" docker compose version
check "containers log to journald" test "$(docker info --format '{{.LoggingDriver}}' 2>/dev/null)" == journald

journald_setting() { # journald_setting NAME VALUE: the effective journald setting
  local config
  config=$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null) || return 1
  [[ $(awk -F= -v key="$1" '$1 == key { value = $2 } END { print value }' <<<"$config") == "$2" ]]
}
check "journald keeps logs at most 30 days" journald_setting MaxRetentionSec 30day
check "journald starts a new file every day, so whole files expire" journald_setting MaxFileSec 1day
check "journald keeps logs on disk" journald_setting Storage persistent
check "journald doesn't copy logs to syslog, which keeps them longer" journald_setting ForwardToSyslog no

check "the $KITTY_DOCKER_NETWORK network exists" docker network inspect "$KITTY_DOCKER_NETWORK"
check "$KITTY_DEPLOY_USER is in the docker group" in_group "$KITTY_DEPLOY_USER" docker
check "$KITTY_DEPLOY_USER can use Docker" runuser -u "$KITTY_DEPLOY_USER" -- docker info

for dir in "${KITTY_PROJECT_DIRS[@]}"; do
  check "$dir belongs to $KITTY_DEPLOY_USER, mode 700" test "$(stat -c '%U:%G %a' "$dir" 2>/dev/null)" == "$KITTY_DEPLOY_USER:$KITTY_DEPLOY_USER 700"
done

check "cryptsetup is installed" command -v cryptsetup
check "kitty-volume is installed and up to date" cmp "$(dirname "$0")/kitty-volume.sh" /usr/local/sbin/kitty-volume
check "nothing unlocks the volume at boot (crypttab)" bash -c "! grep -qs kitty-data /etc/crypttab"
check "nothing mounts the volume at boot (fstab)" bash -c "! grep -qs '$KITTY_MOUNT_POINT' /etc/fstab"

attributes() { lsattr -d "$1" 2>/dev/null | cut -d' ' -f1; }
if mountpoint -q "$KITTY_MOUNT_POINT"; then
  echo "INFO  the volume is unlocked and mounted at $KITTY_MOUNT_POINT"
  check "$KITTY_MOUNT_POINT is the LUKS volume" grep -q 'type: *LUKS2' <(cryptsetup status kitty-data)
  check "$KITTY_MOUNT_POINT/postgres belongs to Postgres (uid 70), mode 700" \
    test "$(stat -c '%u:%g %a' "$KITTY_MOUNT_POINT/postgres" 2>/dev/null)" == "70:70 700"
else
  echo "INFO  the volume is locked, or not created yet"
  check "$KITTY_MOUNT_POINT is an empty folder" test -d "$KITTY_MOUNT_POINT" -a -z "$(ls -A "$KITTY_MOUNT_POINT" 2>/dev/null)"
  check "$KITTY_MOUNT_POINT is immutable, so nothing can write to the root disk there" grep -q i <(attributes "$KITTY_MOUNT_POINT")
fi

if [[ $failed == 0 ]]; then echo "All checks passed."; else echo "Some checks FAILED."; fi
exit "$failed"
