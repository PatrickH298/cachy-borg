#!/usr/bin/env bash
# Releases the version in PKGBUILD: builds the signed package repository,
# installs from it as a workstation would, and publishes it as the GitHub
# release v<pkgver>, which workstations update from (README.md,
# "Installing"). CI runs it on main once every check has passed there
# (AGENTS.md, "Releasing").
#
#   ci/release.sh check       prints version=<pkgver> when it has no release
#                             yet (for $GITHUB_OUTPUT), nothing when it has
#   ci/release.sh build OUT   builds the release's files into OUT, and
#                             installs from them in a container
#   ci/release.sh publish     build, then publish
#
# check and publish read the releases with gh (GH_TOKEN; publish needs
# contents: write, and GITHUB_SHA, the commit to tag). build and publish need
# Docker and PACKAGE_SIGNING_KEY, the armored secret key.
set -Eeuo pipefail

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
repo=${GITHUB_REPOSITORY:-PatrickH298/cachy-borg}
readonly IMAGE=cachy-borg-build PUBLIC_KEY=keys/cachy-borg.asc
version=$(sed -n 's/^pkgver=//p' "$src/PKGBUILD")
tag=v$version

fail() { echo "release: $*" >&2; exit 1; }

# Whether the API has PATH: a 404 says no; any other error stops the release.
exists() {
  local err
  if err=$(gh api "$1" --silent 2>&1); then return 0; fi
  [[ $err == *"(HTTP 404)"* ]] && return 1
  fail "GitHub's API answered $1 with: $err"
}

# Whether $tag still needs its release.
pending() {
  if exists "repos/$repo/releases/tags/$tag"; then
    echo "release: $tag is released already." >&2
    return 1
  fi
  ! exists "repos/$repo/git/ref/tags/$tag" ||
    fail "the tag $tag exists, but no release does: delete the tag, or release a higher version."
  local latest=""
  if exists "repos/$repo/releases/latest"; then
    latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
  fi
  # pacman updates only to a higher version.
  if [[ -n $latest && $(printf '%s\n' "${latest#v}" "$version" | sort -V | tail -n 1) != "$version" ]]; then
    fail "PKGBUILD's version, $version, is lower than the latest release's, $latest: workstations would not update to it."
  fi
}

build() {
  local out
  out=$(realpath -m "$1")
  [[ -f $src/$PUBLIC_KEY ]] || fail "$PUBLIC_KEY is missing: make the signing key first (AGENTS.md, \"Releasing\")."
  [[ -n ${PACKAGE_SIGNING_KEY:-} ]] || fail "PACKAGE_SIGNING_KEY holds no key: the release environment's secret (AGENTS.md, \"Releasing\")."
  mkdir -p "$out"
  "$src/ci/build-image.sh" "$IMAGE"
  # No network: the build and the signature need none. The install checks
  # what a workstation checks: the signatures, with the key from
  # $PUBLIC_KEY, which README.md tells workstations to trust.
  # pacman's output only when it fails: without systemd running, its hooks
  # print errors that mean nothing here.
  docker run --rm --network none -e PACKAGE_SIGNING_KEY -e VERSION="$version" -e OWNER="$(id -u):$(id -g)" \
    -e PUBLIC_KEY="$PUBLIC_KEY" -v "$src:/src:ro" -v "$out:/out" "$IMAGE" bash -euc '
      /src/ci/build-repo.sh /out
      if ! log=$(/src/ci/install-from-repo.sh /out "/src/$PUBLIC_KEY" 2>&1); then
        echo "$log" >&2
        echo "release: the files do not install with the key in $PUBLIC_KEY: is PACKAGE_SIGNING_KEY its secret half?" >&2
        exit 1
      fi
      installed=$(cachy-borg --version)
      [[ $installed == "$VERSION" ]] || { echo "release: installed $installed, not $VERSION" >&2; exit 1; }
      chown -R "$OWNER" /out'
  echo "release: cachy-borg $version installs from $out with the key in $PUBLIC_KEY." >&2
}

case ${1:-} in
  check)
    if pending; then echo "version=$version"; fi
    ;;
  build)
    (($# == 2)) || fail "usage: ci/release.sh build OUT"
    build "$2"
    ;;
  publish)
    pending || exit 0
    out=$(mktemp -d)
    build "$out"
    # gh uploads the files to a draft and publishes it once they are all
    # there: "latest" never points at a release without its database.
    gh release create "$tag" "$out"/* --repo "$repo" --target "${GITHUB_SHA:?}" --latest \
      --title "cachy-borg $version" --generate-notes \
      --notes "Workstations with the cachy-borg package repository get this version with \`sudo pacman -Syu\`."
    echo "release: published $tag." >&2
    ;;
  *)
    fail "usage: ci/release.sh check | build OUT | publish"
    ;;
esac
