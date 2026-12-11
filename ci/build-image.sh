#!/usr/bin/env bash
# Builds tests/Dockerfile as the image NAME: CachyOS with systemd, Borg and
# makepkg's needs. The end-to-end test runs in it, and a release builds and
# checks its package in it.
#
#   ci/build-image.sh NAME
#
# Behind a TLS-inspecting proxy (as in some sandboxes), set TEST_PROXY_PORT
# to the local proxy's port and TEST_EXTRA_CA to its CA certificate: the
# image is built on the host's network, and what runs in it needs none.
set -Eeuo pipefail

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
(($# == 1)) || { echo "usage: ci/build-image.sh NAME" >&2; exit 1; }

context=$(mktemp -d)
trap 'rm -rf "$context"' EXIT
args=()
if [[ -n ${TEST_PROXY_PORT:-} ]]; then
  args+=(--network host
    --build-arg "https_proxy=http://127.0.0.1:$TEST_PROXY_PORT"
    --build-arg "http_proxy=http://127.0.0.1:$TEST_PROXY_PORT")
fi
cp "$src/tests/Dockerfile" "$context/"
if [[ -n ${TEST_EXTRA_CA:-} ]]; then cp "$TEST_EXTRA_CA" "$context/extra-ca.crt"; else : >"$context/extra-ca.crt"; fi
docker build -q -t "$1" "${args[@]}" "$context" >/dev/null
