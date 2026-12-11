#!/usr/bin/env bash
# The end-to-end test: in a CachyOS container running systemd, builds the
# package with makepkg, installs it, and backs up a Btrfs filesystem on a
# loop device to a Borg server over SSH (tests/e2e-container.sh has the
# scenarios).
#
#   tests/e2e.sh            needs Docker, and a kernel with Btrfs and loop
#                           devices: the container is privileged
#   KEEP=1 tests/e2e.sh     leave the container running afterwards
#
# Behind a TLS-inspecting proxy (as in some sandboxes), set TEST_PROXY_PORT
# to the local proxy's port and TEST_EXTRA_CA to its CA certificate: the
# image is built on the host's network, and the test itself needs none.
set -Eeuo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly NAME=cachy-borg-e2e IMAGE=cachy-borg-e2e
WORK=$(mktemp -d /tmp/cachy-borg-e2e.XXXXXX)

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

cleanup() {
  local rc=$?
  if [[ ${KEEP:-} == 1 ]]; then
    echo "KEEP=1: the container $NAME is still running (docker exec -it $NAME bash)."
  elif docker inspect "$NAME" >/dev/null 2>&1; then
    # The loop device is the host's: detach it, or it outlives the container.
    docker exec "$NAME" /src/tests/e2e-container.sh --detach >/dev/null 2>&1 || true
    docker rm -f "$NAME" >/dev/null
  fi
  rm -rf "$WORK"
  exit "$rc"
}
trap cleanup EXIT

step "Building the test image (CachyOS, systemd, Borg)"
build_args=()
if [[ -n ${TEST_PROXY_PORT:-} ]]; then
  build_args+=(--network host
    --build-arg "https_proxy=http://127.0.0.1:$TEST_PROXY_PORT"
    --build-arg "http_proxy=http://127.0.0.1:$TEST_PROXY_PORT")
fi
cp "$REPO/tests/Dockerfile" "$WORK/"
if [[ -n ${TEST_EXTRA_CA:-} ]]; then cp "$TEST_EXTRA_CA" "$WORK/extra-ca.crt"; else : >"$WORK/extra-ca.crt"; fi
docker build -q -t "$IMAGE" "${build_args[@]}" "$WORK" >/dev/null

step "Starting the container"
docker rm -f "$NAME" >/dev/null 2>&1 || true
# systemd needs cgroup v2: the host's, or on a hybrid host its unified tree.
if [[ $(stat -fc %T /sys/fs/cgroup) == cgroup2fs ]]; then
  cgroup=(-v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns=host)
else
  cgroup=(-v /sys/fs/cgroup/unified:/sys/fs/cgroup:rw --cgroupns=host)
fi
docker run -d --name "$NAME" --hostname workstation --privileged "${cgroup[@]}" \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp "$IMAGE" >/dev/null
for _ in $(seq 60); do
  state=$(docker exec "$NAME" systemctl is-system-running 2>/dev/null || true)
  [[ $state == running || $state == degraded ]] && break
  sleep 1
done
echo "systemd: $state"

# The working tree, as it is (uncommitted changes included), without .git.
docker exec "$NAME" mkdir -p /src
tar -C "$REPO" --exclude=.git -cf - . | docker exec -i "$NAME" tar -C /src -xf -

docker exec "$NAME" /src/tests/e2e-container.sh
