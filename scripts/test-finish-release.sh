#!/bin/bash
# Tries scripts/finish-release.sh against a make-believe GitHub (a folder, and
# a small stand-in for gh): who is offered what after each kind of release.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HUB="$tmp/hub"
mkdir -p "$HUB" "$tmp/bin"
cat >"$tmp/bin/gh" <<'GH'
#!/bin/bash
set -euo pipefail
if [ "$1" = api ]; then cat "$HUB/latest"; exit; fi
cmd=$2 tag=$3; shift 3
dir="" pattern="" files=() json=""
while [ $# -gt 0 ]; do
  case $1 in
    --repo | --jq) shift 2 ;;
    --dir) dir=$2; shift 2 ;;
    --pattern) pattern=$2; shift 2 ;;
    --json) json=$2; shift 2 ;;
    --notes-file) cp "$2" "$HUB/$tag/.body"; shift 2 ;;
    --prerelease=false) rm -f "$HUB/$tag/.pre"; shift ;;
    --latest) echo "$tag" >"$HUB/latest"; shift ;;
    --latest=false | --clobber) shift ;;
    -*) echo "gh stand-in: $1?" >&2; exit 9 ;;
    *) files+=("$1"); shift ;;
  esac
done
case $cmd in
  view) if [ "$json" = body ]; then cat "$HUB/$tag/.body"; else ls "$HUB/$tag"; fi ;;
  download) cp "$HUB/$tag/$pattern" "$dir/" ;;
  upload) cp "${files[@]}" "$HUB/$tag/" ;;
  edit) ;;
esac
GH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

release() { # VERSION mac|linux|both BUILD
  local d="$HUB/v$1"
  mkdir "$d"; touch "$d/.pre"; printf 'Notes of %s\n' "$1" >"$d/.body"
  if [ "$2" != linux ]; then
    touch "$d/Tunnels-$1.dmg" "$d/Tunnels-$1.dmg.sha256"
    printf '<sparkle:version>%s</sparkle:version>\n<sparkle:shortVersionString>%s</sparkle:shortVersionString>\n<enclosure url="https://github.com/k4but0s4n/tunnels/releases/download/v%s/Tunnels-%s.dmg"/>\n' \
      "$3" "$1" "$1" "$1" >"$d/appcast.xml"
  fi
  if [ "$2" != mac ]; then
    for f in "Tunnels-$1-linux-desktop-x86_64.tar.gz" "Tunnels-$1-linux-desktop-arm64.tar.gz" "tunnels_$1-1_amd64.deb" "tunnels_$1-1_arm64.deb"; do
      touch "$d/$f" "$d/$f.sig"
    done
    touch "$d/apt-dists-$1.tar"
  fi
}
finish() { scripts/finish-release.sh "$@" >/dev/null; }
offers() { # LINUX MAC
  local tag mac
  tag=$(cat "$HUB/latest")
  mac=$(sed -n 's:.*<sparkle\:shortVersionString>\(.*\)</.*:\1:p' "$HUB/$tag/appcast.xml")
  [ "$tag $mac" = "v$1 $2" ] || { echo "Expected Linux $1 and Mac $2, got $tag and $mac." >&2; exit 1; }
}
refuses() { # WORDS VERSION FOR
  local before
  before=$(find "$HUB" -type f -exec cksum {} + | sort)
  if scripts/finish-release.sh "$2" "$3" >/dev/null 2>"$tmp/err"; then echo "$2 $3 should have been refused ($1)." >&2; exit 1; fi
  grep -q "$1" "$tmp/err" || { echo "$2 $3 was refused, but not for \"$1\":" >&2; cat "$tmp/err" >&2; exit 1; }
  [ "$before" = "$(find "$HUB" -type f -exec cksum {} + | sort)" ] || { echo "A refused release changed something." >&2; exit 1; }
}

release 4.0.0 both 100; echo v4.0.0 >"$HUB/latest"; rm "$HUB/v4.0.0/.pre"
release 4.1.0 linux;    finish 4.1.0 linux; offers 4.1.0 4.0.0
[ ! -e "$HUB/v4.1.0/.pre" ]
grep -q 'newest version is \[4.0.0\]' "$HUB/v4.1.0/.body"
release 4.2.0 mac 120;  finish 4.2.0 mac;   offers 4.1.0 4.2.0
[ ! -e "$HUB/v4.2.0/.pre" ]
release 4.3.0 mac 130;  finish 4.3.0 mac;   offers 4.1.0 4.3.0
grep -q 'newest version is \[4.3.0\]' "$HUB/v4.1.0/.body"
[ "$(grep -c -- '<!-- mac -->' "$HUB/v4.1.0/.body")" = 1 ]
[ "$(tail -n 1 "$HUB/v4.1.0/.body")" = "Notes of 4.1.0" ]
[ "$(wc -l <"$HUB/v4.1.0/.body")" -eq 3 ]
release 4.4.0 linux;    finish 4.4.0 linux; offers 4.4.0 4.3.0
echo '| A Mac | [old](old) |' >>"$HUB/v4.4.0/.body"
release 4.4.1 mac 140;  finish 4.4.1 mac;   offers 4.4.0 4.4.1
grep -q '^| A Mac | \[Tunnels-4.4.1.dmg\](.*/v4.4.1/Tunnels-4.4.1.dmg) |$' "$HUB/v4.4.0/.body"
release 4.5.0 both 150; finish 4.5.0 both;  offers 4.5.0 4.5.0

release 4.6.0 mac 140;  refuses "isn't newer" 4.6.0 mac
release 4.7.0 linux;    rm "$HUB/v4.7.0/tunnels_4.7.0-1_arm64.deb.sig"
refuses "isn't signed yet" 4.7.0 linux
release 4.8.0 linux;    rm "$HUB/v4.8.0/apt-dists-4.8.0.tar"
refuses "APT repository isn't signed" 4.8.0 linux
release 4.9.0 both 190
refuses "isn't only for the Mac" 4.9.0 mac
refuses "isn't only for Linux" 4.9.0 linux
release 4.10.0 mac 200; refuses "isn't signed yet" 4.10.0 both
release 4.11.0 linux;   refuses "has no Tunnels-4.11.0.dmg" 4.11.0 both
release 4.12.0 mac 210; cp "$HUB/v4.5.0/appcast.xml" "$HUB/v4.12.0/"
refuses "for another version" 4.12.0 mac
offers 4.5.0 4.5.0
echo "Each system is offered only its own releases, and unfinished ones are refused."
