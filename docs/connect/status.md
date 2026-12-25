# Tunnels Connect: status and evidence

- **Gate 0, feasibility:** passed for the design. Mac build results are not
  included, see [Not tested](#not-tested).
- **Gate 1, architecture:** waiting for the owner.
- **Production code written:** none.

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
- Mac `astra`; Omarchy `10.0.2.15/24`; gateway `10.0.2.2`; Remote Login off; no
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

## Not tested

- Anything on macOS: the existing Mac build and tests were not run for this
  report, nor was a helper in the App Sandbox, the Mac firewall with our own
  program, or `sshd` without root.
- Omarchy itself. The trial used Ubuntu 26.04's OpenSSH.
- Arm Linux.
- The page for the SwiftNIO report #250 could not be opened. Its title comes
  from a search result; the failure itself was seen in our own trial.
