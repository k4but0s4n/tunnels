#!/bin/bash
# Makes the two Linux downloads people pick from, out of the service's and the
# window's .tar.gz (scripts/build-linux.sh and build-app-linux.sh, both for the
# same processor, in build/):
#   Tunnels-VERSION-linux-server-CPU.tar.gz   the service and the command
#   Tunnels-VERSION-linux-desktop-CPU.tar.gz  the same, and the window in window/
# Its install.sh installs what is there. CPU is arm64 or x86_64.
#
#   scripts/bundle-linux.sh [aarch64|x86_64]
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

version=$(cat VERSION)
arch=${1:-$(uname -m)}
case $arch in
x86_64) cpu=x86_64 ;;
aarch64 | arm64) arch=aarch64 cpu=arm64 ;;
*) echo "Unknown processor $arch" >&2; exit 1 ;;
esac
service="build/tunnels-$version-linux-$arch.tar.gz"
window="build/tunnels-app-$version-linux-$arch.tar.gz"
for f in "$service" "$window"; do
  [[ -f $f ]] || { echo "bundle-linux.sh: no $f; build it first." >&2; exit 1; }
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
for part in server desktop; do
  name="Tunnels-$version-linux-$part-$cpu"
  mkdir "$stage/$name"
  tar -xzf "$service" -C "$stage/$name" --strip-components=1
  if [[ $part == desktop ]]; then
    mkdir "$stage/$name/window"
    tar -xzf "$window" -C "$stage/$name/window" --strip-components=1
  fi
  tar -C "$stage" -czf "build/$name.tar.gz" "$name"
  (cd build && sha256sum "$name.tar.gz" >"$name.tar.gz.sha256")
  echo "Wrote build/$name.tar.gz"
done
