#!/bin/bash
# Puts the APT repository's site together and checks all of it: the signature
# against packaging/apt/tunnels.asc, then every file against what was signed.
#
#   scripts/apt-site.sh apt-dists-3.5.0.tar DEBS_FOLDER SITE
#
# The site is what GitHub Pages serves (.github/workflows/apt-repository.yml).
# APT_KEY names another public key, for tests.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
dists="${1:?Usage: scripts/apt-site.sh DISTS.tar DEBS_FOLDER SITE}"
debs="${2:?}"
site="${3:?}"
key="${APT_KEY:-$here/../packaging/apt/tunnels.asc}"
[ -f "$key" ] || { echo "No public key at $key. See docs/releasing.md." >&2; exit 1; }
[ ! -e "$site" ] || { echo "$site is already there." >&2; exit 1; }

mkdir -p "$site/pool/main/t/tunnels"
# Only the files we know, by name, whatever else the archive holds.
s=dists/stable
tar -xf "$dists" -C "$site" $s/InRelease $s/Release $s/Release.gpg \
  $s/main/binary-{amd64,arm64}/Packages{,.gz}
"$here/apt-verify.sh" "$key" "$site/$s"
while read -r name _; do
  cp "$debs/$name" "$site/pool/main/t/tunnels/"
done < <(python3 "$here/apt-index.py" files "$site")
python3 "$here/apt-index.py" check "$site"
cp "$key" "$site/tunnels.asc"
echo "The site in $site is complete and signed."
