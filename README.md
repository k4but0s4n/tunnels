# Tunnels

A small macOS menu bar app that keeps SSH tunnels up: local forwards (`-L`),
reverse forwards (`-R`) and SOCKS proxies (`-D`). Each tunnel is started,
paused, resumed, edited or removed with a click, reconnects by itself after
sleep or a network change, and **cannot get your address banned** by the
server's fail2ban.

macOS 14 or later, Apple silicon and Intel. Distributed as a notarized
Developer ID app (not the App Store). No third-party dependencies.

## How it keeps you from being banned

Every connection runs Apple's `/usr/bin/ssh` as a child process:

```
/usr/bin/ssh -N -F none \
  -o IdentitiesOnly=yes -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ConnectTimeout=15 \
  -o StrictHostKeyChecking=yes -o PreferredAuthentications=publickey \
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
  -o ConnectionAttempts=1 -o LogLevel=VERBOSE \
  -o UseKeychain=yes -o AddKeysToAgent=yes \
  -i ~/.ssh/the_one_key -p 22 -l user -L 9443:localhost:9443 -- server
```

- **One key only.** `IdentitiesOnly=yes` plus `-F none`: no ssh config file
  is read, so no `IdentityFile` line can add a second key, and keys in the
  agent are never offered unless they are the chosen one. No password or
  keyboard-interactive tries either. (Values from `~/.ssh/config` are read by
  the app when you pick a `Host`, and the file is never written.)
- **At most 3 logins per server in any 10 minutes**, across all tunnels to
  that server (host + port; a jump host counts as its own server). Each ssh
  start counts *before* it runs. An attempt is given back only when ssh never
  reached the server's login (name not found, timed out, connection refused).
- **2 refused logins within 10 minutes stop the tunnel** for good, with
  "The server refused the key. Check the key and user, then press Reconnect."
  Pressing Reconnect is still subject to the 3-in-10-minutes limit.
- A key with a passphrase that is not unlocked is caught *before* connecting
  (the app checks the agent and the macOS Keychain), so it costs no attempt.
- An unknown or changed host key stops the tunnel with a clear warning. Host
  key checking is never turned off.

Network drops are counted separately from login failures. A dropped tunnel
waits 5 s, 15 s, 30 s, 1 min, 2 min, then every 3 min. While the Mac sleeps
or has no network nothing is tried; when the network comes back it
reconnects at once (`NWPathMonitor` and the wake notification).

## Using it

- Menu bar icon: all up, some reconnecting, some failed, or all paused.
- Each tunnel: status dot and line ("Up for 2 h", "Reconnecting in 40 s",
  "Paused", "Failed: the server refused the key"), then Pause/Resume,
  Reconnect now, Edit…, Copy the command, Show log, Remove….
- New tunnel…: name, server, port, user, key file (only its path is stored),
  forwards, optional jump host; or fill everything from a `Host` in
  `~/.ssh/config`. Saving checks the local port is free, the key file exists
  and is readable, and the host resolves. **Test connection** runs one login
  (`ssh -o BatchMode=yes … true`).
- Reverse forwards listen on the server's `localhost` by default. Another
  address only works if the server has `GatewayPorts` set; the editor says so.
- Keys with a passphrase: run once `ssh-add --apple-use-keychain ~/.ssh/key`.
  The app never asks for a passphrase or password.
- Notifications only when a tunnel stops for good, or comes back after more
  than 5 minutes down.
- Settings: Open at login (`SMAppService.mainApp`), import and export of the
  list (paths only, never keys).

Files, in `~/Library/Application Support/Tunnels/`:
`tunnels.json` (the list, with paused/running), `control.sock` (for the
command line), `children.pids` (to clean up after a crash).

### Command line

```
tunnels list
tunnels pause NAME
tunnels resume NAME
tunnels reconnect NAME
```

It talks to the running app over the local socket; when the app is not
running it edits `tunnels.json` so the change applies at the next start.
Install it with
`sudo ln -sf /Applications/Tunnels.app/Contents/Helpers/tunnels /usr/local/bin/tunnels`.

## Build

Needs Xcode 15 or later (Swift 5.9+) on macOS 14+.

```
swift build                      # debug build of everything
scripts/build-app.sh             # build/Tunnels.app, universal, ad-hoc signed
open build/Tunnels.app
```

`scripts/build-app.sh` assembles the bundle: `Contents/MacOS/Tunnels`,
`Contents/Helpers/tunnels`, `Info.plist` with `LSUIElement` (no Dock icon),
hardened runtime, no sandbox (the App Sandbox cannot run `/usr/bin/ssh` with
your keys). Set `BUNDLE_ID` to your own reverse-DNS id.

## Test

```
swift test                       # on a Mac or Linux
scripts/test-linux.sh            # everything, in Docker, including real sshd tests
```

- Unit tests: the ssh arguments for each kind of tunnel (`IdentitiesOnly`
  always there, exactly one key, no config file), the reconnect waits, the
  login limiter (never more than 3 in 10 minutes, simulated over an hour),
  the 2-failure stop, `~/.ssh/config` parsing (Include, wildcards, ProxyJump,
  forwards), JSON load/save including the older version-1 file, validation,
  wording.
- Integration tests with a fake `ssh` script and real child processes:
  start, drop and reconnect, refused key stops after 2 tries, host key
  change, login limit shared across tunnels, pause and resume, sleep and
  wake, network loss, "back up" notice, and quit leaves no child process.
- End-to-end tests with the real `ssh` against a real `sshd` on port 22022
  (`TUNNELS_REAL_SSHD=1`, run by `scripts/test-linux.sh`): local and reverse
  forwards carry traffic, the server going away and coming back, a wrong key
  stops after exactly 2 connections that each offer only that key (with four
  other keys loaded in the agent), and an unknown host key stops at once.
  They edit `~/.ssh/known_hosts`, which is why they run in a container.

## Release

See [RELEASE.md](RELEASE.md). In short:

```
NOTARY_PROFILE=tunnels-notary scripts/release.sh
```

## Layout

```
Sources/TunnelsCore/   all logic, Foundation only (builds on Linux too)
  SSHCommand.swift       the ssh arguments
  Limits.swift           reconnect waits, login limiter, failure counter
  FailureClassifier.swift  reads ssh's stderr: refused, host key, network…
  Supervisor.swift       owns each ssh child and applies the rules
  SSHConfig.swift        reads ~/.ssh/config
  Store.swift            tunnels.json (versions 1 and 2), import/export
  TunnelManager.swift    the list + supervisor, used by the app and socket
  ControlSocket.swift    the local socket for the command line
  Validation.swift       checks before saving, key and agent checks
  Wording.swift          every sentence a person reads
Sources/TunnelsApp/    the SwiftUI menu bar app (macOS only)
Sources/tunnels-cli/   the `tunnels` command
Tests/TunnelsCoreTests/
scripts/               build-app.sh, release.sh, test-linux.sh
```
