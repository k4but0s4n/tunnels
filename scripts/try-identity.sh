#!/bin/bash
# Checks the receiver's identity in the Mac Keychain, with an item of its own
# that is removed again: Tunnels' item and settings are not touched.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname)" = Darwin ] || { echo "This check is for the Mac." >&2; exit 1; }

swift build --product tunnels-cli
bin=$(swift build --show-bin-path)
work=$(mktemp -d)
service="Tunnels Connect test $(uuidgen)"
trap 'security delete-generic-password -s "$service" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

ARCHS="$(uname -m)" scripts/build-receiver.sh "$work/TunnelsReceiver.app"
codesign --force --options runtime --timestamp=none --entitlements Resources/Receiver.entitlements \
  --sign - "$work/TunnelsReceiver.app"

cat > "$work/main.swift" <<'SWIFT'
import Foundation
import TunnelsCore

func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "WRONG \(what)")
    if !ok { exit(1) }
}
func wait(_ what: String, _ ok: () -> Bool) {
    let end = Date().addingTimeInterval(10)
    while !ok() && Date() < end { usleep(20_000) }
    check(ok(), what)
}

let a = CommandLine.arguments, store = KeychainIdentityStore(service: a[2])
switch a[1] {
case "make":
    check(try store.load() == nil, "nothing there at first")
    let one = try store.create()
    check(try store.load() == one, "reads back what it made")
    let two = try store.create()
    check(two != one, "a new one is another one")
    check(try store.load() == two, "and takes the old one's place")
    print("key   \(two.publicKey ?? "")")
case "again":
    let i = try store.load()
    check(i?.publicKey == a[3], "another run reads the same one")
    check(!"\(i!) \(String(reflecting: i!))".contains(i!.seed.bytes.base64EncodedString()), "it is not printed")
    let mac = Incoming(program: a[4], identities: store, macName: "Test", directory: URL(fileURLWithPath: a[5]))
    try mac.setAddress("127.0.0.1", port: 18443)
    try mac.turnOn()
    func key() -> String? { if case .listening(_, let k) = mac.snapshot.receiver { return k }; return nil }
    wait("the receiver starts with it and reports the same key") { key() == a[3] }
    try mac.newIdentity()
    wait("a new identity: the receiver reports another key") { key() != nil && key() != a[3] }
    mac.shutdown()
default:
    try store.remove()
    check(try store.load() == nil, "removed")
    try store.remove()
    check(true, "removing twice is no error")
}
SWIFT
swiftc -swift-version 5 -I "$bin/Modules" -o "$work/check" "$work/main.swift" \
    Sources/TunnelsApp/ConnectIdentity.swift "$bin"/TunnelsCore.build/*.o

key=$("$work/check" make "$service" | tee /dev/stderr | sed -n 's/^key   //p')
echo "--    what the Keychain shows about it (no secret):"
security find-generic-password -s "$service" | grep -E '"(svce|acct|labl|sync)"|0x00000007' || true
"$work/check" again "$service" "$key" "$work/TunnelsReceiver.app/Contents/MacOS/tunnels-receiver" "$work/settings"
if grep -rqE "seed|identity" "$work/settings/connect.json"; then echo "WRONG connect.json mentions the identity"; exit 1; fi
"$work/check" remove "$service"
