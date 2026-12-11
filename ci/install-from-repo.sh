#!/usr/bin/env bash
# Installs or updates cachy-borg from a package repository in a directory
# (ci/build-repo.sh's), the way a workstation does from the releases: the
# signing key trusted, README.md's pacman.conf section with its SigLevel, and
# pacman -Syu. Only that repository is used, so the dependencies must be
# installed already and no network is needed.
#
#   ci/install-from-repo.sh DIR PUBLIC_KEY
#
# As root, on CachyOS or Arch. The end-to-end test installs and updates with
# it; a release checks its own files with it before publishing them.
set -Eeuo pipefail
umask 022

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fail() { echo "install-from-repo: $*" >&2; exit 1; }

(($# == 2)) || fail "usage: ci/install-from-repo.sh DIR PUBLIC_KEY"
dir=$(realpath "$1")
key=$2

tmp=$(mktemp -d)
trap 'gpgconf --homedir "$tmp/gnupg" --kill gpg-agent 2>/dev/null; rm -rf "$tmp"' EXIT
mkdir -m 700 "$tmp/gnupg"
fpr=$(gpg --homedir "$tmp/gnupg" --batch --with-colons --show-keys "$key" | awk -F: '$1 == "fpr" {print $10; exit}')
[[ -n $fpr ]] || fail "$key holds no key."
pacman-key --add "$key" >/dev/null
pacman-key --lsign-key "$fpr" >/dev/null

# The lines are indented there: the list item's.
section=$(sed -n '/^ *\[cachy-borg\]$/,/^ *Server = /p' "$src/README.md" | sed 's/^ *//')
[[ $section == *"SigLevel = Required DatabaseRequired"* ]] ||
  fail "README.md's pacman.conf section does not require signatures: $section"
# The section ends with its Server line: this directory instead.
printf '[options]\nArchitecture = auto\n\n%sServer = file://%s\n' "${section%Server = *}" "$dir" >"$tmp/pacman.conf"
pacman --config "$tmp/pacman.conf" -Syu --needed --noconfirm cachy-borg
