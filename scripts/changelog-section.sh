#!/bin/bash
# Prints one version's notes from CHANGELOG.md, for the GitHub release. Each
# paragraph and list item comes out as one line: GitHub shows a line break in
# release notes as a line break, so wrapped text wouldn't fill the page.
#
#   scripts/changelog-section.sh 0.8.0
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/changelog-section.sh VERSION}"
awk -v v="$v" '
  index($0, "## [" v "]") == 1 { on=1; next }
  on && /^## \[/ { exit }
  on && /^\[[^]]+\]: / { exit }
  on { print }
' CHANGELOG.md | sed -e '/./,$!d' | awk '
  # A line that continues the text above it is joined to it.
  function flush() { if (have) print text; have=0 }
  /^[ \t]*```/ { flush(); print; code=!code; next }
  code { print; next }
  /^[ \t]*$/ { flush(); print ""; next }
  /^[ \t]*([-*+]|[0-9]+[.)])[ \t]/ { flush(); text=$0; have=1; next }
  /^#/ || /^[ \t]*[|>]/ { flush(); print; next }
  have { sub(/^[ \t]+/, ""); text=text " " $0; next }
  { text=$0; have=1 }
  END { flush() }
'
