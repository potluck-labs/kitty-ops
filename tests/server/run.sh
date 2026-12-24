#!/usr/bin/env bash
# Runs server/setup.sh for real in a systemd Ubuntu 24.04 container:
# two runs, a simulated reboot, and the runbook's unlock steps.
# Needs Docker with privileged containers, loop devices, and dm-crypt.
#
#   tests/server/run.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
export MSYS_NO_PATHCONV=1 # keep Git Bash on Windows from rewriting paths
repo=$(pwd -W 2>/dev/null || pwd)
image=kitty-ops-setup-test
name=kitty-ops-setup-test-$$

in_box() { docker exec "$name" bash /kitty-ops/tests/server/checks.sh "$@"; }

cleanup() {
  status=$?
  if [[ $status -ne 0 ]]; then
    echo "--- last setup.sh output ---"
    docker exec "$name" sh -c 'tail -n 15 /tmp/run-*.log' 2>/dev/null || true
    if [[ -n ${KEEP_ON_FAILURE:-} ]]; then
      echo "Kept the container for debugging: docker exec -it $name bash"
      exit "$status"
    fi
  fi
  # The LUKS mapping and its loop device live in the host kernel, so
  # close them before the container goes.
  in_box teardown >/dev/null 2>&1 || true
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$name-docker" "$name-containerd" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

docker build -q -t "$image" tests/server >/dev/null
docker run -d --name "$name" --hostname kitty-test \
  --privileged --cgroupns=private \
  --tmpfs /run --tmpfs /run/lock \
  -v "$name-docker:/var/lib/docker" \
  -v "$name-containerd:/var/lib/containerd" \
  -v "$repo:/kitty-ops:ro" \
  "$image" >/dev/null

in_box wait-for-boot
in_box prepare
in_box first-run
in_box second-run-changes-nothing
in_box never-formats-a-disk-with-data
in_box ssh-is-keys-only
in_box firewall-allows-only-ssh
in_box no-automatic-reboots
in_box volume-is-luks-without-a-key-on-disk
in_box users-and-network
in_box container-logs-go-to-journald
in_box power-off
docker restart "$name" >/dev/null
in_box wait-for-boot
in_box stays-locked-after-boot
in_box runbook-unlock
in_box services-come-back
echo "All server setup checks passed."
