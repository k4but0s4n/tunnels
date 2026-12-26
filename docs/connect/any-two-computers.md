# Connect between any two computers: design

- **Status:** approved by the owner on 25 December 2026, for 4.0. Built and
  reviewed; some runs on real computers are open (see [status](status.md)).
- **Builds on:** the [decision record](decision.md), the
  [threat model](threat-model.md) and what 3.6.0 released: a Linux computer
  connects out to a Mac.

## What changes

Each computer can do both parts, on both systems.

| Part | In 3.6 | New |
| --- | --- | --- |
| Receive: make an invitation, use the other's services | The Mac | Linux |
| Connect out: paste an invitation, offer services | Linux | The Mac |

The protocol, the invitation and the checks stay as they are. On both systems
one page, **Connect**, shows both directions, in place of **Incoming** on the
Mac.

## Receiving on Linux

### Who runs it

`tunnelsd`, not the window, so that it goes on when the window is closed and
works on a server without a desktop. `Incoming` and `Receiver` in TunnelsCore
are used as they are.

The answers go over the existing control socket, which only the same user can
open. A program running as that user could therefore approve a computer. That
attacker is out of scope in the threat model, but AI agents run as the user
too, so `tunnels mcp` gets no command for any of this, and the command line
asks for the last characters of the key instead of a plain yes.

### Confining the receiver

On the Mac the App Sandbox confines the receiver. On Linux it confines itself,
before it reads its first command, with two parts of the kernel that need no
root, no user namespace and no package:

1. **seccomp**, a list of the system calls it may make. No opening of files, no
   starting of programs, no outgoing connection, no socket other than TCP, no
   tracing of or signals to other processes. This part is **required**: if it
   can't be set, the receiver doesn't start.
2. **Landlock**, where the kernel has it: no access to any file, and from
   version 4 of its interface no outgoing TCP. A second lock on the same doors.

It also gives up gaining rights (`no_new_privs`), and can't be traced or dumped
by other programs of the same user.

Not chosen: systemd's sandbox options (`tunnelsd` itself must start `ssh`, and
a user service can't use all of them), and containers or user namespaces
(Ubuntu restricts them for ordinary programs).

**Tried** with `receiver/harden_linux_test.go`. It makes each attempt twice,
free and locked in, so that a test that would fail anyway shows nothing:

| Attempt from inside the receiver | Without | Confined |
| --- | --- | --- |
| Read a file, list `~/.ssh`, write a file | Works | Refused |
| Start a program | Works | Refused |
| Open a UDP socket | Works | Refused |
| Signal the service that started it | Works | Refused |
| Make a process, a namespace, or memory it can run | Works | Refused |
| Connect to a port on this computer | Works | Refused |
| Listen for computers | Works | Works |

Landlock is tried on its own too, for files and for outgoing TCP. The pairing
and receiver tests, with the real `ssh` and `sshd`, pass against the confined
program on x86_64. The table was run on x86_64 with kernel 6.18, and on ARM on
Ubuntu 24.04 in the workflow. Not tried: older kernels, long use.

### Where its identity is kept

The receiver's private key goes in `~/.config/tunnels/connect/`, readable by
the user alone, as the connecting side's own keys and `relay_ed25519` already
are.

The desktop's keyring was considered. It is locked until someone logs in at the
screen, is often missing on servers, and once unlocked any program of the user
can ask for what is in it. It would stop Connect from working after a restart
without adding much.

**What remains:** a backup of the home folder contains the key. Whoever has it
can pose as this computer to those paired with it. **New key for this computer**
ends that. The Mac keeps using the Keychain.

### Who can reach it

As on the Mac: `127.0.0.1` until the user chooses one address or, after a second
question, every network. For two computers at home, one network is what people
need, so pairing offers it, and never sets it by itself.

Many distributions run a firewall. Tunnels says that one is on and shows the
command that lets the local network in. It never runs it.

## Connecting out from a Mac

`Connector` and `Pairing` already build on the Mac. The app has to run the
connector, as `tunnelsd` does, and get the page.

- Its keys are files that only the user can read, as on Linux: `ssh` reads them
  itself.
- To offer SSH, the Mac needs macOS's Remote Login. The app says so when it is
  off, and never turns it on.
- The login limits apply as they are: 3 logins per server in 10 minutes, 10 on
  a private network.

## New threats

| Threat | Control | Test |
| --- | --- | --- |
| A flaw in the receiver, now also on Linux | Confinement above | Each forbidden act, tried from inside, on x86_64 and ARM |
| A kernel without seccomp | The receiver doesn't start | A test that makes it fail |
| Two computers paired both ways, in a loop | Each direction has its own key and list. A port that Connect itself opened is refused as a service, and Connect opens none that is offered | Offer such a port, and open an offered one |
| An AI agent approves a computer | No such command in `tunnels mcp` | The list of its commands |

## Before release

1. The owner approves the mockup and this page.
2. Stages: confinement, receiving in `tunnelsd` and the command, the Linux page,
   the Mac's connecting side and page.
3. An independent security review, as for 3.6, of the confinement and of what
   the control socket lets a program do.
4. Two real computers, for each pair: Linux and Linux, Mac and Mac, and Mac and
   Linux both ways.
