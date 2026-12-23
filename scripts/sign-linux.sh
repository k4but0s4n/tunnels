#!/bin/bash
# Signs a published release's Linux downloads with the release key, which
# stays on your own computer, and attaches the signatures:
#
#   scripts/sign-linux.sh 3.0.1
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

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gh release download "v$v" --repo "$repo" --dir "$tmp" \
  --pattern '*.tar.gz' --pattern '*.deb' --pattern '*.rpm' --pattern '*.sha256'
cd "$tmp"
files=()
for f in *.tar.gz *.deb *.rpm; do
  [ -f "$f" ] || { echo "The release has no $f yet: is the Linux release workflow done?" >&2; exit 1; }
  shasum -a 256 -c "$f.sha256"
  files+=("$f")
done
[ "${#files[@]}" -eq 6 ] || { echo "Expected 6 downloads (3 for each processor), found ${#files[@]}." >&2; exit 1; }
ssh-keygen -Y sign -f "$key" -n tunnels-release "${files[@]}"
gh release upload "v$v" --clobber --repo "$repo" "${files[@]/%/.sig}"
echo "Signed and attached: ${files[*]}"
