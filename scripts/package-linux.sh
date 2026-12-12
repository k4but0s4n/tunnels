#!/bin/bash
# Makes the .deb and .rpm from a release download built by
# scripts/build-linux.sh (build/tunnels-VERSION-linux-ARCH), with nfpm:
#   scripts/package-linux.sh [build/tunnels-1.1.0-linux-x86_64]
# Writes build/tunnels_VERSION-1_ARCH.deb and build/tunnels-VERSION-1.ARCH.rpm,
# each with a .sha256 beside it. nfpm must be in PATH (the release workflow
# downloads a pinned, checksummed copy).
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(cat VERSION)
machine=$(uname -m)
src=${1:-build/tunnels-$version-linux-$machine}
[[ -x $src/bin/tunnelsd ]] || { echo "No release download at $src: run scripts/build-linux.sh first." >&2; exit 1; }
case $src in
*-x86_64) pkg_arch=amd64 ;;
*-aarch64) pkg_arch=arm64 ;;
*) echo "Unknown processor in $src" >&2; exit 1 ;;
esac

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
sed 's|@BINDIR@|/usr/bin|g' "$src/systemd/tunnels.service" >"$stage/tunnels.service"
cat >"$stage/postinstall.sh" <<'POST'
#!/bin/sh
# Each person starts their own service: tunnels run as you, with your keys.
cat <<'MSG'

Tunnels is installed. Start it for your account (no sudo):

  systemctl --user enable --now tunnels

Then add a tunnel with `tunnels ui`, or `tunnels add NAME -- ssh ...`.
On Omarchy, also run /usr/share/tunnels/install.sh --omarchy-only for the bar panel.

MSG
POST

# nfpm doesn't expand variables in file paths, so fill them in here.
sed -e "s|\${VERSION}|$version|g" -e "s|\${PKG_ARCH}|$pkg_arch|g" \
  -e "s|\${SRC}|$PWD/$src|g" -e "s|\${STAGE}|$stage|g" packaging/linux/nfpm.yaml >"$stage/nfpm.yaml"
for packager in deb rpm; do
  nfpm package --config "$stage/nfpm.yaml" --packager "$packager" --target build/
done
(cd build && for f in tunnels_"$version"-1_"$pkg_arch".deb tunnels-"$version"-1."$(basename "$src" | sed "s/.*-linux-//")".rpm; do sha256sum "$f" >"$f.sha256"; done)
ls -1 build/*.deb build/*.rpm
