#!/usr/bin/env bash
# Makes the key that signs the releases, and puts it where it is needed: the
# secret key in the secret PACKAGE_SIGNING_KEY of the "release" environment,
# which only main may use; the public key in keys/cachy-borg.asc; its
# fingerprint in README.md. Commit those two files: releases from then on
# are signed with the new key.
#
#   ci/new-signing-key.sh
#
# Run it in a checkout, on a machine with gpg, and with gh logged in as an
# admin of the repository. The secret key exists only in GitHub's secret,
# which shows it to no one: this script keeps no copy. To replace the key
# (lost, or leaked), run it again; each workstation then trusts the new key
# with README.md's two pacman-key commands.
set -Eeuo pipefail
umask 077

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
repo=${GITHUB_REPOSITORY:-PatrickH298/cachy-borg}
readonly ENVIRONMENT=release PUBLIC_KEY=keys/cachy-borg.asc

gnupg=$(mktemp -d)
trap 'gpgconf --homedir "$gnupg" --kill gpg-agent 2>/dev/null; rm -rf "$gnupg"' EXIT
export GNUPGHOME=$gnupg
# No passphrase: it would be a second secret beside the first, for the same
# job. No expiry: pacman refuses an expired key, and no copy is kept to
# extend it with.
gpg --batch --quiet --passphrase '' --quick-gen-key "cachy-borg releases (https://github.com/$repo)" ed25519 sign never
fpr=$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" {print $10; exit}')

# The environment keeps the key from every branch but main.
gh api -X PUT "repos/$repo/environments/$ENVIRONMENT" --input - >/dev/null <<'EOF'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
EOF
policies=$(gh api "repos/$repo/environments/$ENVIRONMENT/deployment-branch-policies" --jq '.branch_policies[] | select(.type == "branch") | .name')
if ! grep -qx main <<<"$policies"; then
  gh api -X POST "repos/$repo/environments/$ENVIRONMENT/deployment-branch-policies" -f name=main -f type=branch >/dev/null
fi
gpg --batch --armor --export-secret-keys "$fpr" | gh secret set PACKAGE_SIGNING_KEY --env "$ENVIRONMENT" --repo "$repo"

mkdir -p "$src/keys"
gpg --batch --armor --export "$fpr" >"$src/$PUBLIC_KEY"
chmod 644 "$src/$PUBLIC_KEY"
sed -i -E "s/^( *sudo pacman-key --lsign-key ).*/\1$fpr/" "$src/README.md"
grep -q "^ *sudo pacman-key --lsign-key $fpr$" "$src/README.md" || {
  echo "README.md has no line 'sudo pacman-key --lsign-key ...' to put the fingerprint in." >&2
  exit 1
}

cat <<EOF
The signing key is $fpr.
Its secret key is the $ENVIRONMENT environment's PACKAGE_SIGNING_KEY; no copy is left here.
Commit $PUBLIC_KEY and README.md. Workstations that trusted an earlier key
trust this one with README.md's two pacman-key commands.
EOF
