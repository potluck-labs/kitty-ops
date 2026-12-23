#!/usr/bin/env bash
# Creates, unlocks and mounts the LUKS volume that holds the Postgres data
# (ADR 0010, local ADR 0001). setup.sh installs it as
# /usr/local/sbin/kitty-volume.
#
# Usage: sudo kitty-volume COMMAND
#
#   status               Says whether the volume is unlocked and mounted.
#                        Exits 0 only if it is.
#   unlock               Asks for the passphrase, opens the volume and
#                        mounts it at /srv/kitty-data. Run it after every
#                        reboot, before starting the stacks.
#   create [--yes] SOURCE
#                        Once per server. Makes SOURCE a new LUKS volume,
#                        asks for its new passphrase, then unlocks and mounts
#                        it. SOURCE is an empty block device, or an empty file
#                        on the root disk as the fallback. This erases SOURCE.
#                        It refuses anything that already holds data.
#   attach SOURCE        After a reinstall of the root disk. Uses SOURCE,
#                        which already holds the volume. Then run unlock.
#
# The passphrase lives only in the shared password manager. This script
# never writes it anywhere, and nothing unlocks the volume at boot.
set -euo pipefail

# Keep these in step with server/lib.sh.
readonly MOUNT_POINT=/srv/kitty-data
readonly MAPPER_NAME=kitty-data
readonly MAPPER=/dev/mapper/$MAPPER_NAME
readonly CONFIG=/etc/kitty/volume.conf
# The postgres user in the postgres:*-alpine images.
readonly POSTGRES_UID=70
readonly MIN_PASSPHRASE_LENGTH=20

die() {
  echo "error: $*" >&2
  exit 1
}

usage() { # usage [EXIT_CODE]
  sed -n '/^# Usage/,/^# The passphrase/p' "$0" | sed '$d; s/^# \{0,1\}//'
  exit "${1:-2}"
}

# The volume's block device or file, as written by create or attach.
configured_source() {
  [[ -f $CONFIG ]] || die "this server has no volume yet. See \"Create the LUKS volume\" in docs/runbook.md"
  sed -n 's/^KITTY_VOLUME_SOURCE=//p' "$CONFIG"
}

save_source() {
  local source=$1
  if [[ -b $source ]]; then
    # Device names like /dev/vdb can change between boots. The UUID can't.
    source=/dev/disk/by-uuid/$(cryptsetup luksUUID "$source")
  else
    source=$(realpath "$source")
  fi
  install -d -m 755 "$(dirname "$CONFIG")"
  printf '# Written by kitty-volume. Not a secret.\nKITTY_VOLUME_SOURCE=%s\n' "$source" >"$CONFIG"
  chmod 644 "$CONFIG"
}

mount_volume() {
  mount -o nodev,nosuid "$MAPPER" "$MOUNT_POINT"
}

# The folders on the volume. Postgres 18 keeps its data under
# /var/lib/postgresql/18/docker, and the backend's compose file mounts
# postgres/ at /var/lib/postgresql.
lay_out_volume() {
  chown root:root "$MOUNT_POINT"
  chmod 755 "$MOUNT_POINT"
  install -d -m 700 -o "$POSTGRES_UID" -g "$POSTGRES_UID" "$MOUNT_POINT/postgres"
}

require_mount_point() {
  [[ -d $MOUNT_POINT ]] || die "$MOUNT_POINT doesn't exist. Run server/setup.sh first"
}

cmd_status() {
  if mountpoint -q "$MOUNT_POINT"; then
    echo "The volume is unlocked and mounted at $MOUNT_POINT."
  elif [[ -e $MAPPER ]]; then
    echo "The volume is unlocked but not mounted. Run: sudo kitty-volume unlock"
    return 1
  elif [[ -f $CONFIG ]]; then
    echo "The volume is locked. Run: sudo kitty-volume unlock"
    return 1
  else
    echo "This server has no volume yet."
    return 1
  fi
}

cmd_unlock() {
  require_mount_point
  local source
  source=$(configured_source)
  if mountpoint -q "$MOUNT_POINT"; then
    echo "The volume is already unlocked and mounted at $MOUNT_POINT."
    return
  fi
  if [[ ! -e $MAPPER ]]; then
    cryptsetup open --type luks2 --tries 3 "$source" "$MAPPER_NAME"
  fi
  mount_volume
  lay_out_volume
  echo "The volume is unlocked and mounted at $MOUNT_POINT."
}

read_new_passphrase() {
  local first second
  read -rsp "New passphrase, from the shared password manager: " first
  echo >&2
  read -rsp "The same passphrase again: " second
  echo >&2
  [[ $first == "$second" ]] || die "the two passphrases differ"
  ((${#first} >= MIN_PASSPHRASE_LENGTH)) ||
    die "the passphrase is shorter than $MIN_PASSPHRASE_LENGTH characters. Let the password manager generate it"
  passphrase=$first
}

cmd_create() {
  local yes=0 source answer
  if [[ ${1:-} == --yes ]]; then yes=1; shift; fi
  [[ $# == 1 ]] || usage
  source=$1

  require_mount_point
  [[ ! -f $CONFIG ]] || die "this server already has a volume ($CONFIG). To open it: sudo kitty-volume unlock"
  ! mountpoint -q "$MOUNT_POINT" || die "something is already mounted at $MOUNT_POINT"
  [[ -b $source || -f $source ]] || die "$source is not a block device or a file"
  if cryptsetup isLuks "$source"; then
    die "$source already holds a LUKS volume. To use it: sudo kitty-volume attach $source"
  fi
  if blkid -p "$source" >/dev/null 2>&1; then
    die "$source holds a filesystem or partition table. Not erasing it"
  fi

  if [[ $yes == 0 ]]; then
    read -rp "This erases $source. Type erase to go on: " answer
    [[ $answer == erase ]] || die "stopped, nothing changed"
  fi

  local passphrase
  read_new_passphrase
  printf '%s' "$passphrase" | cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$source"
  printf '%s' "$passphrase" | cryptsetup open --type luks2 --key-file=- "$source" "$MAPPER_NAME"
  unset passphrase

  mkfs.ext4 -q -L kitty-data "$MAPPER"
  save_source "$source"
  mount_volume
  lay_out_volume
  echo "Created the volume and mounted it at $MOUNT_POINT."
}

cmd_attach() {
  [[ $# == 1 ]] || usage
  local source=$1
  [[ ! -f $CONFIG ]] || die "this server already has a volume ($CONFIG)"
  cryptsetup isLuks "$source" || die "$source doesn't hold a LUKS volume"
  save_source "$source"
  echo "Attached $source. Now run: sudo kitty-volume unlock"
}

main() {
  [[ $# -ge 1 ]] || usage
  local command=$1
  shift
  case $command in
    status) cmd_status ;;
    -h | --help | help) usage 0 ;;
    *)
      [[ $EUID == 0 ]] || die "run this as root, with sudo"
      case $command in
        unlock) cmd_unlock ;;
        create) cmd_create "$@" ;;
        attach) cmd_attach "$@" ;;
        *) usage ;;
      esac
      ;;
  esac
}

main "$@"
