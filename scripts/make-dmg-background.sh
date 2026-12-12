#!/bin/bash
# Renders the DMG window background (scripts/make-dmg-background.swift) and
# joins the 1x and 2x images into Resources/DMG/background.tiff, which
# release.sh puts in the DMG.
set -euo pipefail
cd "$(dirname "$0")/.."
swift scripts/make-dmg-background.swift Resources/DMG
tiffutil -cathidpicheck Resources/DMG/background.png Resources/DMG/background@2x.png -out Resources/DMG/background.tiff
echo "Wrote Resources/DMG/background.tiff"
