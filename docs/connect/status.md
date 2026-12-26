# Tunnels Connect: status and evidence

- **Gate 0, feasibility:** passed for the design. Mac build results are not
  included, see [Not tested](#not-tested).
- **Gate 1, architecture:** approved by the owner on 25 December 2026, with the
  Go receiver and the four changed project rules.
- **Gate 2, transport:** passed on 25 December 2026, with the gaps under
  [Not tested](#not-tested). Reported to the owner.
- **Gate 3, pairing and authorization:** passed on 25 December 2026, with the
  gaps under [Open after stage B](#open-after-stage-b).
- **Gate 4, forwarding:** passed on 25 December 2026, on Linux and the Mac, with
  the gaps under [Open after stage C](#open-after-stage-c).
- **Stage D, Linux connector:** built, passes on Linux.
- **Stage E, the Mac app (Gate 5):** the Incoming page is built and passes
  its tests on the Mac. The Linux window has its **Connect to a Mac** page.
  The owner's pairing test is open.
- **Released** in 3.6.0 on the owner's decision, after the independent review and
  before the full acceptance test on Omarchy. Incoming is off until turned on.

## Baseline (2026-12-25)

| | |
| --- | --- |
| Branch and commit | `main` at `06f18ad`, clean |
| Version | 3.5.0 |
| Design branch | `claude/tunnels-connect-design`, local, documents only |
| Mac | macOS 14 or later, Apple silicon and Intel; Xcode 26 to build |
| Linux | x86_64 and arm64; Swift 6.0; glibc 2.35 or later |
| Dependencies | Core, command and `tunnelsd`: none. Mac app: Sparkle 2.11.0, SwiftTerm 1.21.0 |
| Tests on `main` | 444 run, 0 failures, 2 skipped (no zsh or tcsh in the container), including those with a real `sshd` |
| Tests on `claude/linux-window` (`4cb888d`) | 452 run, 0 failures, the same 2 skipped |
| Bar plugin tests | Pass |
| Linux download, x86_64 | Builds, 45.6 MB |
| Security scanning | No dependency scanner is set up in the workflows |

Unreleased branches that overlap, left unchanged: `claude/linux-window` (3.6),
`claude/mac-identity-check` (`dd64df7`) and `claude/separate-releases`
(`d6c6755`).

## Guest to host (owner's evidence)

Provided by the owner, not repeated by us.

- On the Mac: `nc -l 127.0.0.1 8443` printed `TUNNELS_TEST`.
- Omarchy in a virtual machine on a Mac; gateway `10.0.2.2`; Remote Login off; no
  extra port forwarding; no root; UFW unchanged.

**Passed:** the VM can open a TCP connection to an ordinary program on the Mac's
loopback address. It says nothing about encryption, login, forwarding or
readiness for release.

## Trial results

Throwaway receivers in a container, x86_64 Linux, with OpenSSH 10.2 as the
connector and a separate `sshd` as the target.

| Check | Go 0.62.0 | Private `sshd` 10.2 | SwiftNIO SSH 0.15.5 |
| --- | --- | --- | --- |
| Login ends at the target's own `sshd`, its host key checked | Pass | Pass | Pass |
| 200 MB each way, same checksum | Pass | Pass | Pass |
| Transfer while keys are renewed every 20 MB | Pass | Pass | **Fail, both ways** |
| Half-closed connections answered | 40 of 40 | 40 of 40 | **22 of 40** |
| Service port closes when the connector stops | Pass | Pass | Pass |
| Refused: unknown key, password, wrong receiver identity | Pass | Pass | Pass |
| Refused: unapproved port, `0.0.0.0`, port already in use | Pass | Pass | Pass |
| Refused: command, terminal, SFTP, `-L` into the Mac's side | Pass | Pass | Pass |
| Pairing message over standard input | Pass | Not tried | Pass |
| Altered handshakes, no crash | 56,142 | Not tried | 65,726 |
| Post-quantum key exchange, no warning from `ssh` | Yes | Yes | No |
| Through the tunnel, up and down (MB/s) | 200 / 207 | 243 / 259 | 180 / 190 |
| Direct `ssh`, same run (MB/s) | 278 / 335 | 266 / 333 | 235 / 369 |

Speeds are single runs on a shared machine, so treat small differences as
noise. SwiftNIO SSH's development branch of 24 December failed the same two
checks (23 of 40 half-closed). Its forwarding code was adapted from the
library's example.

**With 200 connections at once**, the Go trial answered all 200. With 20 SSH
logins at once, 16 to 19 worked in the detailed runs: the target's `sshd`
logged that it dropped the others under its own `MaxStartups` limit.

**With Tunnels 3.5.0 itself:** the unmodified `tunnelsd` connected to the Go
trial, opened port 2223 and carried an SSH login. After the receiver was killed
and started again, it was back in 4 seconds. This run also showed the two
things the design now handles: the port watch being refused, and a suspended
connector keeping its port.

## Stage A results (2026-12-25)

**On the Mac**, with a throwaway probe and not the receiver itself (macOS 27.2,
Apple silicon, Remote Login off, ad-hoc signed with the hardened runtime):

| Check | Result |
| --- | --- |
| Sandboxed program in a bundle of its own, started by an unsandboxed one over a pipe | Listens on `127.0.0.1:8443` and `:2223`, and clients got answers |
| It reads `.ssh` or Tunnels' folder, writes to the home folder, opens a connection | All denied |
| It starts a shell | Starts, but inside the same sandbox: it could not list `.ssh`. The receiver now also sets its process limit to 0. |
| The starting program killed with `kill -9` | Nothing left behind |
| The same program as a bare file, without a bundle | Crashes at launch, so the receiver ships as `TunnelsReceiver.app` |

**From Omarchy to the real receiver on the Mac**, run by the owner with
`scripts/try-receiver.sh` (sandboxed, ad-hoc signed, `127.0.0.1:8443`):

| Check | Result |
| --- | --- |
| Omarchy's `ssh` to `10.0.2.2:8443` with the approved key | `Authenticated to 10.0.2.2 ([10.0.2.2]:8443) using "publickey"`, and `connected` on the Mac |
| Connector stopped, then started again | `disconnected`, then `connected` as a new session |
| Receiver restarted with another identity | `REMOTE HOST IDENTIFICATION HAS CHANGED`, `Host key verification failed`; no login on the Mac |

The Mac shows every connection from the VM as coming from `127.0.0.1`.

**The receiver and the tests on the Mac** (macOS 27.2, Apple silicon, OpenSSH
10.5, Remote Login off, universal bundle, ad-hoc signed, commit `4e7d079`):

| Check | Result |
| --- | --- |
| The receiver's own tests with the race detector | Pass |
| Swift tests, using the sandboxed bundle | 462 run, 0 failures, 11 skipped: 9 need `TUNNELS_REAL_SSHD=1`, 2 a newer bash |
| Listens on | `127.0.0.1` only |
| Approved key, unknown key | Connected, `Permission denied (publickey)` |
| Starting program killed with `kill -9` during a session | Receiver gone in 0.02 s, port closed |
| Memory, processor when idle | 9 to 12 MB, none measurable over 20 s |
| Identity in arguments or environment | Not found |
| `govulncheck` | No vulnerabilities found |
| `scripts/build-app.sh` | Failed first: its own check of the receiver's entitlements expected them in one order. With the fix, the whole app builds, its signature verifies, and the receiver inside it starts and stops. |

**On Linux**, with the code on the branch:

| Check | Result |
| --- | --- |
| All tests, with real `sshd`, real `ssh` and the real receiver | 464 run, 0 failures, 0 skipped (444 before this work, 20 new) |
| The receiver's own tests with the race detector | Pass, also against OpenSSH 10.2 (without the race detector) |
| Altered input: handshakes 30 s, app messages 20 s | 294,732 and 866,907 tries, no crash |
| Unknown key, other account, password, other key types, certificate, signature by another key | Refused |
| Receiver with another identity | Refused by `ssh` before it offers its key |
| Shell, command, SFTP, `-L`, `-R`, sockets, X11, agent | Refused |
| Removing a key | Ends its session in under 1 second |
| Receiver killed | Started again, and the connector came back by itself |
| App killed while another program holds the pipe | The receiver ends within seconds |
| Identity in arguments, environment or output | Not found |

## Stage B results (2026-12-25)

On Linux, with the real receiver and the real `ssh`:

| Check | Result |
| --- | --- |
| All tests | 487 run, 0 failures, 0 skipped (23 new) |
| The receiver's own tests | Pass with the race detector, and against OpenSSH 10.2 without it |
| Altered pairing messages, 20 s | 873,586 tries, no crash |
| Pair, approve, connect, restart the app, connect again | Pass |
| Invitation used twice, expired, cancelled, replaced, wrong token | Refused, and no key or pairing is left on the connector |
| Five wrong tokens | The invitation closes, and the right token is refused too |
| Receiver with another key | `ssh` stops; the invitation stays open, so the token was not sent |
| Refused by the owner, or either side ends in the middle | Nothing is kept on either side |
| Revoking | The live session ends in under 1 second, also when the change can't be saved. The app then says that it could come back after a restart. |
| New receiver identity | Every computer is locked out and has to pair again |
| Damaged, newer or shared-writable `connect.json` | Nobody is let in |
| Token and identity in settings, activity, arguments, environments | Not found |
| `tunnels connect pair` in a real terminal | The invitation is hidden, the terminal is put back after Ctrl-C, an invitation given as an argument is refused |

On the Mac (macOS 27.2, Apple silicon, commit `6ce5bcc`):

| Check | Result |
| --- | --- |
| The receiver's own tests with the race detector | Pass |
| Swift tests, with the sandboxed bundle | 485 run, 472 passed, 12 skipped, 1 failed: it needed port 8443, which another receiver was using. It passed with another port. The test now picks a free one, checked on Linux with 8443 in use, not yet again on the Mac. |
| `scripts/try-identity.sh`: identity made, read by another run, replaced, removed; the receiver reports the same key | Pass |
| `scripts/release.sh`, a local test build (280) | App and DMG signed with the Developer ID, notarized, stapled, accepted by macOS |
| The receiver in that build | Developer ID, hardened runtime, only the two sandbox rights; it starts, listens on `127.0.0.1` and stops |

The Keychain was unlocked. A locked one was only simulated: the receiver then
doesn't start, and no new identity is made.

### Open after stage B

- A pairing made with `tunnels connect pair` does not count toward
  `tunnelsd`'s login limit yet (stage D). It makes one login each time it is run.
- The app has no page for any of this yet (stage E).

## Stage C results (2026-12-25)

On Linux, with the real receiver, `ssh` and `sshd`:

| Check | Result |
| --- | --- |
| All tests | 489 run, 0 failures, 0 skipped |
| The receiver's own tests | Pass with the race detector; against OpenSSH 10.2, 9 runs in a row under load |
| Altered app messages, 20 s | 648,690 tries, no crash |
| Pair, approve one of three services, reach it from the Mac's side | Pass. The refused service was never contacted. |
| SSH login through the tunnel, the target's own host key checked | Pass |
| 200 MB each way, same checksum | Pass. 212 and 187 MB/s, and 321 and 288 without the tunnel (one run, shared machine) |
| 20 SSH logins at once | 20 worked |
| Another port, address, or another computer's port | Refused |
| Port used by another program, on `127.0.0.1` or on all addresses | Refused, not taken over |
| One port taken away | Closes with its connections; the other port goes on |
| Revoking | Port closed after 2.4 ms, connections through it ended |
| Suspended connector logs in again | Its port is free for the new session, 20 times in a row |
| Connector that never answers, more than 32 connections | The visitor is let go in time, and what is over the limit is refused |
| Memory | 6 MB when idle, 12 MB at most in the runs above |

On the Mac (macOS 27.2, Apple silicon, commit `634a2c1`):

| Check | Result |
| --- | --- |
| The receiver's own tests with the race detector, twice | 90 passes, none failed or skipped |
| Swift tests, with the sandboxed bundle | 487 run, 475 passed, 0 failed, 12 skipped (they need `/proc`, a test `sshd` or a newer `bash`) |
| Port used by another program on `0.0.0.0`, `[::]` (both kinds) or `127.0.0.1` | Refused each time, and that program kept its visitors |
| Listening address, with `lsof` | `127.0.0.1` only |

**Gate 4 passed**, on both systems.

With Omarchy itself (owner's output, 25 December 2026, commit `634a2c1`): its
`ssh` logged in to the receiver at `10.0.2.2:8443` with the test key, port 2223
opened on the Mac, and Omarchy's SSH server answered through it (`available`,
`speaks: ssh`). The output does not show a login through port 2223.

### Open after stage C

- A connection that is cut off looks to the visitor like one that ended, as
  with `ssh` itself. SSH and TLS notice; plain protocols may not.
- Programs that connect to `localhost` try the IPv6 address `::1` first, where
  another local program could listen. Tunnels shows `127.0.0.1` for this reason.

## Stage D results (2026-12-25)

`tunnelsd` keeps the connections to paired Macs with the supervisor that runs
the other tunnels, so they share its login limit, waits and clean-up. New
commands: `tunnels connect status`, `services`, `start`, `stop`, `logs`.

On Linux, with the real `tunnelsd`, `tunnels`, `ssh` and receiver:

| Check | Result |
| --- | --- |
| Swift tests | 491 run, 1 failed: it expected the older words for a refused key. Corrected; its class and the three others about Connect then passed. |
| The receiver's own tests | Pass with the race detector and against OpenSSH 10.2 |
| Altered offers, 20 s | 327,739 tries, no crash |
| Pairing, then the background service connects | Reached after 0.1 s |
| The Mac's owner picks another port | Reached there after 0.1 s, no new pairing |
| A service offered later | Nothing opens until it is allowed |
| News that names a service not offered here | Ignored |
| `tunnelsd` killed | No `ssh` left behind; reached 0.2 s after it starts again |
| Receiver killed | Reached again after 5 s |
| `stop`, then a restart of the service | Stays stopped until `start` |
| `tunnelsd` and `ssh` frozen, as in a suspended computer | The receiver lets go after 45 s and the port closes; reached 6 s after waking |
| Revoked on the Mac | Stops after two refused logins and says to pair again |
| Forgotten | No key left. The invitation is in no file and no log. |
| A connected computer that stops reading | The app is still answered, and revoking takes effect within 1 s |
| Package | The `.deb` and the download build with the same files as before; the `.deb` installs, runs and is removed on Ubuntu 26.04 |
The first run of the Go tests failed once in a new test: the test itself threw
away an event that came early. It was replaced by a stricter one.

### Open after stage D

- The login that `tunnels connect pair` makes is not in `tunnelsd`'s count.
  (Since 4.0 it is.)
- A port changed more than about 10 times in 10 minutes waits for the login
  limit.
- Freezing the processes stands in for a real suspended VM, which is part of
  the Omarchy acceptance.
- The real systemd service was not run, only `tunnelsd` itself.
- The Linux window has no page for this yet (stage E).

## Stage E so far (2026-12-25)

On Linux: 498 tests run, 0 failures, 0 skipped. They cover what the page shows
and proposes, not the page itself, and that nothing runs while Connect is off:
no receiver, no port, no key and no file.

On the Mac (macOS 27.2, Apple silicon, commit `e7527fd`): the app compiled as
written; one new test needed a fix to compile. Swift: 496 run, 484 passed, 0
failed, 12 skipped. The receiver's own tests: 48 of 49 passed; one needed port
2223, which the owner's receiver was using, and passed with another port. It
now picks a free one. Build 287: app and DMG notarized, stapled, accepted; the
receiver has the hardened runtime and only its two sandbox rights.

Differences from the approved mockup:

- No **Disconnect** button. The other computer would connect again at once.
  Turning its services off, or **Revoke**, does what the button promised.
- Addresses say `127.0.0.1` instead of `localhost`, for the reason given under
  stage C.

### With the 3.6 work, and the Linux window's page

- Linux: 533 tests run, 0 failures, 1 skipped (`FileSessionTests.testNotAllowed`
  can't run as root). Go tests pass with `-race`.
- Mac, the same merge made there (`a41499c`): Swift 529 run, 517 passed, 0
  failed, 12 skipped; Go 49 of 49. Build 313: app and DMG notarized, stapled,
  accepted. It lacks the Linux page's additions to the core, which the Mac app
  does not use.
- The page was clicked through on a virtual screen with the real `tunnelsd` and
  the real receiver: a wrong invitation, pairing, the key to compare, a service
  off (not reachable after 0.05 s) and on, adding one, another machine only
  after a tick, the connection off and on, a revoked computer, and closing the
  dialog while the Mac decides (no ssh and no new key left). The invitation was
  in no process list, file or log.
- Each switch of a service costs one login of the 10 in 10 minutes. Off works at
  once, also when none is left; on then waits.
- A service that is off here stays in this computer's list (`off` in
  `connect.json`) and is not offered to the Mac.

## Independent security review (2026-12-25)

A fresh reviewer who had not worked on it read the code at `5a51c9e` and tried
attacks on the receiver. Nothing critical or high. No way was found past the
login, the pairing approval, the port list or the loopback binding.

| Finding | | Now |
| --- | --- | --- |
| A paired computer could keep the receiver and its port alive with requests nobody read | Medium | Fixed, with a test that failed before |
| The promised warning about a copied key was missing | Medium | Fixed: a notice at the computer on the Incoming page |
| The same for logins as `pair`: memory was not given back | Low | Fixed, tested |
| Second logins with one key could pile up | Low | Fixed, tested: one waits, the rest are refused |
| A session opened during the approval was shown as not connected | Low | Fixed |
| A Mac could make `tunnelsd` keep an endless line in memory | Low | Fixed, tested: a line is cut at 64 KB |
| Many reconnects pushed your own actions out of the activity list | Low | Fixed, tested |
| The approval did not say that every program here can use the ports | Low | Fixed |
| Strangers who can reach the receiver can fill its login slots, or close an invitation with wrong tokens | Low | Accepted: it gives no access, and by default only this Mac and its virtual machines can reach it |

The app showed the fingerprint that the receiver computed. Since 4.0 it computes
it itself.

## Any two computers (4.0 work, 2026-12-26)

"Connect to a Mac" became **Connect**: two Linux computers, two Macs, or one of
each. The design is in [Any two computers](any-two-computers.md). What is above
is how it was when only a Mac could be used.

- Receiver on Linux: locked in with seccomp and Landlock before it reads
  anything. Tests try what a receiver that was taken over would try, once free
  and once locked in, on x86_64 and ARM.
- Two Linux homes were paired with the real programs: wrong characters are asked
  for again, the web server and SSH answer through the ports, and `deny`, a
  restart and `receive off` hold.
- The window's page was clicked through on a virtual screen, both directions.

### On real computers

A Mac using a Linux computer (ARM, in a virtual machine with QEMU's own
network), all through the windows: pairing and a terminal, a web app that
listens only on the Linux computer, turning a service off and on, restarting
the app and the Linux computer, revoking, the log-in window for a first
terminal, and the Mac's notification for a new service. All passed.

Not yet run on real computers: a Linux computer using a Mac, two Macs, and two
separate machines across a network with a firewall between them.

### Independent security review

A fresh reviewer read the change at `9de23a3` and tried to break it, with probes
run inside the locked-in receiver. Nothing critical or high, and no way out of
the receiver was found.

| Finding | | Now |
| --- | --- | --- |
| An approval named only a number, which starts over with the receiver. An old prompt could approve another computer | Medium | Fixed, tested: it names the whole request, with the key |
| A service turned off during `services --add` came back | Low | Fixed, tested: each change is made to the list as it is then |
| A port could start to lead to another computer while a pairing waited; `127.1` and `0.0.0.0` were not seen as this computer | Low | Fixed, tested |
| The login of a pairing was not counted | Low | Fixed, tested: `tunnelsd` or the app counts it, and says when to wait |
| The app believed the receiver's fingerprint | Low | Fixed, tested: it works it out from the key |
| The receiver could set any socket option, use Multipath TCP, and make threads with other flags | Low | Fixed, tested |
| An open file that slipped into the receiver stayed usable | Low | Fixed, tested: closed at the start |
| `invite` showed the characters it asked for | Low | Fixed |
| `tunnelsd` did not check whose receiver it starts | Low | Fixed, tested |
| A name such as `--hint=…` could be read as an option of `notify-send` | Info | Fixed |
| Two `tunnelsd` with one folder could write over each other | Info | Accepted: the second one refuses to start unless the first one's socket was removed |

## Not tested

- The Intel half of the receiver: built and signed, never run.
- The receiver's limit on starting programs, on its own. The sandbox was shown.
- The changed workflow has not run.
- The Mac firewall with our own program, or `sshd` without root.
- Omarchy itself. The trial used Ubuntu 26.04's OpenSSH.
- Connect between two real computers, on Linux or on a Mac, since the 4.0 change.
- A real firewall, and kernels without Landlock.
- The page for the SwiftNIO report #250 could not be opened. Its title comes
  from a search result; the failure itself was seen in our own trial.
