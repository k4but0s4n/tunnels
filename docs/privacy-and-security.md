# Privacy and security

Tunnels is a client only. It has no server, no account and no telemetry.
Nothing leaves your Mac except the SSH connections you set up and the check
for updates, which you can turn off.

## What Tunnels stores

Everything is in `~/Library/Application Support/Tunnels/`, a folder only you
can open (mode 700):

- the tunnel list: for each tunnel the name, server, port, user, the **path**
  of the key, the forwards, any jump hosts, and whether it is paused;
- the terminal hosts, identities and snippets you saved;
- the last 24 hours of each tunnel, which app opens what, and the projects
  and AI agents you allowed;
- the password of a share, if you set one. It is made to be handed out, so
  it is in plain text.

[Files](files.md) lists every file.

## What Tunnels never stores or asks for

- Private keys. Only their paths.
- Passphrases. Keys with a passphrase are unlocked by macOS
  (`ssh-add --apple-use-keychain`); you type the passphrase in Terminal, never
  in Tunnels.
- Passwords for tunnels. A tunnel only ever logs in with a key.
- A terminal host's password in a file. If you choose **Password** for a
  saved terminal host, it goes to your Mac's Keychain (item "Tunnels terminal
  password") and nowhere else. ssh gets it from Tunnels itself acting as its
  askpass helper, which answers only a password prompt, only for an ssh that
  Tunnels started, and only with that host's item. Each such login gets one
  try (`NumberOfPasswordPrompts=1`) and counts toward the login limit.
- Anything about the traffic that goes through a tunnel.

## What Tunnels runs

- `/usr/bin/ssh`, Apple's own, for each tunnel and for **Test connection**. The
  arguments are listed in [How Tunnels keeps you from being
  banned](staying-unbanned.md#the-ssh-command).
- `/usr/bin/ssh-keygen -l` to read a key's fingerprint, and `/usr/bin/ssh-add
  -l` and `--apple-load-keychain` to see which keys are unlocked.
- `/usr/bin/ssh-keyscan`, only when you open **Check its identity…** for a
  new server, to show its fingerprint. It counts against the login limit.
- `/usr/sbin/lsof`, to name the program that holds a port that you typed in
  the editor. This is local only.
- `/usr/bin/ssh-keygen` to make a key (**Keys › Generate key**), and with
  `-R` to forget a server under **Known servers**.
- `/usr/bin/sftp` over a session's own connection, for **Files**.

Tunnels' own connections can't ask for a password: ssh runs in batch mode,
and the key checks run with `SSH_ASKPASS` removed. The only exception is a
terminal host you saved with **Password**, as described above.

## How the app is built

- **Hardened runtime**, signed with a Developer ID certificate and notarized
  by Apple.
- **Not sandboxed.** The App Sandbox cannot run `/usr/bin/ssh` with your keys
  and `known_hosts`, so Tunnels runs without it, like Terminal.
- **Two third-party libraries.** [Sparkle 2](https://sparkle-project.org)
  (MIT) is the standard for updating Mac apps outside the App Store. It
  downloads only the update feed from GitHub, and installs an update only if
  its EdDSA signature matches the key built into the app and Apple's
  notarization checks pass (see
  [Releasing](releasing.md#automatic-updates-sparkle)).
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) draws the
  terminal and connects to nothing. The core and the `tunnels` command use
  only Apple's frameworks.
- **Open source** under the [MIT License](../LICENSE), so anyone can read
  exactly what it does.
- **Agent keys stay in the agent.** For a key in 1Password, Secretive or
  on a YubiKey, Tunnels stores the agent's socket path and the public key,
  and asks the agent only which keys it holds. Signing happens in the agent.
- **Diagnostics are yours to share.** **Copy diagnostics** puts a text
  report on the clipboard and sends nothing anywhere. By default it hides
  names, IP addresses, key paths and key fingerprints.
- **Host-key checking is always on**, and a changed key is never accepted for
  you. A new server's key is added to `known_hosts` only after you compare
  its fingerprint and confirm it.
- **Local-only control.** The `tunnels` command reaches the app over a Unix
  socket (mode 600) in your own folder, so other users on the Mac cannot use
  it.

## Reporting a security problem

See [SECURITY.md](../SECURITY.md).
