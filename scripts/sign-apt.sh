#!/bin/bash
# Signs the APT repository for a release with the repository key, which stays
# on your own computer, and publishes it on GitHub Pages:
#
#   scripts/sign-apt.sh 3.5.0
#
# Run scripts/sign-linux.sh first: only packages with a good release signature
# go in. The repository holds this release and the one before it. Needs gh,
# logged in, and gpg. See docs/releasing.md ("The APT repository").
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/sign-apt.sh VERSION}"
[[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Not a version: $v" >&2; exit 2; }
repo=k4but0s4n/tunnels
key=packaging/apt/tunnels.asc
[ -f "$key" ] || { echo "No public key at $key. See docs/releasing.md." >&2; exit 1; }
trusted=$(sed -n 's/^release_key="\(.*\)"$/\1/p' linux/get.sh)
[ -n "$trusted" ] || { echo "linux/get.sh has no release key yet. See docs/releasing.md." >&2; exit 1; }
fingerprint=$(gpg --batch --with-colons --show-keys "$key" | awk -F: '$1 == "fpr" { print $10; exit }')
gpg --batch --list-secret-keys "$fingerprint" >/dev/null 2>&1 ||
  { echo "The repository's secret key ($fingerprint) isn't in this computer's gpg." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/debs" "$tmp/site"
printf 'release@tunnels %s\n' "$trusted" >"$tmp/signers"

# The full release before this one that has signed packages, if any.
signed=$(gh api "repos/$repo/releases?per_page=30" --jq '.[] | select(.draft or .prerelease | not)
  | select([.assets[].name | select(test("^tunnels_.*\\.deb\\.sig$"))] | length == 2) | .tag_name[1:]')
before=$(printf '%s\n' "$signed" "$v" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n -u |
  awk -v v="$v" '$0 == v { print last; exit } { last = $0 }')

for version in $v $before; do
  # The window has a package of its own since 3.6.
  packages=$(gh release view "v$version" --repo "$repo" --json assets --jq '[.assets[].name | select(endswith("_amd64.deb")) | sub("_.*"; "")] | unique | .[]')
  [[ $packages == tunnels || $packages == $'tunnels\ntunnels-app' ]] || { echo "Unexpected packages in v$version: $packages" >&2; exit 1; }
  for f in $(for p in $packages; do echo "${p}_$version-1_amd64.deb ${p}_$version-1_arm64.deb"; done); do
    gh release download "v$version" --repo "$repo" --dir "$tmp/debs" --pattern "$f" --pattern "$f.sig"
    [ -f "$tmp/debs/$f.sig" ] || { echo "$f isn't signed yet: run scripts/sign-linux.sh $version first." >&2; exit 1; }
    ssh-keygen -Y verify -f "$tmp/signers" -I release@tunnels -n tunnels-release -s "$tmp/debs/$f.sig" <"$tmp/debs/$f" >/dev/null ||
      { echo "$f has no good release signature." >&2; exit 1; }
  done
done

python3 scripts/apt-index.py make "$tmp/site" "$tmp"/debs/*.deb
d="$tmp/site/dists/stable"
echo "Signing the repository with ${before:+$before and }$v. gpg asks for the repository key's passphrase."
GPG_TTY=$(tty) || true # where gpg asks
export GPG_TTY
gpg --local-user "$fingerprint!" --digest-algo SHA512 --clearsign --output "$d/InRelease" "$d/Release"
gpg --local-user "$fingerprint!" --digest-algo SHA512 --armor --detach-sign --output "$d/Release.gpg" "$d/Release"
out="$tmp/apt-dists-$v.tar"
tar -cf "$out" -C "$tmp/site" dists
# The same checks as the workflow, before anything leaves this computer.
scripts/apt-site.sh "$out" "$tmp/debs" "$tmp/checked"

gh release upload "v$v" --clobber --repo "$repo" "$out"
gh workflow run apt-repository.yml --repo "$repo" --field "version=$v"
echo "Signed. GitHub is publishing it: https://github.com/$repo/actions/workflows/apt-repository.yml"
