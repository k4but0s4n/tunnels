#!/bin/bash
# Sets the Homebrew cask's version and sha256 from a release DMG, and the Mac
# download in README.md and docs/installing.md, which GitHub's "latest" can't
# give: that release may be one without anything new for the Mac.
#
#   scripts/update-cask.sh 1.0.0      # reads build/Tunnels-1.0.0.dmg
#
# Then copy packaging/homebrew/tunnels.rb to Casks/tunnels.rb in the tap
# repository (see docs/releasing.md).
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/update-cask.sh VERSION}"
dmg="build/Tunnels-$v.dmg"
[ -f "$dmg" ] || { echo "No $dmg. Run scripts/release.sh first." >&2; exit 1; }
sum="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
sed -i '' -E "s/^  version \".*\"/  version \"$v\"/; s/^  sha256 \".*\"/  sha256 \"$sum\"/" packaging/homebrew/tunnels.rb
sed -i '' -E "s:download/v[0-9.]+/Tunnels-[0-9.]+\.dmg:download/v$v/Tunnels-$v.dmg:g; s:\[Tunnels-[0-9.]+\.dmg\]:[Tunnels-$v.dmg]:g" README.md docs/installing.md
echo "packaging/homebrew/tunnels.rb: version $v, sha256 $sum"
