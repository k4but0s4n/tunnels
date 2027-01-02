# Tunnels Connect: threat model

- **Status:** built. What was tried is in [status and evidence](status.md).
- Version 4 lets Linux receive and a Mac connect out. "The Mac" below is then the
  computer that receives, whichever system it runs; what differs on Linux is in
  [Connect between any two computers](any-two-computers.md).
- **Design:** [decision record](decision.md)

## What is protected

1. The Mac: its shell, files, keys and other local services.
2. The services on the connected computer that the owner did not share.
3. The receiver's and the connector's identities.
4. What passes through a forwarded connection.
5. The tunnels Tunnels already runs.

## Who might attack

| Attacker | Can do |
| --- | --- |
| Someone on the network path | Read, change, replay or block traffic to the receiver |
| Someone who can reach the receiver port | Connect and send anything. On loopback this includes **every program and user on the Mac, and any VM or container whose gateway leads there** |
| A hostile or broken-into paired computer | Everything its key allows, plus malformed input after login |
| A hostile receiver | Everything the connector connects to it for |
| Another program running as the same user | Read that user's files and talk to loopback ports |
| A supplier of a dependency | Ship harmful code in an update |

Out of scope: someone who already controls the user's account or has root on
either machine. They can already read what Tunnels can read.

## Threats and controls

"Test" names the stage in the [plan](implementation-plan.md) where it must be proven.

| Threat | Controls | What remains | Test |
| --- | --- | --- | --- |
| **Interception (MITM)** | The invitation carries the receiver's whole public key. `ssh` checks it with `StrictHostKeyChecking=yes` against a file used only for Connect. No trust on first use. | An invitation replaced on its way to the owner. Both screens show the fingerprint. | A, B |
| **Stolen connector key** | Opens only the approved ports. Revoking closes live sessions. Two live sessions with one key show a warning at that computer on the Connect page. | Until it is revoked, a thief can pose as that computer on its approved ports. The VM's own SSH host key exposes this for SSH; services without their own identity have no such check. | B, C |
| **Stolen receiver key** | Mac login Keychain, not synced. Never in a file of ours, in arguments or in the environment. | A program that can read the user's Keychain items. The login Keychain is a file that backups and Migration Assistant copy, locked with the login password. | B |
| **Unauthorised pairing** | Off unless an invitation is open. 128-bit token, 10 minutes, one use, five wrong tries. The owner approves the exact key: the app works out its fingerprint itself, and an approval names the key that was shown. `tunnels connect invite` leaves out the last 4 characters and asks for them. | An owner who approves without comparing fingerprints. Someone who can reach the receiver can close an open invitation with five wrong tokens; a new one is needed then. | B |
| **Replay** | SSH signatures are bound to the session. The token is burned at first correct use, before approval. | None known. | B |
| **Hostile connector** | Allowlist per key: exact address and port. No shell, command, file or outgoing connection code in the helper. Limits below. Names shown through `SafeText`. | It decides what answers behind its port, and may lie about the destination it reports. | A, C |
| **Hostile receiver** | The connector's `ssh` command fixes every destination. `ssh` refuses channels for ports it did not ask for. No agent, X11 or SOCKS forwarding. | It can use the services it was given, whenever it likes. | C |
| **Posing as a service** | The VM's SSH host key is checked end to end. If the port is taken, the service stays off and nothing connects through Tunnels. | While Connect is off, another local program can take port 2223. SSH notices; Redis or HTTP clients would not. | C |
| **Pivot into a network** | Destinations are single host and port pairs written in the connector's own settings. No ranges, wildcards or SOCKS. Anything beyond the connector's own `127.0.0.1` asks for confirmation. | The owner can deliberately share a service on another machine. | C |
| **Exposed ports** | Loopback by default. One exact address, no fallback. Warnings for wider ones. Updates open nothing. | Every user on a shared Mac can reach a loopback port. The app says so when you approve a computer. | A, C |
| **Gaining rights on the Mac** | No root anywhere. Helper in its own process, with the App Sandbox limited to accepting connections, and no right to start programs. Commands come over a pipe that only the app holds. On Linux: seccomp, required, and Landlock; files it inherits are closed first. | A sandbox escape, or a flaw in the kernel. Neither lock can hold it to one address: a receiver that was taken over could listen on other ports and networks. | A |
| **Denial of service** | Limits below. A crash stops only the helper, which restarts with growing waits. | A local program can still keep the receiver busy: on loopback every client looks alike, so blocking by address does not work. | C, F |
| **Harmful dependency** | Two Go modules, fixed versions, vendored with checksums. `govulncheck` on each push and weekly. Pinned Go toolchain. Notarized build. | A flaw nobody has found yet. The library had 15 fixed this year. | F |
| **Changed settings** | `connect.json` is mode 600 and checked in full on load. A bad file turns Connect off; it is set aside, never guessed at. | A program running as the user can edit it. | B |
| **Secrets in logs** | Tokens and keys have a type that prints as "hidden". Events hold fingerprints only. No traffic is logged. The invitation is pasted at a prompt that shows nothing. | The clipboard holds the invitation until it is replaced; the token has expired by then or been used. | B |
| **A paired computer changes the setup here** (Mac, 5.0) | Off until a yes on both sides. Its messages carry data only, through the same login: no key, password, proxy command, startup snippet, variable, agent forwarding or share, and one that has any is dropped whole. New tunnels are paused. Changes to a tunnel that is on, to where a host with a saved password, variables, a startup snippet or agent forwarding goes, or to a snippet that types itself wait for the person here, who sees every difference, also when the other side says that its person chose. So does a new host that would use a password saved here. Many removals or many new ones at once are asked about. All changes can be undone for 30 days. A list or `setup.json` that can't be read stops the sharing; it never counts as empty. | Whoever controls a computer you said yes to can change a paused tunnel or a snippet's text without asking. You see it under Latest changes, and the login still checks the server's identity and uses only your chosen key. | `SetupTests` |
| **One device reaching another** | Ports, sessions and limits are kept per key. No operation names another device. A port that Connect opened can't be offered on, and Connect opens none that is offered. | A program on this computer that passes a port on by itself. | C |

## Limits

First values, to be confirmed by the tests in stages C and F.

| Limit | Value |
| --- | --- |
| Connections not yet logged in | 8 at once, 10 seconds each |
| Key tries per connection | 3 |
| Failed logins, all sources | 30 a minute, then new ones wait |
| Paired devices connected | 16, one session each |
| Services per device | 16 |
| Open streams | 32 per device, 128 in total |
| Data waiting per stream | 2 MB in the library, so at most 256 MB in total |
| SSH packet | 256 KB, the library's limit |
| Control and pairing message | 4 KB |
| Setup, all of it | 1.4 MB in parts of 6 KB; at most 256 parts and 6 MB a minute, then the session ends |
| Dead session | Closed after 45 seconds without an answer |
| Idle stream | No limit by default: a quiet SSH session is normal |

## Things to know when using it

- **The VM's logs show `127.0.0.1` as the source** of every session that comes
  through Connect. Its firewall does not see these connections as incoming, so
  UFW rules for port 22 do not apply to them.
- **Penalties on the VM are shared.** Newer OpenSSH servers slow down addresses
  that fail to log in. Here that address is the VM's own `127.0.0.1`. The
  existing login limit keeps Tunnels well below this.
- **Web pages can reach loopback ports.** A browser on the Mac can be made to
  send requests to `127.0.0.1`. Tunnels says so when sharing HTTP or a database
  without a password.
- **Key exchange is post-quantum** where the connector's OpenSSH supports it.
  The signatures (Ed25519) are not. The receiver says which exchange was used,
  and the owner can require the post-quantum one for a computer: its session
  then ends, and its logins are refused, while it has less.
- **The current forwarding on port 2222 does not change** when Connect is
  turned on, off or revoked.
