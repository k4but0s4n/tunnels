#!/bin/bash
# Sets the AUR packages' pkgver and sha256sums from a published release's
# Linux downloads.
#
#   scripts/update-aur.sh 1.1.0
#
# Then, on Arch, in a clone of ssh://aur@aur.archlinux.org/tunnels-bin.git:
# copy packaging/aur/* in, run `makepkg --printsrcinfo > .SRCINFO`, commit and
# push (see docs/releasing.md). The same for tunnels-app-bin and packaging/aur-app.
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/update-aur.sh VERSION}"
base="https://github.com/k4but0s4n/tunnels/releases/download/v$v"
update() { # update server|desktop PKGBUILD
  local sums x86 arm
  sums=$(for a in x86_64 arm64; do curl -fsSL "$base/Tunnels-$v-linux-$1-$a.tar.gz.sha256" | cut -d' ' -f1; done)
  { read -r x86 && read -r arm; } <<<"$sums"
  sed -i.bak -E "s/^pkgver=.*/pkgver=$v/; s/^pkgrel=.*/pkgrel=1/; \
    s/^sha256sums_x86_64=.*/sha256sums_x86_64=('$x86')/; \
    s/^sha256sums_aarch64=.*/sha256sums_aarch64=('$arm')/" "$2"
  rm -f "$2.bak"
  echo "$2: $v, x86_64 $x86, aarch64 $arm"
}
update server packaging/aur/PKGBUILD
update desktop packaging/aur-app/PKGBUILD
