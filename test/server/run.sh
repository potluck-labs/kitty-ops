#!/usr/bin/env bash
# Tests server/setup.sh and kitty-volume in a throwaway Ubuntu 24.04
# container that runs systemd. The container is privileged, because the
# script runs Docker, ufw and LUKS inside it.
#
# Usage: test/server/run.sh
#   KEEP=1 test/server/run.sh   keeps the container afterwards for a look.
#
# What a container can't show (real reboot, a firewall seen from the
# internet, a real block device) is left to the rehearsal on a throwaway
# server. See docs/runbook.md.
set -euo pipefail

# Git Bash would turn /var/lib/docker into a Windows path.
export MSYS_NO_PATHCONV=1

cd "$(dirname "$0")/../.."

image=kitty-ops-server-test
name=kitty-ops-server-test-$$

cleanup() {
  if [[ ${KEEP:-} == 1 ]]; then
    echo "Kept the container: docker exec -it $name bash"
  else
    docker rm -f -v "$name" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

docker build -q -t "$image" test/server >/dev/null

# /srv and the Docker data dirs are volumes, so they sit on ext4 like a real
# root disk, not on the container's overlay filesystem.
docker run -d --name "$name" --privileged \
  --tmpfs /run --tmpfs /run/lock \
  -v /srv -v /var/lib/docker -v /var/lib/containerd \
  "$image" >/dev/null

docker exec "$name" systemctl is-system-running --wait >/dev/null || true

# The test pulls these images inside the server. Pull them on the host,
# where Docker caches them, and load them in, so a run downloads nothing.
test_images=(busybox:1.37 postgres:18-alpine)
for image_name in "${test_images[@]}"; do
  docker image inspect "$image_name" >/dev/null 2>&1 || docker pull -q "$image_name" >/dev/null
done
docker save "${test_images[@]}" | docker exec -i "$name" docker load -q >/dev/null

docker exec "$name" mkdir -p /opt/kitty-ops
docker cp server "$name":/opt/kitty-ops/server
docker cp test/server/inside.sh "$name":/opt/kitty-ops/inside.sh
# A Windows checkout loses the executable bit.
docker exec "$name" sh -c 'chmod +x /opt/kitty-ops/server/*.sh'

status=0
docker exec "$name" bash /opt/kitty-ops/inside.sh || status=1

# Only port 22 answers from outside the server. This is a second
# container on the default bridge network.
ip=$(docker inspect -f '{{.NetworkSettings.IPAddress}}' "$name")
docker exec -d "$name" nc -lk 8080
if docker run --rm busybox:1.37 nc -z -w 3 "$ip" 22; then
  echo "PASS: port 22 is open from another host"
else
  echo "FAIL: port 22 is not open from another host"
  status=1
fi
if docker run --rm busybox:1.37 nc -z -w 3 "$ip" 8080; then
  echo "FAIL: port 8080 is open from another host"
  status=1
else
  echo "PASS: port 8080 is closed from another host"
fi

if [[ $status == 0 ]]; then echo "All server tests passed."; else echo "Server tests FAILED."; fi
exit "$status"
