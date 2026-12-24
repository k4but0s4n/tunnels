#!/bin/bash
# Checks both signatures of a signed dists folder against one public key, and
# that InRelease and Release say the same:
#
#   scripts/apt-verify.sh KEY.asc dists/stable
set -euo pipefail
key="${1:?Usage: scripts/apt-verify.sh KEY.asc DISTS_FOLDER}"
d="${2:?}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gpg --batch --no-options --homedir "$tmp" --dearmor <"$key" >"$tmp/key.gpg" 2>/dev/null
verify() { gpgv --homedir "$tmp" --keyring "$tmp/key.gpg" "$@" 2>"$tmp/said" || { cat "$tmp/said" >&2; exit 1; }; }
# To stdout: gpgv 2.5 leaves a file named by --output as FILE.part.
verify --output - "$d/InRelease" >"$tmp/inside"
verify "$d/Release.gpg" "$d/Release"
cmp -s "$tmp/inside" "$d/Release" || { echo "InRelease and Release differ." >&2; exit 1; }
