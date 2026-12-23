# shellcheck shell=bash disable=SC2034 # the constants are used by the scripts that source this
# Shared by setup.sh and check.sh. Source it, don't run it.

readonly KITTY_DEPLOY_USER=deploy
readonly KITTY_DOCKER_NETWORK=kitty
readonly KITTY_MOUNT_POINT=/srv/kitty-data
readonly KITTY_PROJECT_DIRS=(/srv/backend /srv/bot)

die() {
  echo "error: $*" >&2
  exit 1
}

# in_group USER GROUP
in_group() {
  local groups
  groups=$(id -nG "$1" 2>/dev/null) || return 1
  [[ " $groups " == *" $2 "* ]]
}

require_root() {
  [[ $EUID == 0 ]] || die "run this as root, with sudo"
}

# The script is tested only on Ubuntu 24.04 on x86_64 (local ADR 0001).
require_supported_os() {
  local id version arch
  # shellcheck source=/dev/null
  read -r id version < <(. /etc/os-release && echo "$ID $VERSION_ID")
  arch=$(dpkg --print-architecture)
  [[ $id == ubuntu && $version == 24.04 && $arch == amd64 ]] ||
    die "this script supports only Ubuntu 24.04 on amd64, not $id $version on $arch"
}

# read_users FILE
# The users file has one line per SSH key: "<name> <public key>". A name
# may appear on several lines. The name "deploy" is the CI deploy user.
# Every other name is a developer with sudo. Blank lines and lines that
# start with # are skipped.
# Sets ADMINS (developer names, in file order) and USER_KEYS[name] (that
# user's keys, one per line).
read_users() {
  local file=$1 line name key lineno=0
  ADMINS=()
  declare -gA USER_KEYS=()
  [[ -r $file ]] || die "can't read the users file: $file"
  while IFS= read -r line || [[ -n $line ]]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
    read -r name key <<<"$line"
    [[ $name =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "$file:$lineno: not a user name: $name"
    [[ $name != root ]] || die "$file:$lineno: root can't log in over SSH, so it can't be listed"
    ssh-keygen -l -f - <<<"$key" >/dev/null 2>&1 || die "$file:$lineno: not an SSH public key"
    if [[ $name != "$KITTY_DEPLOY_USER" && -z ${USER_KEYS[$name]+set} ]]; then
      ADMINS+=("$name")
    fi
    USER_KEYS[$name]+="$key"$'\n'
  done <"$file"
  ((${#ADMINS[@]} > 0)) || die "$file lists no developer, so nobody could log in after setup"
}
