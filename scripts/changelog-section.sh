#!/bin/bash
# Prints one version's notes from CHANGELOG.md, for the GitHub release.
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
' CHANGELOG.md | sed -e '/./,$!d'
