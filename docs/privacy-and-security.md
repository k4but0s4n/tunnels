# Privacy and security

Tunnels is a client only. It has no server, no account and no telemetry.
Nothing leaves your Mac except the SSH connections you set up.

## What Tunnels stores

Only the tunnel list, in `~/Library/Application Support/Tunnels/tunnels.json`
(mode 600, in a folder of mode 700). For each tunnel it holds the name,
server, port, user, the **path** of the key, the forwards, an optional jump
host, and whether the tunnel is paused. See [Files](files.md).

## What Tunnels never stores or asks for

- Private keys. Only their paths.
- Passphrases or passwords. Tunnels never asks for one. Keys with a
  passphrase are unlocked by macOS (`ssh-add --apple-use-keychain`).
- Anything about the traffic that goes through a tunnel.

## What Tunnels runs

- `/usr/bin/ssh`, Apple's own, for each tunnel and for **Test connection**.
  The arguments are listed in
  [How Tunnels keeps you from being banned](staying-unbanned.md#the-ssh-command).
- `/usr/bin/ssh-keygen -l` to read a key's fingerprint, and `/usr/bin/ssh-add
  -l` and `--apple-load-keychain` to see which keys are unlocked.

Each runs as a child process with `SSH_ASKPASS` removed, so nothing can pop
up a password prompt.

## How the app is built

- **Hardened runtime**, signed with a Developer ID certificate and notarized
  by Apple.
- **Not sandboxed.** The App Sandbox cannot run `/usr/bin/ssh` with your keys
  and `known_hosts`, so Tunnels runs without it, like Terminal.
- **No third-party code.** Only Apple's frameworks.
- **Host-key checking is always on**, and a changed key is never accepted for
  you.
- **Local-only control.** The `tunnels` command reaches the app over a Unix
  socket (mode 600) in your own folder, so other users on the Mac cannot use
  it.

## Reporting a security problem

See [SECURITY.md](../SECURITY.md).
