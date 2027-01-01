#!/bin/bash
# Signs a published release's Linux downloads with the release key, which
# stays on your own computer, and attaches the signatures:
#
#   scripts/sign-linux.sh 3.0.1
#
# It signs only files that GitHub recorded as built by our release workflow, on
# GitHub's own machines, from the commit this copy has as that release's tag.
#
# Needs gh, logged in. RELEASE_KEY names another key file. See
# docs/releasing.md ("Signing the Linux downloads").
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/sign-linux.sh VERSION}"
key="${RELEASE_KEY:-$HOME/.ssh/tunnels-release}"
repo=k4but0s4n/tunnels
[ -f "$key" ] || { echo "No release key at $key. See docs/releasing.md." >&2; exit 1; }
trusted=$(sed -n 's/^release_key="\(.*\)"$/\1/p' linux/get.sh)
[ "$trusted" = "$(cut -d' ' -f1,2 "$key.pub")" ] ||
  { echo "linux/get.sh trusts another key (or none): put this one there and in UpdateCheck.swift first." >&2; exit 1; }

git fetch --quiet origin "refs/tags/v$v:refs/tags/v$v"
commit=$(git rev-parse "v$v^{commit}")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gh release download "v$v" --repo "$repo" --dir "$tmp" \
  --pattern 'Tunnels-*.tar.gz' --pattern '*.deb' --pattern '*.sha256'
cd "$tmp"
files=()
# Not the sources of OpenVPN and OpenSSL, which are attached too.
for f in Tunnels-*.tar.gz *.deb; do
  [ -f "$f" ] || { echo "The release has no $f yet: is the Linux release workflow done?" >&2; exit 1; }
  shasum -a 256 -c "$f.sha256"
  gh attestation verify "$f" --repo "$repo" --signer-workflow "$repo/.github/workflows/linux-release.yml" \
    --source-ref "refs/tags/v$v" --source-digest "$commit" --deny-self-hosted-runners >/dev/null ||
    { echo "There is no record that our workflow built $f from v$v. Nothing was signed." >&2; exit 1; }
  files+=("$f")
done
[ "${#files[@]}" -eq 6 ] || { echo "Expected 6 downloads (3 for each processor: the desktop one and two .deb), found ${#files[@]}." >&2; exit 1; }
ssh-keygen -Y sign -f "$key" -n tunnels-release "${files[@]}"
gh release upload "v$v" --clobber --repo "$repo" "${files[@]/%/.sig}"
echo "Signed and attached: ${files[*]}"
