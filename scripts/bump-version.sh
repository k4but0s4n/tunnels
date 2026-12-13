#!/bin/bash
# Sets the version everywhere it is written down, and dates the changelog.
#
#   scripts/bump-version.sh 0.9.0
#
# Updates VERSION, Sources/TunnelsCore/Version.swift, the Omarchy plugin's
# manifest.json and CHANGELOG.md (the
# "Unreleased" notes become "[0.9.0] - today", with a fresh empty
# "Unreleased" section above). Then review, commit and tag:
#
#   git commit -am "Release 0.9.0" && git tag -a v0.9.0 -m "Tunnels 0.9.0"
set -euo pipefail
cd "$(dirname "$0")/.."

new="${1:-}"
[[ "$new" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
  || { echo "Usage: scripts/bump-version.sh MAJOR.MINOR.PATCH[-pre]" >&2; exit 2; }
old="$(tr -d '[:space:]' < VERSION)"
[ "$new" != "$old" ] || { echo "Already at $new." >&2; exit 1; }
git rev-parse -q --verify "refs/tags/v$new" >/dev/null && { echo "Tag v$new already exists." >&2; exit 1; }

grep -q '^## \[Unreleased\]' CHANGELOG.md || { echo "CHANGELOG.md has no '## [Unreleased]' section." >&2; exit 1; }

echo "$new" > VERSION
# -i.bak works with both BSD (macOS) and GNU sed.
sed -i.bak -E "s/(public static let string = \")[^\"]*(\")/\1$new\2/" Sources/TunnelsCore/Version.swift
sed -i.bak -E "s/(\"version\": \")[^\"]*(\")/\1$new\2/" linux/omarchy-plugin/manifest.json
rm -f Sources/TunnelsCore/Version.swift.bak linux/omarchy-plugin/manifest.json.bak

today="$(date +%Y-%m-%d)"
repo="https://github.com/k4but0s4n/tunnels"
awk -v new="$new" -v old="$old" -v today="$today" -v repo="$repo" '
  /^## \[Unreleased\]/ && !done { print; print ""; print "## [" new "] - " today; done=1; next }
  /^\[Unreleased\]:/ { print "[Unreleased]: " repo "/compare/v" new "...HEAD";
                       print "[" new "]: " repo "/compare/v" old "...v" new; next }
  { print }
' CHANGELOG.md > CHANGELOG.md.tmp && mv CHANGELOG.md.tmp CHANGELOG.md

echo "Version $old → $new. Now:"
echo "  git diff            # check, and write the notes under [$new] in CHANGELOG.md"
echo "  git commit -am \"Release $new\""
echo "  git tag -a v$new -m \"Tunnels $new\""
