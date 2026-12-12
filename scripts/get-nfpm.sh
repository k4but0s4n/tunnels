#!/bin/bash
# Downloads a pinned nfpm (the .deb/.rpm packager) to build/tools and checks
# its SHA-256 against the values below, from nfpm's checksums.txt. Prints the
# folder to put in PATH. To update: change the version and both checksums.
set -euo pipefail
cd "$(dirname "$0")/.."

version=2.43.0
case $(uname -m) in
x86_64) arch=x86_64 sum=a80d5f724ed70b192ffa8a2bde469c013cef559c8afa3441eb51dd9a918beb6b ;;
aarch64) arch=arm64 sum=cfafa3bee852c45a52f2ebbfb063d715235f934d082dc64301a1b9957f3a4032 ;;
*) echo "No nfpm for $(uname -m)" >&2; exit 1 ;;
esac

dir=build/tools
mkdir -p "$dir"
tarball="$dir/nfpm_${version}_Linux_$arch.tar.gz"
if [[ ! -x $dir/nfpm ]] || ! "$dir/nfpm" --version 2>/dev/null | grep -q "$version"; then
  curl -fsSL -o "$tarball" "https://github.com/goreleaser/nfpm/releases/download/v$version/nfpm_${version}_Linux_$arch.tar.gz"
  echo "$sum  $tarball" | sha256sum -c --quiet
  tar -xzf "$tarball" -C "$dir" nfpm
  rm -f "$tarball"
fi
echo "$PWD/$dir"
