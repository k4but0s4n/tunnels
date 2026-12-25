# Contributing to Tunnels

Thank you for helping. Tunnels is an app for individual Mac and Linux
users, and it stays that way: no server run by the project, no account, no
telemetry. The one part that accepts connections is
[Tunnels Connect](docs/connect/decision.md): a receiver on the user's own Mac,
off until they turn it on.
See the [roadmap](ROADMAP.md) for what is planned and what is out of scope.

## Reporting a bug or asking for a feature

Open an issue and pick a template. For a bug, include the version (**Settings ›
About and updates**, or `tunnels --version`), your macOS or Linux version, and
the report from **Settings › Advanced › Diagnostics**. Never paste a private
key.

Security problems go to [SECURITY.md](SECURITY.md), not to a public issue.

## Making a change

1. Open an issue first for anything larger than a small fix, so that we can
   agree on the approach.
2. Fork, and work on a branch.
3. Build and test, as [docs/building.md](docs/building.md) describes:

   ```bash
   swift build
   swift test
   ```

4. Add a line for users under `## [Unreleased]` in
   [CHANGELOG.md](CHANGELOG.md) if they will notice the change.
5. Open a pull request and fill in the template.

## Rules that do not bend

These protect users' addresses from being banned, and their connections from
being intercepted. A change that loosens one will not be merged:

- ssh runs with `-F none` and `IdentitiesOnly=yes`, and offers exactly one
  key.
- No password or keyboard-interactive authentication for a tunnel.
- At most 3 logins per server in any 10 minutes (10 on your own network),
  across all tunnels and terminal sessions.
- A tunnel stops after the server refuses its key twice.
- Host-key checking stays on, and a changed key is never accepted for the
  user.
- The app never asks for a passphrase and never stores a key of the user's.
  The one password it can keep is a terminal host's, in the Keychain. The keys
  it makes for itself, to share through a relay and for Tunnels Connect, open
  nothing else.
- The Tunnels Connect receiver lets in only keys the user approved, by public
  key alone. It gives no shell, command or file, and listens on one exact
  address: this Mac's own, unless the user chose another.

## Style

- **Logic goes in TunnelsCore** (Foundation only), where it can be tested.
  The app and the command stay thin. See
  [docs/architecture.md](docs/architecture.md).
- **No new third-party dependencies.** The Mac app has two, Sparkle and
  SwiftTerm; the core and the command have none. The Tunnels Connect receiver
  is a small Go program in `receiver/` with two modules, `x/crypto` and
  `x/sys`, kept in `receiver/vendor/`.
- **A change to how the app looks** starts with a picture of it, in light and
  dark, before the code.
- **Words:** every sentence a person reads goes in `Wording.swift`. Use plain
  words, say what happened and what to do next, and avoid jargon where a
  plain word works.
- **Status is never shown by colour alone.** Use a shape or words with it.
- **Tests:** new rules need tests. Timing-based tests use a shrunk `Policy`,
  not real minutes.

## Versioning and releases

Maintainers bump the version and publish releases. See
[docs/versioning.md](docs/versioning.md) and
[docs/releasing.md](docs/releasing.md).

## Licence

Tunnels is released under the [MIT License](LICENSE). By contributing, you
agree that your contribution is released under the same licence.
