#!/usr/bin/env bash
# Builds the package from this checkout and makes the signed pacman
# repository that a release publishes: the package, cachy-borg.db and
# cachy-borg.files, each with its .sig. Workstations install and update from
# it (README.md, "Installing").
#
#   PACKAGE_SIGNING_KEY=<armored secret key> ci/build-repo.sh OUT
#
# As root, on CachyOS or Arch: ci/release.sh runs it in the end-to-end test's
# image, without network. OUT must be empty or missing; it gets those files
# and nothing else, the release's assets as they are.
set -Eeuo pipefail
umask 022

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fail() { echo "build-repo: $*" >&2; exit 1; }

(($# == 1)) || fail "usage: ci/build-repo.sh OUT"
out=$1
[[ -n ${PACKAGE_SIGNING_KEY:-} ]] || fail "PACKAGE_SIGNING_KEY holds no key (AGENTS.md, \"Releasing\")."
[[ ! -e $out || -z $(ls -A "$out") ]] || fail "$out is not empty."
mkdir -p "$out"

work=$(mktemp -d /var/tmp/cachy-borg-repo.XXXXXX)
gnupg=$(mktemp -d)
trap 'gpgconf --homedir "$gnupg" --kill gpg-agent 2>/dev/null; rm -rf "$work" "$gnupg"' EXIT

# makepkg refuses to run as root.
id builder >/dev/null 2>&1 || useradd -r -m -d /var/lib/builder builder
chmod 755 "$work"
mkdir "$work/build" "$work/repo"
tar -C "$src" --exclude=.git --exclude=./src --exclude=./pkg --exclude='*.pkg.tar.*' -cf - . | tar -C "$work/build" -xf -
chown -R builder: "$work/build"
# --nodeps: the package is files only; it needs its dependencies to run, not
# to build.
runuser -u builder -- env -C "$work/build" PACKAGER="cachy-borg releases <https://github.com/PatrickH298/cachy-borg>" \
  makepkg --noconfirm --nodeps --cleanbuild
mapfile -t pkgs < <(runuser -u builder -- env -C "$work/build" makepkg --packagelist)
((${#pkgs[@]} == 1)) || fail "makepkg made ${#pkgs[@]} packages, not one: ${pkgs[*]}"
pkg=${pkgs[0]##*/}

export GNUPGHOME=$gnupg
gpg --batch --quiet --import <<<"$PACKAGE_SIGNING_KEY"
mapfile -t fprs < <(gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "sec" {s = 1; next} s && $1 == "fpr" {print $10; s = 0}')
((${#fprs[@]} == 1)) || fail "PACKAGE_SIGNING_KEY holds ${#fprs[@]} secret keys, not one."
fpr=${fprs[0]}

cp "$work/build/$pkg" "$out/$pkg"
gpg --batch --detach-sign --no-armor --local-user "$fpr" --output "$out/$pkg.sig" "$out/$pkg"
# pacman downloads the package's .sig beside it: repo-add no longer puts
# signatures in the database.
repo-add --quiet --verify --sign --key "$fpr" "$work/repo/cachy-borg.db.tar.gz" "$out/$pkg"
# pacman asks for cachy-borg.db; repo-add makes it a symlink, which a
# release cannot hold.
for db in db files; do
  cp "$work/repo/cachy-borg.$db.tar.gz" "$out/cachy-borg.$db"
  cp "$work/repo/cachy-borg.$db.tar.gz.sig" "$out/cachy-borg.$db.sig"
done
echo "build-repo: $pkg and its repository, signed with $fpr, in $out" >&2
