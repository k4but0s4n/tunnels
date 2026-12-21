#!/bin/bash
# Builds the Linux release download: static binaries (no Swift needed on the
# machine), the systemd unit, the Omarchy plugin and the install script, as
# build/tunnels-VERSION-linux-ARCH.tar.gz. Run on Linux with Swift 6, or on
# any machine with Docker: scripts/build-linux.sh --docker (Ubuntu 20.04, so
# the binaries need only glibc 2.29, like the release ones)
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ${1:-} == --docker ]]; then
  exec docker run --rm -v "$PWD":/w -w /w swift:6.0-focal scripts/build-linux.sh
fi

version=$(cat VERSION)
arch=$(uname -m)
name="tunnels-$version-linux-$arch"
out="build/$name"

swift build -c release --static-swift-stdlib -Xswiftc -suppress-warnings
rm -rf "$out"
mkdir -p "$out/bin"
install -m 755 .build/release/tunnels-cli "$out/bin/tunnels"
install -m 755 .build/release/tunnelsd "$out/bin/tunnelsd"
strip "$out/bin/tunnels" "$out/bin/tunnelsd"
cp -R linux/omarchy-plugin linux/systemd "$out/"
install -m 755 linux/install.sh "$out/install.sh"
install -m 644 linux/tunnels-tray.desktop "$out/tunnels-tray.desktop"
cp LICENSE "$out/"
cp docs/linux.md "$out/README.md"
tar -C build -czf "build/$name.tar.gz" "$name"
(cd build && sha256sum "$name.tar.gz" >"$name.tar.gz.sha256")
echo "Wrote build/$name.tar.gz"
