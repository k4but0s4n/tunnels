#!/bin/bash
# The last step of a release: offers a published pre-release to the people it
# is for, and to nobody else.
#
#   scripts/finish-release.sh 3.7.0 linux    # only Linux: the Mac app stays quiet
#   scripts/finish-release.sh 3.8.0 mac      # only the Mac: Linux stays quiet
#   scripts/finish-release.sh 3.9.0 both
#
# How each side finds updates, in every copy already installed:
#   Linux    the version of the release GitHub calls the latest
#   the Mac  appcast.xml in that same release
# So the latest release is always one with Linux downloads, and its appcast.xml
# always describes the newest Mac version, whichever release that is in.
#
# Needs gh, logged in. See docs/releasing.md ("One system or both").
set -euo pipefail
usage() { echo "Usage: scripts/finish-release.sh VERSION mac|linux|both" >&2; exit 2; }
[ $# -eq 2 ] || usage
v=$1 for=$2
[[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Not a version: $v" >&2; exit 2; }
case $for in mac | linux | both) ;; *) usage ;; esac
repo=k4but0s4n/tunnels
page="https://github.com/$repo/releases"
stop() { echo "$* Nothing was changed." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/new" "$tmp/live"

latest() { gh api "repos/$repo/releases/latest" --jq .tag_name; }
value() { sed -n "s:.*<sparkle\:$2>\(.*\)</sparkle\:$2>.*:\1:p" "$1"; } # FILE NAME
# Puts "what Mac users should download" first in a release's notes.
mac_note() { # TAG MAC_VERSION
  gh release view "$1" --repo "$repo" --json body --jq .body >"$tmp/body"
  {
    echo "**On a Mac**, the newest version is [$2]($page/tag/v$2): [download it]($page/download/v$2/Tunnels-$2.dmg). <!-- mac -->"
    awk 'NR == 1 && /<!-- mac -->/ { skip = 1; next } skip && /^[[:space:]]*$/ { skip = 0; next } { skip = 0; if (!n++) print ""; print }' "$tmp/body"
  } >"$tmp/notes"
  gh release edit "$1" --repo "$repo" --notes-file "$tmp/notes" >/dev/null
}

gh release view "v$v" --repo "$repo" --json assets --jq '.assets[].name' >"$tmp/assets"
has() { grep -qxF "$1" "$tmp/assets"; }
live=$(latest)
[[ $live =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "The latest release has an unexpected name: $live."
gh release download "$live" --repo "$repo" --dir "$tmp/live" --pattern appcast.xml
live_mac=$(value "$tmp/live/appcast.xml" shortVersionString)
live_build=$(value "$tmp/live/appcast.xml" version)
[[ $live_mac =~ ^[0-9.]+$ && $live_build =~ ^[0-9]+$ ]] || stop "The appcast.xml in $live can't be read."

# Everything the release must have, before anyone is told about it.
if [ "$for" != linux ]; then
  for f in "Tunnels-$v.dmg" "Tunnels-$v.dmg.sha256" appcast.xml; do has "$f" || stop "v$v has no $f."; done
  gh release download "v$v" --repo "$repo" --dir "$tmp/new" --pattern appcast.xml
  build=$(value "$tmp/new/appcast.xml" version)
  [ "$(value "$tmp/new/appcast.xml" shortVersionString)" = "$v" ] || stop "The appcast.xml in v$v is for another version."
  grep -qF "$page/download/v$v/Tunnels-$v.dmg\"" "$tmp/new/appcast.xml" || stop "The appcast.xml in v$v points to another download."
  if ! [[ $build =~ ^[0-9]+$ ]] || [ "$build" -lt "$live_build" ]; then
    stop "Build ${build:-?} isn't newer than $live_build, which Macs are offered now."
  fi
fi
if [ "$for" != mac ]; then
  for f in "Tunnels-$v-linux-server-x86_64.tar.gz" "Tunnels-$v-linux-server-arm64.tar.gz" "Tunnels-$v-linux-desktop-x86_64.tar.gz" "Tunnels-$v-linux-desktop-arm64.tar.gz" "tunnels-$v-linux-x86_64.tar.gz" "tunnels-$v-linux-aarch64.tar.gz" "tunnels_$v-1_amd64.deb" "tunnels_$v-1_arm64.deb"; do
    has "$f.sig" || stop "$f isn't signed yet: run scripts/sign-linux.sh $v first."
  done
  has "apt-dists-$v.tar" || stop "The APT repository isn't signed yet: run scripts/sign-apt.sh $v first."
elif grep -q 'linux' "$tmp/assets"; then
  stop "v$v has Linux downloads, so it isn't only for the Mac."
fi

case $for in
  both)
    gh release edit "v$v" --repo "$repo" --prerelease=false --latest >/dev/null
    want=$v tag=v$v
    ;;
  linux)
    # The Mac's update information moves along unchanged, before the switch,
    # so there is no moment without it.
    if has "Tunnels-$v.dmg"; then stop "v$v has a DMG, so it isn't only for Linux."; fi
    gh release upload "v$v" --repo "$repo" --clobber "$tmp/live/appcast.xml"
    mac_note "v$v" "$live_mac"
    gh release edit "v$v" --repo "$repo" --prerelease=false --latest >/dev/null
    want=$live_mac tag=v$v
    ;;
  mac)
    gh release edit "v$v" --repo "$repo" --prerelease=false --latest=false >/dev/null
    gh release upload "$live" --repo "$repo" --clobber "$tmp/new/appcast.xml"
    mac_note "$live" "$v"
    want=$v tag=$live
    ;;
esac

# What people get now.
rm -f "$tmp/live/appcast.xml"
[ "$(latest)" = "$tag" ] || { echo "Check this: GitHub calls $(latest) the latest release, not $tag." >&2; exit 1; }
gh release download "$tag" --repo "$repo" --dir "$tmp/live" --pattern appcast.xml
[ "$(value "$tmp/live/appcast.xml" shortVersionString)" = "$want" ] ||
  { echo "Check this: the appcast.xml in $tag isn't for $want." >&2; exit 1; }
echo "Done. Linux is offered ${tag#v}, the Mac $want."
