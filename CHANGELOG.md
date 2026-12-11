# Changelog

Every change that a user of Tunnels would notice is written down here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Tunnels uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
[docs/versioning.md](docs/versioning.md) explains what each number means for
Tunnels and how a release is made.

## [Unreleased]

## [0.8.0] - 2026-12-11

The first versioned build. It is signed with a Developer ID certificate and
notarized by Apple.

### Added

- A menu bar app that keeps SSH tunnels up. It handles local forwards (`-L`),
  reverse forwards (`-R`) and SOCKS proxies (`-D`). Optionally, a tunnel can
  go through a jump host.
- Rules that keep a server from banning your address:
  - Each tunnel offers exactly one key (`IdentitiesOnly=yes` with `-F none`).
  - No server gets more than 3 logins in any 10 minutes, counted across all
    tunnels.
  - A tunnel stops after the server refuses its key twice.
- Reconnecting by itself after the network drops or the Mac wakes. The waits
  between tries are 5 s, 15 s, 30 s, 1 min, 2 min, then every 3 minutes.
- Host-key checking that stays on. An unknown or changed server identity
  stops the tunnel and the app explains why.
- A check, before connecting, that a key with a passphrase is unlocked in the
  agent or the macOS Keychain.
- A tunnel editor that checks what you type:
  - It can fill in the details from a `Host` in `~/.ssh/config`.
  - It checks that the port is free, the key file is readable and the host
    name resolves.
  - **Test connection** runs one login.
- A log for each tunnel, and notifications when a tunnel stops for good or
  comes back after more than 5 minutes.
- Open at login, plus import and export of the tunnel list. The list holds
  key paths only.
- The `tunnels` command: `list`, `pause`, `resume`, `reconnect` and
  `--version`.
- Versioning:
  - a `VERSION` file;
  - `scripts/bump-version.sh`;
  - this changelog;
  - the version shown in Settings and by `tunnels --version`.
- Documentation in [docs/](docs/README.md).

### Fixed

- Ad-hoc signing failed because the entitlements file had `--` inside an XML
  comment.
- The control socket test failed on macOS because the socket path was longer
  than macOS allows (104 bytes).

[Unreleased]: https://github.com/k4but0s4n/tunnels/compare/v0.8.0...HEAD
[0.8.0]: https://github.com/k4but0s4n/tunnels/releases/tag/v0.8.0
