#!/bin/bash
# Runs the whole test suite in Docker, including the end-to-end tests that
# start a real sshd (they edit ~/.ssh/known_hosts, so they only run in a
# throwaway container). Needs Docker.
set -euo pipefail
cd "$(dirname "$0")/.."
# The Tunnels Connect receiver's own tests, and the program itself for the
# tests that use it with the real ssh.
docker run --rm -v "$PWD":/w -w /w golang:1.27@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a \
  bash -c '(cd network && go vet ./... && CGO_ENABLED=0 go test ./...) && cd receiver && go vet ./... && go test -race ./... && cd .. && scripts/build-receiver.sh'
docker build -q -t tunnels-test Tests/docker >/dev/null
# The Linux build removes Package.resolved, which the Mac build needs: put it back.
docker run --rm -e TUNNELS_REAL_SSHD=1 -e TUNNELS_RECEIVER=/w/build/tunnels-receiver -v "$PWD":/w -w /w tunnels-test \
  bash -c 'cp -p Package.resolved /tmp/ && trap "cp -p /tmp/Package.resolved /w/" EXIT
    swift build --build-tests -Xswiftc -suppress-warnings && .build/debug/TunnelsPackageTests.xctest'
