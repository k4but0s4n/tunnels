#!/bin/bash
# Builds the Linux release download: static binaries (no Swift needed on the
# machine), the systemd unit, the Omarchy plugin and the install script, as
# build/tunnels-VERSION-linux-ARCH.tar.gz. Run on Linux with Swift 6, or on
# any machine with Docker: scripts/build-linux.sh --docker (Ubuntu 22.04, so
# the binaries need only glibc 2.35, like the release ones)
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ${1:-} == --docker ]]; then
  # The container has no Go, and the receiver needs nothing from it. On a Mac
  # too these are for Linux, and for the processor that Docker runs.
  export GOOS=linux
  case "${DOCKER_DEFAULT_PLATFORM:-}" in
    */amd64) export GOARCH=amd64 ;;
    */arm64) export GOARCH=arm64 ;;
  esac
  scripts/build-receiver.sh
  scripts/build-network.sh
  scripts/build-openvpn.sh --docker
  exec docker run --rm -v "$PWD":/w -w /w swift:6.0-jammy@sha256:4da2faaaedf5e1d0146d4c5330b43442b22cd54e842c2737049c2e461616c2c8 scripts/build-linux.sh
fi

version=$(cat VERSION)
arch=$(uname -m)
name="tunnels-$version-linux-$arch"
out="build/$name"

# The Linux build has no dependencies, so SwiftPM removes Package.resolved,
# which the Mac build needs. Put it back afterwards.
saved=$(mktemp)
cp -p Package.resolved "$saved"
trap 'cp -p "$saved" Package.resolved; rm -f "$saved"' EXIT
swift build -c release --static-swift-stdlib -Xswiftc -suppress-warnings
# The part of Tunnels Connect that others reach, a Go program of its own. Where
# there is no Go, one built before (scripts/build-receiver.sh) is used.
if command -v go >/dev/null; then
  scripts/build-receiver.sh
elif [[ ! -x build/tunnels-receiver ]]; then
  echo "build-linux.sh: needs Go, or build/tunnels-receiver from scripts/build-receiver.sh" >&2
  exit 1
fi
# And the two for networks behind a firewall's OpenVPN server.
if command -v go >/dev/null; then
  scripts/build-network.sh
elif [[ ! -x build/tunnels-network ]]; then
  echo "build-linux.sh: needs Go, or build/tunnels-network from scripts/build-network.sh" >&2
  exit 1
fi
[[ -x build/tunnels-openvpn ]] || scripts/build-openvpn.sh
rm -rf "$out"
mkdir -p "$out/bin"
install -m 755 build/tunnels-receiver "$out/bin/tunnels-receiver"
# Go and its ssh library have the same licence, which has to come along.
install -m 644 receiver/vendor/golang.org/x/crypto/LICENSE "$out/LICENSE-Go"
install -m 755 build/tunnels-network build/tunnels-openvpn "$out/bin/"
install -m 644 build/LICENSE-Network build/LICENSE-OpenVPN "$out/"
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
