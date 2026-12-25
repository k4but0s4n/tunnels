#!/bin/bash
# Builds the Linux window, tunnels-app, as
# build/tunnels-app-VERSION-linux-ARCH.tar.gz and, with nfpm in PATH, as
# build/tunnels-app_VERSION-1_ARCH.deb. Run on Ubuntu 24.04 with Swift 6 and
#   apt-get install libadwaita-1-dev libvte-2.91-gtk4-dev libsecret-1-dev
# (the oldest system the window supports), or anywhere with Docker:
#   scripts/build-app-linux.sh --docker
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ${1:-} == --docker ]]; then
  exec docker run --rm -v "$PWD":/w -w /w swift:6.0-noble@sha256:2534616661192dcd95b129fa6f6a2b776ec1b3f38e31ef758f20f5b986d4f222 bash -c '
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl libadwaita-1-dev libvte-2.91-gtk4-dev libsecret-1-dev >/dev/null
    PATH="$(scripts/get-nfpm.sh):$PATH" scripts/build-app-linux.sh'
fi

umask 022
version=$(cat VERSION)
arch=$(uname -m)
id=io.github.k4but0s4n.Tunnels
name="tunnels-app-$version-linux-$arch"
out="build/$name"
scratch=${TUNNELS_APP_SCRATCH:-.build-app}

# As in build-linux.sh: SwiftPM drops the file that the Mac build needs.
saved=$(mktemp)
stage=$(mktemp -d)
cp -p Package.resolved "$saved"
trap 'cp -p "$saved" Package.resolved; rm -rf "$saved" "$stage"' EXIT
TUNNELS_APP=1 swift build -c release --product tunnels-app --scratch-path "$scratch" --static-swift-stdlib -Xswiftc -suppress-warnings

rm -rf "$out"
install -Dm755 "$scratch/release/tunnels-app" "$out/bin/tunnels-app"
strip "$out/bin/tunnels-app"
install -Dm644 "linux/app/$id.desktop" "$out/share/applications/$id.desktop"
install -Dm644 "linux/app/$id.metainfo.xml" "$out/share/metainfo/$id.metainfo.xml"
mkdir -p "$out/share/dbus-1/services"
sed 's|@BINDIR@|/usr/bin|' "linux/app/$id.service" >"$out/share/dbus-1/services/$id.service"
for png in linux/app/icons/*.png; do
  s=$(basename "$png" .png)
  install -Dm644 "$png" "$out/share/icons/hicolor/${s}x$s/apps/$id.png"
done
install -m 755 linux/app/install.sh "$out/install.sh"
cp LICENSE "$out/"
tar -C build -czf "build/$name.tar.gz" "$name"
(cd build && sha256sum "$name.tar.gz" >"$name.tar.gz.sha256")
echo "Wrote build/$name.tar.gz"

command -v nfpm >/dev/null || { echo "nfpm isn't in PATH (scripts/get-nfpm.sh gets it), so no .deb." >&2; exit 0; }
case $arch in
x86_64) pkg_arch=amd64 ;;
aarch64) pkg_arch=arm64 ;;
*) echo "Unknown processor $arch" >&2; exit 1 ;;
esac
sed -e "s|\${VERSION}|$version|g" -e "s|\${PKG_ARCH}|$pkg_arch|g" -e "s|\${SRC}|$PWD/$out|g" \
  packaging/linux/nfpm-app.yaml >"$stage/nfpm.yaml"
nfpm package --config "$stage/nfpm.yaml" --packager deb --target build/
deb="tunnels-app_$version-1_$pkg_arch.deb"
(cd build && sha256sum "$deb" >"$deb.sha256")
echo "Wrote build/$deb"
