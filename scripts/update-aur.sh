#!/bin/bash
# Sets the AUR package's pkgver and sha256sums from a published release's
# Linux downloads.
#
#   scripts/update-aur.sh 1.1.0
#
# Then, on Arch, in a clone of ssh://aur@aur.archlinux.org/tunnels-bin.git:
# copy packaging/aur/* in, run `makepkg --printsrcinfo > .SRCINFO`, commit and
# push (see docs/releasing.md).
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/update-aur.sh VERSION}"
base="https://github.com/k4but0s4n/tunnels/releases/download/v$v"
sum() { curl -fsSL "$base/tunnels-$v-linux-$1.tar.gz.sha256" | cut -d' ' -f1; }
x86=$(sum x86_64)
arm=$(sum aarch64)
sed -i.bak -E "s/^pkgver=.*/pkgver=$v/; s/^pkgrel=.*/pkgrel=1/; \
  s/^sha256sums_x86_64=.*/sha256sums_x86_64=('$x86')/; \
  s/^sha256sums_aarch64=.*/sha256sums_aarch64=('$arm')/" packaging/aur/PKGBUILD
rm -f packaging/aur/PKGBUILD.bak
echo "packaging/aur/PKGBUILD: $v, x86_64 $x86, aarch64 $arm"
