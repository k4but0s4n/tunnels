#!/bin/bash
# Prints the notes of a GitHub release: which file is for whom, then that
# version's part of CHANGELOG.md.
#
#   scripts/release-notes.sh 4.2.0            for the Mac and Linux
#   scripts/release-notes.sh 4.2.1 linux      or "mac"
#
# With docs/media/tunnels-X.Y.gif, the tour of that version comes first. It is
# shown from the release's own tag, so it stays when a newer one replaces it.
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/release-notes.sh VERSION [mac|linux|both]}" for="${2:-both}"
case $for in mac | linux | both) ;; *) echo "Not mac, linux or both: $for" >&2; exit 2 ;; esac
page="https://github.com/k4but0s4n/tunnels"
get() { echo "[$1]($page/releases/download/v$v/$1)"; }

media="docs/media/tunnels-${v%.*}"
if [ "$for" != linux ] && [ "${v##*.}" = 0 ] && [ -f "$media.gif" ]; then
  echo "[![A tour of Tunnels ${v%.*}](https://raw.githubusercontent.com/k4but0s4n/tunnels/v$v/$media.gif)]($page/blob/v$v/$media.mp4)"
  echo
fi

echo "### Which file do I need?"
echo
echo "| You have | Take |"
echo "| --- | --- |"
[ "$for" = linux ] || echo "| A Mac | $(get "Tunnels-$v.dmg") |"
if [ "$for" != mac ]; then
  echo "| Ubuntu or Debian | The [APT repository]($page/blob/main/docs/linux.md#install), or both \`.deb\` files for your processor (\`tunnels\`, and \`tunnels-app\` for the window) |"
  echo "| Another Linux, also without a screen | $(get "Tunnels-$v-linux-desktop-x86_64.tar.gz"), or $(get "Tunnels-$v-linux-desktop-arm64.tar.gz") |"
fi
echo
if [ "$for" = mac ]; then
  echo "If you have Tunnels already, it updates itself, or with \`brew upgrade --cask tunnels\`. The other files are for that: you don't need to download them. On Linux, stay on the [version you have]($page/blob/main/docs/linux.md#install): this one changes nothing there."
else
  echo "If you have Tunnels already, the Mac app updates itself, and on Linux \`tunnels update\` does it. The other files (\`.sha256\`, \`.sig\`, \`appcast.xml\`, \`apt-dists\`) are for that: you don't need to download them."
fi
echo
scripts/changelog-section.sh "$v"
