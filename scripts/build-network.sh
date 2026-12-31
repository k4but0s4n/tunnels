#!/bin/bash
# Builds tunnels-network (network/, a Go program), which connects to a network
# through the openvpn program, as build/tunnels-network. For this computer, or
# on a Mac for ARCHS (arm64 x86_64).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
# Exactly the vendored sources, as in build-receiver.sh.
export CGO_ENABLED=0 GOWORK=off GOFLAGS="-mod=vendor -buildvcs=false"
build() { (cd network && go build -trimpath -ldflags "-s -w -buildid=" -o "../$1" .); }
if [[ $(uname -s) == Darwin ]]; then
  bins=()
  for a in ${ARCHS:-arm64 x86_64}; do
    GOOS=darwin GOARCH=${a/x86_64/amd64} build "build/tunnels-network-$a"
    bins+=("build/tunnels-network-$a")
  done
  lipo -create "${bins[@]}" -output build/tunnels-network
else
  build build/tunnels-network
fi
# Go, gVisor and what gVisor needs.
for m in gvisor.dev/gvisor github.com/google/btree golang.org/x/sys golang.org/x/time; do
  printf '===== %s =====\n\n' "$m"
  cat "network/vendor/$m/LICENSE"
  printf '\n\n'
done > build/LICENSE-Network
echo "Built build/tunnels-network"
