# Tunnels Connect: implementation plan

- **Status:** proposed. Work starts only after the owner approves Gate 1.
- **Design:** [decision record](decision.md), [threat model](threat-model.md)

## Before any code

1. Agree on the four project rules in the
   [decision record](decision.md#project-rules-this-changes), and change those
   pages in the first commit.
2. **Pick up the unreleased work.** `claude/linux-window` changes
   `ControlSocket.swift`, `TunnelManager.swift`, the command and the packages;
   `claude/mac-identity-check` changes how a host's identity is checked. Stages
   A and B use new files and can start from `main`. Stages D and E should start
   after those branches are merged.
3. **Show a picture first.** The project's rule is that a change to the look
   starts with one, in light and dark. The
   [mockups](https://claude.ai/artifact/9iMygtC3KAzZcENb8AYr6i) are waiting for
   the owner's approval, and stage E builds what they approve.

## Where the code goes

| Path | What |
| --- | --- |
| `receiver/` | The Go module: listener, login, pairing, ports, limits, events. `receiver/vendor/` holds its two dependencies. |
| `Sources/TunnelsCore/Connect*.swift` | Model and `connect.json`, invitation, helper messages, connection states, connector |
| `Sources/TunnelsApp/Connect*.swift` | The Incoming page (Tunnels Connect), pairing and approval |
| `Sources/tunnels-cli/Connect.swift` | `tunnels connect …` |
| `Sources/tunnelsd/` | Starts and stops the connector with the service |
| `Sources/TunnelsCore/SSHCommand.swift`, `Supervisor.swift`, `Limits.swift` | The three small changes listed in the decision record |
| `scripts/build-app.sh` | Builds the helper for both processors, joins and signs it with its own entitlements |
| `Tests/`, `receiver/*_test.go` | Tests, including real `ssh` against the real helper |

## Stages

Each stage is a few small commits on a local branch. A stage ends when its
tests and all existing tests pass, the diff has been reviewed and
[status](status.md) is up to date. Nothing is pushed or released without the
owner's go-ahead.

### A. Transport (Gate 2)

- **First, on the Mac:** a signed test helper in the App Sandbox, started by the
  app, listening on `127.0.0.1:8443` with Remote Login off. If the sandbox
  can't work this way, stop and bring the options to the owner.
- Helper: listener, Ed25519 identity from the pipe, login by key, limits before
  login, events, stopping when the app goes away.
- Swift: starts and restarts the helper, pinned identity, no port watch,
  random extra wait.
- **Done when:** a hand-entered key connects from Omarchy; unknown keys and a
  changed receiver identity are refused; a killed app leaves no helper behind.

### B. Pairing and authorization (Gate 3)

- Invitation, approval, `connect.json`, Keychain, revoke, new identity.
- **Done when:** every pairing and revoking test below passes, and a search of
  all logs, arguments and environments finds no token or key.

### C. Forwarding (Gate 4)

- Approved ports, service messages, the "Available" check, takeover of a dead
  session, limits on streams, half-closed connections.
- **Done when:** the forwarding, isolation and hostile-peer tests pass.

### D. Linux connector

- `tunnels connect pair`, `start`, `stop`, `status`, `services`, `logs` and
  `forget`. `devices` belongs to the receiver, so it comes with the Mac.
- Runs in the existing `tunnelsd` user service. No new unit, no root.
- **Done when:** it survives a restart of the service, of the VM and of the
  receiver, and suspend and resume. The packages install as before.

### E. Mac app (Gate 5)

- The Incoming page: receiver, pairing, devices, services, events. An
  SSH service offers **Open in Terminal**, which adds a saved host and checks
  the VM's identity as for any new server.
- **Done when:** the page matches the approved mockup, and with Connect off the
  app opens no port and starts no helper.

### F. Hardening, then acceptance (Gates 6 and 7)

- Fuzzing the helper's inputs, exhaustion, performance, dependency review, and
  a security review in a fresh context that did not write the code.
- The Omarchy test from the brief, first with port 2222 kept. Removing it needs
  the owner's separate go-ahead, then the test is repeated.
- Guides, upgrade and rollback notes, licence notices, list of components.

## Acceptance tests

| Area | Must be shown |
| --- | --- |
| Pairing | Valid works. Wrong, expired, used twice, and five wrong tries fail. A swapped receiver key fails before the token is sent. A refused approval leaves nothing behind. |
| Login | Unknown and revoked keys, passwords and wrong key types are refused. Revoking ends a live session within 1 second. |
| Rights | No shell, command, terminal, SFTP, agent, X11, `-L`, `-D` or socket forwarding. Unapproved ports and `0.0.0.0` are refused. Device A cannot use device B's port. |
| Hostile receiver | A test receiver that opens channels for ports nobody asked for, or for other addresses, reaches nothing. |
| Forwarding | 1 GB each way with matching checksums, also while keys are renewed. 100 of 100 half-closed connections. The limit of streams is enforced and recovers. |
| Reliability | Receiver, connector and network each stopped and started 50 times: no leaked process, port or file descriptor. VM suspended for 10 minutes. Mac asleep and awake. |
| Coexistence | All existing tests pass, with Connect on and off. `tunnels.json` is unchanged byte for byte. |
| Omarchy | The 28 steps in the brief, with Remote Login off and UFW on. |

## Performance limits (proposed)

| Measure | Limit |
| --- | --- |
| Throughput | At least 50% of direct `ssh` on the same machines |
| Added delay per round trip | 2 ms or less |
| Back after the receiver returns | 10 seconds or less after a short outage |
| Helper memory, idle | 40 MB or less |
| Helper and connector processor use, idle | 0.5% or less |

The trial measured 62% to 72% of direct `ssh`, 10 MB of memory after the test
and 4 seconds to come back, on Linux in a container. Those are not Mac results.

## Rollback

Turn Connect off, or install the previous version. It ignores `connect.json`
and `tunnels.json` keeps its format. Port 2222 stays until the owner removes it.

## Open risks

| Risk | Plan |
| --- | --- |
| The App Sandbox may not suit a helper started this way | First task of stage A |
| `127.0.0.1` reached from the VM was shown with `nc`, not with our own signed program | First task of stage A |
| A second language to maintain | The helper stays small: a target of under 1,500 lines without tests |
| Omarchy's `ssh` is updated continuously | The tests run against the newest OpenSSH as well as Ubuntu's |
