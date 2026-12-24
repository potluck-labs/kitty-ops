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

# run_phase PHASE: runs that phase of checks.sh inside the test container.
run_phase() { docker exec "$name" bash /kitty-ops/tests/server/checks.sh "$@"; }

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
  run_phase teardown >/dev/null 2>&1 || true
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

run_phase wait-for-boot
run_phase prepare
run_phase first-run
run_phase second-run-changes-nothing
run_phase never-formats-a-disk-with-data
run_phase ssh-is-keys-only
run_phase firewall-allows-only-ssh
run_phase no-automatic-reboots
run_phase volume-is-luks-without-a-key-on-disk
run_phase users-and-network
run_phase dumps-dir-on-volume
run_phase setup-repairs-dumps-dir
run_phase jobs-are-scheduled
run_phase backup-stand-ins
run_phase hourly-backup-lands
run_phase failed-dump-saves-nothing
run_phase deploy-dumps-pruned
run_phase retention-policy
run_phase restore-test-passes
run_phase restore-test-catches-a-bad-restore
run_phase alive-pings-while-healthy
run_phase alive-stops-when-a-service-stops
run_phase container-logs-go-to-journald
run_phase power-off
docker restart "$name" >/dev/null
run_phase wait-for-boot
run_phase stays-locked-after-boot
run_phase dumps-fail-while-locked
run_phase jobs-fail-while-locked
run_phase runbook-unlock
run_phase services-come-back
run_phase jobs-come-back
echo "All server setup checks passed."
