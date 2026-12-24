#!/usr/bin/env bash
# Builds the Kitty server on a fresh Ubuntu 24.04 VPS. Safe to run again:
# a second run changes nothing. See docs/runbook.md.
#
#   sudo ./setup.sh setup.conf
#
# setup.conf lists the admins' and the deploy user's SSH public keys and
# the LUKS volume. See setup.conf.example. It holds no secret.
set -euo pipefail

readonly SSHD_DROP_IN=/etc/ssh/sshd_config.d/00-kitty.conf
readonly SUDOERS_FILE=/etc/sudoers.d/kitty-admins
readonly VOLUME_NAME=kitty-data
readonly MOUNT_POINT=/srv/kitty-data
readonly DUMPS_DIR=$MOUNT_POINT/dumps
readonly BACKUP_DIR=$MOUNT_POINT/backup
# restic 0.17 or later: the backup streams each dump with
# --stdin-from-command. Update the version and both checksums together,
# from the release's SHA256SUMS.
readonly RESTIC_VERSION=0.20.0
readonly RESTIC=/usr/local/bin/restic
declare -rA RESTIC_SHA256=(
  [amd64]=0ccd9fa7885074a24603b051e01bf9bd8b5e45d6a1791e9d9887e9e9372107f7
  [arm64]=1188daded239bccb5952a01d2ad33e77a0d3dc34f9d9fc1e7fdda618d44938ef
)
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
readonly SCRIPT_DIR

changes=0

say() { printf '%s\n' "$*"; }
die() {
  printf 'setup.sh: %s\n' "$*" >&2
  exit 1
}
changed() {
  changes=$((changes + 1))
  say "changed: $*"
}

# rewrote_file PATH MODE OWNER:GROUP < CONTENT
# Makes the file hold CONTENT with that mode and owner, and succeeds only
# if it had to write it, so the caller can reload what reads the file:
#   if rewrote_file ...; then systemctl reload ...; fi
# Bash ignores set -e inside a function called as a condition, so each
# step that can fail stops the script itself.
rewrote_file() {
  local path=$1 mode=$2 owner=$3 tmp
  tmp=$(mktemp) || die "cannot make a temporary file"
  cat >"$tmp" || die "cannot buffer the content for $path"
  if [[ -f $path ]] && cmp -s "$tmp" "$path" &&
    [[ $(stat -c '%a %U:%G' "$path") == "$mode $owner" ]]; then
    rm -f "$tmp"
    return 1
  fi
  install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$path" ||
    die "cannot write $path"
  rm -f "$tmp"
  changed "wrote $path"
}

# write_file PATH MODE OWNER:GROUP < CONTENT
# Like rewrote_file, for a file that nothing needs to reload.
write_file() { rewrote_file "$@" || return 0; }

# install_script NAME: installs server/NAME as /usr/local/sbin/NAME, with
# the volume's mapping name, its mount point, and the restic path filled
# in, so this script is the one place that sets them.
install_script() {
  local script
  script=$(sed -e "s|@VOLUME_NAME@|$VOLUME_NAME|g" -e "s|@MOUNT_POINT@|$MOUNT_POINT|g" \
    -e "s|@RESTIC@|$RESTIC|g" "$SCRIPT_DIR/$1") || die "cannot read $SCRIPT_DIR/$1"
  write_file "/usr/local/sbin/$1" 755 root:root <<<"$script"
}

# Set it after changing a file that systemd reads, such as a unit drop-in
# or /etc/fstab, then call reload_systemd before relying on the change.
systemd_reload_needed=0
reload_systemd() {
  ((systemd_reload_needed)) || return 0
  systemctl daemon-reload
  systemd_reload_needed=0
}

# --- Config -----------------------------------------------------------

declare -A admin_keys=()
admins=()
deploy_keys=""
volume_path=""
volume_size=""

read_config() {
  local file=$1 kind user rest line_no=0
  [[ -r $file ]] || die "cannot read config file $file"
  while read -r kind rest || [[ -n $kind ]]; do
    line_no=$((line_no + 1))
    case $kind in
      '' | '#'*) continue ;;
      admin)
        read -r user rest <<<"$rest"
        [[ $user =~ ^[a-z][a-z0-9-]{0,30}$ && $user != deploy ]] ||
          die "$file:$line_no: bad admin user name '$user'"
        check_key "$file:$line_no" "$rest"
        [[ -v admin_keys[$user] ]] || admins+=("$user")
        admin_keys[$user]+="$rest"$'\n'
        ;;
      deploy)
        check_key "$file:$line_no" "$rest"
        deploy_keys+="$rest"$'\n'
        ;;
      volume)
        read -r volume_path volume_size <<<"$rest"
        [[ $volume_path == /* ]] || die "$file:$line_no: volume needs an absolute path"
        ;;
      *) die "$file:$line_no: unknown line '$kind'" ;;
    esac
  done <"$file"
  ((${#admins[@]} > 0)) || die "$file: no admin line. Without one, nobody could log in."
  [[ -n $deploy_keys ]] || die "$file: no deploy line"
  [[ -n $volume_path ]] || die "$file: no volume line"
}

check_key() {
  local where=$1 key=$2
  [[ $key =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp[0-9]+|sk-[a-z0-9@.-]+)\ [A-Za-z0-9+/=]+ ]] ||
    die "$where: not an SSH public key"
}

# --- Packages ---------------------------------------------------------

ensure_packages() {
  local missing=() pkg
  for pkg in "$@"; do
    [[ $(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null) == 'install ok installed' ]] ||
      missing+=("$pkg")
  done
  ((${#missing[@]} > 0)) || return 0
  apt-get update -q </dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    "${missing[@]}" </dev/null
  changed "installed ${missing[*]}"
}

# --- Admins and SSH ---------------------------------------------------

in_group() { [[ " $(id -nG "$1") " == *" $2 "* ]]; }

# ensure_user NAME [GROUP]
ensure_user() {
  local user=$1 group=${2:-}
  if ! id "$user" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$user"
    changed "created user $user"
  fi
  if [[ -n $group ]] && ! in_group "$user" "$group"; then
    usermod -aG "$group" "$user"
    changed "added $user to group $group"
  fi
}

# set_authorized_keys NAME KEYS: the file holds exactly KEYS.
set_authorized_keys() {
  local user=$1 keys=$2 home
  home=$(getent passwd "$user" | cut -d: -f6)
  if [[ ! -d $home/.ssh ]]; then
    install -d -m 700 -o "$user" -g "$user" "$home/.ssh"
    changed "created $home/.ssh"
  fi
  write_file "$home/.ssh/authorized_keys" 600 "$user:$user" <<<"${keys%$'\n'}"
}

setup_admins() {
  local user sudoers=""
  for user in "${admins[@]}"; do
    ensure_user "$user" sudo
    set_authorized_keys "$user" "${admin_keys[$user]}"
    # Admins sudo without a password. They have none to type, since SSH
    # keys are the only way in, and the deploy user's Docker access
    # already equals root, so a sudo password would not guard root.
    sudoers+="$user ALL=(ALL:ALL) NOPASSWD: ALL"$'\n'
  done
  local tmp
  tmp=$(mktemp)
  printf '# Managed by kitty-ops server/setup.sh\n%s' "$sudoers" >"$tmp"
  visudo -cqf "$tmp" || die "generated sudoers file is invalid"
  write_file "$SUDOERS_FILE" 440 root:root <"$tmp"
  rm -f "$tmp"
}

setup_ssh() {
  # sshd keeps the first value it reads for each option, and the drop-ins
  # come before the main file, so 00- beats cloud-init's 50- drop-in.
  if rewrote_file "$SSHD_DROP_IN" 644 root:root <<'EOF'; then
# Managed by kitty-ops server/setup.sh
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
EOF
    # sshd -t fails without its runtime directory, which systemd creates
    # only once ssh.service has run since boot.
    install -d -m 755 /run/sshd
    sshd -t || die "sshd rejects its config. Fix it before you log out."
    # Ubuntu 24.04 starts sshd from ssh.socket, so ssh.service may not be
    # running yet. If it isn't, the next login reads the new config.
    if systemctl is-active --quiet ssh.service; then
      systemctl reload ssh.service
    fi
  fi
}

# --- Firewall and updates ---------------------------------------------

# Docker-published ports bypass ufw, so no Compose file may publish one
# (ADR 0006). ufw guards the host itself.
setup_firewall() {
  local status rules
  status=$(ufw status verbose)
  rules=$(sed -e '1,/^--/d' -e 's/ *$//' <<<"$status" | tr -s ' ')
  if grep -qx 'Status: active' <<<"$status" &&
    grep -q '^Default: deny (incoming), allow (outgoing)' <<<"$status" &&
    [[ $rules == '22/tcp ALLOW IN Anywhere
22/tcp (v6) ALLOW IN Anywhere (v6)' ]]; then
    return
  fi
  ufw --force reset >/dev/null
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw allow 22/tcp >/dev/null
  ufw --force enable >/dev/null
  changed "set ufw to allow only port 22 in"
}

setup_unattended_upgrades() {
  # Sorts after Ubuntu's 20auto-upgrades and 50unattended-upgrades, so
  # these values win.
  write_file /etc/apt/apt.conf.d/52kitty-unattended-upgrades 644 root:root <<'EOF'
// Managed by kitty-ops server/setup.sh
// Install updates every day but never reboot. A reboot locks the LUKS
// volume and stops Kitty until one of us unlocks it (ADR 0010), so we
// schedule kernel updates ourselves.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Automatic-Reboot "false";
EOF
  if ! systemctl is-enabled --quiet unattended-upgrades.service; then
    systemctl enable --quiet unattended-upgrades.service
    changed "enabled unattended-upgrades"
  fi
}

# --- LUKS volume (ADR 0010) -------------------------------------------

# rewrote_line FILE KEY LINE
# Makes LINE the only line in FILE whose first field is KEY, and succeeds
# only if it had to rewrite FILE, as rewrote_file does.
rewrote_line() {
  local file=$1 key=$2 line=$3
  if [[ -f $file ]] && grep -qxF "$line" "$file" &&
    [[ $(awk -v k="$key" '$1 == k' "$file" | wc -l) == 1 ]]; then
    return 1
  fi
  local tmp status=0
  tmp=$(mktemp) || die "cannot make a temporary file"
  if [[ -f $file ]]; then
    awk -v k="$key" '$1 != k' "$file" >"$tmp" || die "cannot read $file"
  fi
  printf '%s\n' "$line" >>"$tmp"
  rewrote_file "$file" 644 root:root <"$tmp" || status=$?
  rm -f "$tmp"
  return "$status"
}

setup_volume() {
  local dev=$volume_path source signatures
  if [[ ! -e $dev ]]; then
    [[ -n $volume_size ]] || die "volume $dev does not exist"
    # The fallback: a LUKS container file on the root disk.
    fallocate -l "$volume_size" "$dev"
    chmod 600 "$dev"
    changed "created the container file $dev ($volume_size)"
  fi

  if ! cryptsetup isLuks "$dev"; then
    signatures=$(wipefs --no-act --noheadings "$dev")
    [[ -z $signatures ]] ||
      die "$dev is not LUKS but holds data, so this script won't format it: $signatures"
    say "Formatting $dev as the LUKS volume. Use a new passphrase from the"
    say "shared password manager. cryptsetup asks for it twice, then once"
    say "more to unlock the volume."
    cryptsetup luksFormat --type luks2 --batch-mode --verify-passphrase "$dev"
    cryptsetup open "$dev" "$VOLUME_NAME"
    mkfs.ext4 -q -L "$VOLUME_NAME" "/dev/mapper/$VOLUME_NAME"
    changed "formatted $dev as LUKS with an ext4 filesystem"
  fi

  if [[ -f $dev ]]; then
    source=$dev
  else
    source=UUID=$(cryptsetup luksUUID "$dev")
  fi
  # "none": no key file, so cryptsetup asks for the passphrase. "noauto":
  # nothing unlocks or mounts the volume at boot. One of us does, by hand.
  rewrote_line /etc/crypttab "$VOLUME_NAME" \
    "$VOLUME_NAME $source none luks,noauto" && systemd_reload_needed=1
  rewrote_line /etc/fstab "/dev/mapper/$VOLUME_NAME" \
    "/dev/mapper/$VOLUME_NAME $MOUNT_POINT ext4 noauto,nodev,nosuid 0 0" &&
    systemd_reload_needed=1
  reload_systemd

  if [[ ! -d $MOUNT_POINT ]]; then
    mkdir -p "$MOUNT_POINT"
    changed "created $MOUNT_POINT"
  fi
  # While the volume is not mounted, nothing can write to the mount
  # point, so no job falls back to the unencrypted root disk.
  if ! mountpoint -q "$MOUNT_POINT" &&
    [[ $(lsattr -d "$MOUNT_POINT" | cut -d' ' -f1) != *i* ]]; then
    chattr +i "$MOUNT_POINT"
    changed "made the empty $MOUNT_POINT immutable"
  fi

  install_script kitty-unlock

  if [[ ! -b /dev/mapper/$VOLUME_NAME ]]; then
    die "the LUKS volume is locked. Unlock it as docs/runbook.md says, then run this script again."
  fi
  if ! mountpoint -q "$MOUNT_POINT"; then
    mount "$MOUNT_POINT"
    changed "mounted the volume at $MOUNT_POINT"
  fi
}

# --- Logs, Docker, deploy user ----------------------------------------

setup_journald() {
  # Docker's size-based log rotation sets no age limit, so every container
  # logs to the journal instead (daemon.json below), and the journal
  # drops what is older than 30 days. journald deletes a journal file once
  # its newest entry is older than MaxRetentionSec, and starts a new file
  # each MaxFileSec, so an entry lives at most 27 days + 1 day, plus up to
  # a day until the next rotation runs that cleanup: 29 days, a day under
  # the cap.
  if rewrote_file /etc/systemd/journald.conf.d/kitty.conf 644 root:root <<'EOF'; then
# Managed by kitty-ops server/setup.sh
[Journal]
Storage=persistent
MaxRetentionSec=27day
MaxFileSec=1day
EOF
    systemctl restart systemd-journald.service
  fi
}

setup_docker() {
  local unit drop_in
  # Docker runs Postgres, whose data lives on the LUKS volume, so Docker
  # starts only once one of us has unlocked and mounted it (local ADR
  # 0001). Until then no Kitty container runs, after a reboot too.
  drop_in="# Managed by kitty-ops server/setup.sh. See local ADR 0001.
[Unit]
ConditionPathIsMountPoint=$MOUNT_POINT"
  for unit in docker.service docker.socket; do
    rewrote_file "/etc/systemd/system/$unit.d/kitty-volume.conf" 644 root:root \
      <<<"$drop_in" && systemd_reload_needed=1
  done
  reload_systemd

  # No Compose file sets its own logging driver, so this applies to every
  # container.
  if rewrote_file /etc/docker/daemon.json 644 root:root <<'EOF'; then
{
  "log-driver": "journald"
}
EOF
    if systemctl is-active --quiet docker.service; then
      systemctl restart docker.service
    fi
  fi

  ensure_packages docker.io docker-compose-v2
  if ! systemctl is-active --quiet docker.service; then
    systemctl start docker.service
    changed "started Docker"
  fi
}

setup_deploy_user() {
  # CI logs in as deploy to run docker compose. Docker access equals root
  # on this server (ADR 0006), but deploy gets no sudo.
  ensure_user deploy docker
  if in_group deploy sudo; then
    gpasswd -d deploy sudo >/dev/null
    changed "removed deploy from group sudo"
  fi
  set_authorized_keys deploy "$deploy_keys"
}

# ensure_volume_dir PATH MODE OWNER:GROUP
# Makes PATH a directory on the mounted volume with that mode and owner.
ensure_volume_dir() {
  local dir=$1 mode=$2 owner=$3
  # setup_volume has mounted the volume or stopped the script, but check
  # again: this directory must never land on the root disk.
  mountpoint -q "$MOUNT_POINT" || die "$MOUNT_POINT is not mounted"
  # A symlink could point off the volume, and chown would follow it.
  [[ ! -L $dir ]] ||
    die "$dir is a symlink, which could point off the volume. Remove it, then run this script again."
  if [[ ! -d $dir ]]; then
    install -d -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$dir"
    changed "created $dir"
  elif [[ $(stat -c '%a %U:%G' "$dir") != "$mode $owner" ]]; then
    chown "$owner" "$dir"
    chmod "$mode" "$dir"
    changed "set $dir to mode $mode, owned by $owner"
  fi
}

setup_dumps_dir() {
  # The backend deploy's pg_dump before it migrates goes here and nowhere
  # else, so no copy of the database lands on the unencrypted root disk
  # (ADR 0010).
  ensure_volume_dir "$DUMPS_DIR" 700 deploy:deploy
}

setup_network() {
  # The backend and bot stacks meet on this network (ADR 0006).
  if ! docker network inspect kitty >/dev/null 2>&1; then
    docker network create kitty >/dev/null
    changed "created the Docker network kitty"
  fi
}

# --- Backups, restore test, Healthchecks.io pings ---------------------

setup_restic() {
  # Ubuntu 24.04's restic is 0.16, too old for --stdin-from-command.
  if [[ $("$RESTIC" version 2>/dev/null) == "restic $RESTIC_VERSION "* ]]; then
    return
  fi
  local arch tmp
  arch=$(dpkg --print-architecture)
  [[ -v RESTIC_SHA256[$arch] ]] || die "no restic checksum for the architecture $arch"
  # The download is the restic program, which holds no data.
  tmp=$(mktemp -d) || die "cannot make a temporary directory"
  curl -fsSL -o "$tmp/restic.bz2" \
    "https://github.com/restic/restic/releases/download/v$RESTIC_VERSION/restic_${RESTIC_VERSION}_linux_$arch.bz2" ||
    die "cannot download restic $RESTIC_VERSION"
  sha256sum --check --strict --quiet <<<"${RESTIC_SHA256[$arch]}  $tmp/restic.bz2" ||
    die "the restic download does not match its checksum"
  bunzip2 "$tmp/restic.bz2"
  install -m 755 "$tmp/restic" "$RESTIC"
  rm -rf "$tmp"
  changed "installed restic $RESTIC_VERSION"
}

# The jobs may write only to the volume, so systemd itself stops any dump
# or temporary copy from landing on the root disk (local ADR 0002).
readonly JOB_SANDBOX="ProtectSystem=strict
ReadWritePaths=$MOUNT_POINT"

# install_unit NAME < CONTENT: writes a systemd unit of kitty-ops.
install_unit() {
  rewrote_file "/etc/systemd/system/$1" 644 root:root && systemd_reload_needed=1
  return 0
}

setup_jobs() {
  setup_restic
  # The jobs' settings, secrets, restic cache, and temporary files.
  ensure_volume_dir "$BACKUP_DIR" 700 root:root
  install_script kitty-jobs

  # Each service pings Healthchecks.io as its last step, so a failed step
  # sends no ping, and the missing ping is the alert. Old deploy dumps go
  # first, so they go even while the backups fail.
  install_unit kitty-backup.service <<EOF
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Delete old deploy dumps, back up the Kitty database to restic, then ping Healthchecks.io

[Service]
Type=oneshot
ExecStartPre=/usr/local/sbin/kitty-jobs prune-dumps
ExecStart=/usr/local/sbin/kitty-jobs backup
ExecStart=/usr/local/sbin/kitty-jobs ping backup
TimeoutStartSec=45min
$JOB_SANDBOX
EOF
  install_unit kitty-backup.timer <<'EOF'
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Back up the Kitty database every hour

[Timer]
OnCalendar=hourly

[Install]
WantedBy=timers.target
EOF
  install_unit kitty-restore-test.service <<EOF
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Restore the latest Kitty backup into a throwaway Postgres and check it
# A fresh backup first, so the live row counts can match the restored ones.
Requires=kitty-backup.service
After=kitty-backup.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/kitty-jobs restore-test
ExecStart=/usr/local/sbin/kitty-jobs ping restore-test
TimeoutStartSec=2h
$JOB_SANDBOX
EOF
  install_unit kitty-restore-test.timer <<'EOF'
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Test the Kitty backup restore every week

[Timer]
OnCalendar=Sun 03:30

[Install]
WantedBy=timers.target
EOF
  install_unit kitty-alive.service <<EOF
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Ping Healthchecks.io if the Kitty backend and bot are healthy

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/kitty-jobs alive
ExecStart=/usr/local/sbin/kitty-jobs ping alive
TimeoutStartSec=50s
$JOB_SANDBOX
EOF
  install_unit kitty-alive.timer <<'EOF'
# Managed by kitty-ops server/setup.sh
[Unit]
Description=Check the Kitty backend and bot every minute

[Timer]
OnCalendar=minutely
AccuracySec=1s

[Install]
WantedBy=timers.target
EOF
  reload_systemd

  local timer
  for timer in kitty-backup.timer kitty-restore-test.timer kitty-alive.timer; do
    if ! systemctl is-enabled --quiet "$timer"; then
      systemctl enable --quiet "$timer"
      changed "enabled $timer"
    fi
    if ! systemctl is-active --quiet "$timer"; then
      systemctl start "$timer"
      changed "started $timer"
    fi
  done
}

main() {
  [[ $(id -u) == 0 ]] || die "run as root: sudo $0 $*"
  [[ $# == 1 ]] || die "usage: sudo $0 setup.conf"
  read_config "$1"

  ensure_packages ufw unattended-upgrades cryptsetup curl bzip2
  setup_admins
  setup_ssh
  setup_firewall
  setup_unattended_upgrades
  setup_journald
  setup_volume
  setup_docker
  setup_deploy_user
  setup_dumps_dir
  setup_network
  setup_jobs

  if ((changes == 0)); then
    say "No changes."
  else
    say "Made $changes changes."
  fi
}

main "$@"
