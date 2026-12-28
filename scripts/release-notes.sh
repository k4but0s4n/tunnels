#!/bin/bash
# Prints the notes of a GitHub release: which file is for whom, then that
# version's part of CHANGELOG.md.
#
#   scripts/release-notes.sh 4.2.0            for the Mac and Linux
#   scripts/release-notes.sh 4.2.1 linux      or "mac"
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/release-notes.sh VERSION [mac|linux|both]}" for="${2:-both}"
case $for in mac | linux | both) ;; *) echo "Not mac, linux or both: $for" >&2; exit 2 ;; esac
page="https://github.com/k4but0s4n/tunnels"
get() { echo "[$1]($page/releases/download/v$v/$1)"; }

echo "### Which file do I need?"
echo
echo "| You have | Take |"
echo "| --- | --- |"
[ "$for" = linux ] || echo "| A Mac | $(get "Tunnels-$v.dmg") |"
if [ "$for" != mac ]; then
  echo "| Ubuntu or Debian | The [APT repository]($page/blob/main/docs/linux.md#install), or both \`.deb\` files for your processor (\`tunnels\`, and \`tunnels-app\` for the window) |"
  echo "| Another Linux desktop | $(get "Tunnels-$v-linux-desktop-x86_64.tar.gz"), or $(get "Tunnels-$v-linux-desktop-arm64.tar.gz") |"
  echo "| A Linux server | $(get "Tunnels-$v-linux-server-x86_64.tar.gz"), or $(get "Tunnels-$v-linux-server-arm64.tar.gz") |"
fi
echo
echo "If you have Tunnels already, the Mac app updates itself, and on Linux \`tunnels update\` does it. The other files (\`.sha256\`, \`.sig\`, \`appcast.xml\`, \`apt-dists\`) are for that: you don't need to download them."
echo
scripts/changelog-section.sh "$v"
