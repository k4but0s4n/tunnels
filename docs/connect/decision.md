# Tunnels Connect: architecture decision record

- **Status:** approved by the owner on 25 December 2026. Being built in stages.
- **Date:** 2026-12-25
- **Based on:** `main` at `06f18ad` (3.5.0)
- **See also:** [threat model](threat-model.md), [implementation plan](implementation-plan.md), [status and evidence](status.md)

## Decision

1. **The transport is SSH.** The connector is the `ssh` that Tunnels already
   runs and supervises, with a reverse forward (`-R`).
2. **The receiver is a small separate program in the Mac app,
   `tunnels-receiver`, written in Go on `golang.org/x/crypto/ssh`.** It can
   accept paired devices and open approved ports. It has no code for a shell,
   commands, files or outgoing connections.
3. **It listens on `127.0.0.1` by default.** The owner's test showed that the
   Omarchy VM reaches that address through its gateway, `10.0.2.2`.
4. **Pairing** uses an invitation that works once and expires, carries the
   receiver's full public key, and needs approval on the Mac.

The Linux side therefore gets no new network code and no new dependency. The
released `tunnelsd` 3.5.0, unmodified, already held a reverse tunnel to a trial
receiver and came back 4 seconds after the receiver restarted.

### Who it is for

Connect is a general feature, not an Omarchy one. Any Linux computer that
Tunnels supports can be a connector if it can reach the Mac: a virtual machine,
a home server or a cloud server. It can offer any TCP service. Omarchy is the
first acceptance test and the example on this page; nothing in the code may
depend on it or on `10.0.2.2`. In the first version the Mac receives and Linux
connects. Version 4 adds the other ways round: see
[Connect between any two computers](any-two-computers.md).

## How it fits together

```mermaid
flowchart LR
  subgraph VM["Omarchy VM"]
    D["tunnelsd<br/>(existing supervisor)"] --> S["/usr/bin/ssh -N -R"]
    T["sshd 127.0.0.1:22<br/>(4) destination"]
    S --> T
  end
  subgraph MAC["Mac"]
    A["Tunnels app<br/>pairing, approvals, Keychain"] <-->|"private pipe"| R["tunnels-receiver<br/>own process, sandboxed"]
    L["127.0.0.1:2223<br/>(3) service port"]
    R --> L
    C["Tunnels terminal and Files,<br/>or any ssh client"] --> L
  end
  S ==>|"(2) outgoing, encrypted<br/>10.0.2.2:8443"| R
```

| # | Endpoint | Where | Default |
| --- | --- | --- | --- |
| 1 | Receiver transport listener | Mac, `tunnels-receiver` | `127.0.0.1:8443` |
| 2 | Connector's outgoing connection | Linux, `ssh` | the address and port in the pairing, for example `10.0.2.2:8443` |
| 3 | Forwarded service port | Mac, `tunnels-receiver` | `127.0.0.1:2223` |
| 4 | Destination service | Linux | `127.0.0.1:22` |

An SSH session to port 2223 is encrypted from the Mac's `ssh` client to the
VM's `sshd`. It travels inside the transport's own encryption. The receiver
sees only ciphertext, and the VM's own host key is what the client checks.

### Trust boundaries

- **Network to receiver.** Everything before login is hostile input.
- **Paired connector to receiver.** Authenticated, still not trusted: it gets
  only the ports the owner approved for that key.
- **Receiver process to app.** The app treats the receiver's messages as
  untrusted text and checks each one against its own list.
- **Receiver to connector.** The connector chooses the destinations. A hostile
  receiver can use the services it was given and nothing else.
- **Local programs to port 2223.** Any program or user on the Mac can connect
  to a loopback port. The service's own login protects it.

## Options compared

Each trial receiver was throwaway code, run against OpenSSH 10.2 as the
connector. [Status](status.md#trial-results) has every check.

| | Go helper (chosen) | A. SwiftNIO SSH | A2. macOS's own `sshd`, private copy | B. TLS + multiplexing | C. WebSocket | D. QUIC | E. Ready-made tool |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Fits the brief | Yes | Yes | **No**: needs the OS's SSH server program | Yes | Yes | Yes | Partly |
| New code on Linux | None | None | None | A new client | A new client | A new client | A second program |
| Shell or files possible | No such code | No such code | Blocked by settings | No such code | No such code | No such code | Depends on the tool |
| Trial result | All transport checks passed | **Failed two** | All transport checks passed, on Linux | Not tried | Not tried | Not tried | Not tried |
| Post-quantum key exchange | Yes | No | Yes | Depends on library | Depends on library | Depends on library | Varies |
| New dependencies | Go toolchain, `x/crypto`, `x/sys` | 6 packages besides itself | None | TLS and multiplexer on both sides | As B, plus HTTP | QUIC stack on both sides | A whole product |
| Licence | BSD-3-Clause | Apache-2.0 | Part of macOS | Apache-2.0 (Swift) | Apache-2.0 (Swift) | Varies | Apache-2.0 or MIT |

### Why not SwiftNIO SSH

It was the natural first choice: Swift, by Apple, no second language. Three
things rule it out today:

- **It loses data when session keys are renewed.** With `ssh` renewing its keys
  every 20 MB, a transfer broke in both directions, on 0.15.5 and on the
  development branch of 24 December. Upstream has a report with the same
  symptom, titled "Channel data written during a peer-initiated rekey is
  silently dropped"
  ([#250](https://github.com/apple/swift-nio-ssh/issues/250)). With AES-GCM,
  `ssh` renews keys only after about 64 GB, so it would be rare and hard to
  diagnose.
- **Closing one direction of a connection was unreliable:** 22 of 40 tries
  worked, against 40 of 40 for the other two. The connecting code came from the
  library's own example, with changes, so some of this may be the example's
  fault and not the library's.
- **It had a critical memory flaw this year.** CVE-2026-43798 (CVSS 9.8) let an
  unauthenticated attacker write past a buffer; it is fixed in 0.14.1
  ([record](https://app.opencve.io/cve/CVE-2026-43798)).

It is worth another look if those are fixed: only the receiver would change.

### Why not macOS's own `sshd`

A private copy, run without root on its own port, passed every transport
check. It adds no dependency, and Apple patches it. It was not chosen because:

- the brief says that the Mac must not need an operating-system SSH server;
- it is a program whose job is to give out shells, and only settings would stop
  it. One wrong line would be a shell on the Mac;
- pairing, device names and live status would have to be built around its
  config files and log text;
- nobody has yet tested it on the Mac without root and with Remote Login off.

It is the fallback if a second language in the repository is unacceptable. That
needs the owner to waive the line in the brief.

### Why not B, C or D

SSH already provides mutual authentication, streams, flow control and port
forwarding, and `ssh` is on every machine that Tunnels supports. TLS,
WebSocket and QUIC would each need our own rules for opening streams and
registering services, written for both platforms. That is the custom protocol
work the brief asks to avoid. WebSocket helps only behind proxies that block
everything but HTTP. QUIC needs UDP, which the owner's test does not cover.

### Why not a ready-made tool

- **chisel** is the closest match and uses the same Go SSH library, but
  CVE-2026-48113 let a logged-in client get past its access list
  ([record](https://osv.dev/vulnerability/CVE-2026-48113), fixed in 1.11.5).
  That access list is the very control we need.
- **frp** and **rathole** are general proxies with their own protocols and
  their own config, and do far more than this feature should be able to do.

## Dependencies

| | Used for | Notes |
| --- | --- | --- |
| Go 1.27 | Building the helper | Needs macOS 13 or later ([notes](https://go.dev/doc/go1.27)); Tunnels needs 14. Not on the user's machine. |
| `golang.org/x/crypto` v0.62.0 | SSH | By the Go team, BSD-3-Clause. |
| `golang.org/x/sys` v0.51.0 | Used by the above | Same. |

**Its record is not spotless.** One release, v0.52.0 in May 2026, fixed
[13 issues](https://openwall.com/lists/oss-security/2026/05/22/6), and v0.56.0
fixed two more in the SSH code. Most are denial of service. Go is memory-safe,
so this class of bug tends to stop the helper, not hand over the Mac.
The design assumes there will be more:

- the helper is its own process, so a crash never takes tunnels or the app down;
- certificates, agent, RSA, DSA and password code paths are not enabled;
- `govulncheck` runs on every push and weekly, and the source is vendored with
  checksums.

**Size:** the trial program is 4.1 MB for Apple silicon and 4.3 MB for Intel.
The Linux downloads do not change.

## What is reused

| Existing part | Use in Connect |
| --- | --- |
| `Supervisor`, `Launcher`, `Limits`, `FailureClassifier` | The connector's whole life: start, reconnect, login limit, sleep, network changes |
| `SSHCommandBuilder` | The connector's `ssh` arguments, plus a pinned receiver identity |
| `tunnelsd`, its systemd user unit and `Watchers.swift` | Background running on Linux |
| `ControlSocket` | `tunnels connect …` talks to the service |
| `HostKeys`, `TrustView`, and `IdentityStop` from `claude/mac-identity-check` | Checking the VM's own identity on port 2223 |
| `SavedHost`, the terminal and Files | Using the VM: Connect adds a saved host for `127.0.0.1:2223` |
| `AppPaths.writePrivate`, Keychain code, `SafeText`, `Wording` | Storage, secrets, untrusted names, wording |

### Changes needed in existing code

1. **Turn off the port watch for connectors.** Tunnels runs a command over
   each open connection every 30 seconds to list ports. The trial receiver
   refused it, correctly, and it filled the log with errors.
2. **A pinned identity per connection:** `HostKeyAlias` and a separate
   `UserKnownHostsFile`, so the receiver's identity does not depend on its
   address and never mixes with `~/.ssh/known_hosts`.
3. **Random extra wait** before a connector reconnects (up to 20%, only ever
   longer). `Backoff` has none today.

## Sequences

### Pairing

```mermaid
sequenceDiagram
  participant U as Owner
  participant M as Mac app
  participant R as tunnels-receiver
  participant C as Connector (Linux)
  U->>M: Pair a computer
  M->>R: Open pairing for 10 minutes (token, over the private pipe)
  R->>R: Keeps only the token's hash
  M->>U: Invitation: address, port, receiver public key, token
  U->>C: tunnels connect pair, paste (not shown, not an argument)
  C->>U: Shows the receiver's fingerprint and address
  C->>C: Makes its own Ed25519 key, pins the receiver's key
  C->>R: ssh as "pair" (receiver's key must match, connector proves its key)
  C->>R: Token, computer name, services offered
  R->>R: Compares in constant time, burns the token
  R->>M: Pending: key fingerprint, name, services
  M->>U: Approve? Same fingerprint as on the other screen?
  U->>M: Approve, choose the local ports
  M->>R: Allow this key, these ports
  R->>C: Approved, with the ports
  C->>C: Saves the pairing
  C->>R: Saved
  R->>M: Paired: the app saves it too
  R->>C: Done
```

- Both sides keep the pairing only when the other one has it too. If either
  ends in between, the app takes the key off the list again, and the connector
  removes its key.
- The receiver enforces the 10 minutes. The invitation carries no end time,
  which could only disagree with it.
- The token is 128 random bits. It works once, for 10 minutes, and five wrong
  ones close the invitation. It is never the lasting credential.
- The `pair` login exists only while an invitation is open, can send one
  message of at most 4 KB, and can open no port.
- The invitation asks which address the other computer uses. The Mac cannot
  know that `10.0.2.2` is itself as the VM sees it.

### Connecting and registering services

1. The connector logs in as `connect` with its key and requests its ports with
   `-R 127.0.0.1:2223:127.0.0.1:22`.
2. The receiver checks the key, then each address and port against what the
   owner approved for that key. Anything else is refused, and `ssh` stops
   (`ExitOnForwardFailure=yes`).
3. Over the same connection, the connector says what it offers, and the
   receiver answers which services are approved and on which ports, again
   each time that changes. It costs no login. The connector's `ssh` runs the
   command `tunnels-connect-services <offer>` for it. The receiver allows that
   one command once per connection and starts no program for it.
   - The news can only move or withdraw a service that the connector offers
     itself. Anything else in it is ignored, so a taken-over Mac can't reach
     more of the Linux computer.
   - A service offered later opens nothing until the Mac's owner allows it. A
     "no" is remembered, so it isn't asked again.
   - A changed port means one new login.
4. The receiver opens one test connection per service. For SSH it waits for the
   server's greeting. Only then does the app say **Available**.
5. A port that any program already listens on is refused, also when that
   program listens on all addresses. macOS would allow the second case and
   send that program's visitors to Tunnels.

**The receiver cannot see the destination.** SSH sends it only the listening
address. The destination shown on the Mac is what the connector says it is; the
connector enforces it, because its own `ssh` command names it. The UI will say
"as reported by Omarchy".

### Reconnecting

- The connector uses the existing waits (5 s up to 3 min) and login limit: 10
  logins in 10 minutes for a private address, 3 for a public one.
- Open sessions end when the transport drops, and the app says so. New ones
  work after it reconnects.
- **A suspended VM leaves a dead session holding port 2223.** The trial showed
  this: the same device could not log in again. When a paired key logs in
  twice, the receiver checks the old session for 3 seconds. No answer: the old
  one is closed. An answer: the new one is refused and the owner is told that
  two machines may be using one identity.

### Failures

| What happens | What the person sees | What Tunnels does |
| --- | --- | --- |
| Receiver port in use | Which program holds it, if known | Doesn't start; never tries another address |
| Service port in use | The same, on that service | That service stays off |
| Receiver identity changed | "This is not the receiver you paired with" | Stops for good; needs pairing again |
| Key revoked or unknown | "The Mac no longer accepts this computer" | Stops after 2 refusals, as today |
| Destination down | "Omarchy is connected, but nothing answers on port 22" | Keeps the connection |
| Helper crashes | "Receiver restarted" | Restarts it with growing waits; tunnels are untouched |

## Credentials

| Credential | Kept in | Made | Replaced | Removed |
| --- | --- | --- | --- | --- |
| Receiver identity (Ed25519) | Mac login Keychain, not synced; passed to the helper over the pipe | First time the receiver is turned on | **New identity…**: every device must pair again | Removing Connect |
| Connector identity (Ed25519) | `~/.config/tunnels/connect/`, mode 600 | At pairing | Pair again; the old key is revoked | `tunnels connect forget` |
| Pairing token | The invitation, in the app's memory while shown and on the clipboard; the receiver keeps a hash | Per invitation | Never reused | Used, expired, cancelled or app quit |
| Approved devices | `connect.json`, mode 600: public keys, names, ports | On approval | | **Revoke** closes the live session at once |

The connector key has no passphrase, because it must work before anyone unlocks
a keyring. Whoever can read the Linux user's files can use it, and it opens
only the approved ports on the Mac. A Mac Keychain item can be unavailable
while the Mac is locked after a restart; the receiver then waits.

## Binding

- The transport listener takes one exact address. `127.0.0.1` is the default.
- Another address is a deliberate choice with a warning that names who can
  reach it. `0.0.0.0` and `::` need a second confirmation.
- If an address cannot be used, the receiver does not start. It never falls
  back to a wider one.
- Service ports are `127.0.0.1` only in the first version. IPv6 `::1` can be
  chosen; it is a separate listener, never an automatic extra.

## Storage and compatibility

- Everything new is in a new `connect.json` with its own version number.
  `tunnels.json` stays at version 2, so an older Tunnels still reads it.
- Connect is off by default. An update opens no port.
- Rolling back means installing the older version: it ignores `connect.json`.

## Project rules this changes

These are the owner's rules, so the owner has to agree to change them:

1. **"Client only, no server"** (CONTRIBUTING, ROADMAP, privacy page). The
   receiver is a server on the user's own Mac. Still no server run by the
   project, no account and no telemetry.
2. **"No new third-party dependencies"** (CONTRIBUTING). One Go module and a
   second language, for the Mac app only.
3. **"The app never stores a key"** (CONTRIBUTING). Connect makes and keeps two
   identities of its own. There is a precedent: `relay_ed25519`, for sharing
   through a relay. It never touches the user's keys.
4. **"Audit logs" are out of scope** (ROADMAP). Connect keeps a local list of
   security events, like a tunnel's event list today. It is not sent anywhere.

## Limits

The connector must be able to reach the receiver. Connect does not get through
a NAT or CGNAT in front of the Mac, and has no relay and no hole punching.
UDP is not forwarded.
