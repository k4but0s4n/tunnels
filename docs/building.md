# Building and testing

## What you need

- macOS 14 or later.
- Xcode 26 or later. The app uses the Liquid Glass APIs from the macOS 26
  SDK. It still runs on macOS 14 and 15, where it falls back to standard
  materials. Building the universal app (Apple silicon and Intel) needs the
  full Xcode, not just the Command Line Tools.
- For the end-to-end tests: Docker.

If `xcode-select -p` points at the Command Line Tools, either switch it with
`sudo xcode-select -s /Applications/Xcode.app`, or set it for one shell:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

## Build

```bash
git clone https://github.com/k4but0s4n/tunnels.git
cd tunnels
swift build                     # debug build of everything
scripts/build-app.sh            # build/Tunnels.app, universal, ad-hoc signed
open build/Tunnels.app
```

`scripts/build-app.sh` reads these environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `VERSION` | contents of `VERSION` | `CFBundleShortVersionString` |
| `BUILD_NUMBER` | number of commits | `CFBundleVersion` |
| `BUNDLE_ID` | `io.github.k4but0s4n.tunnels` | Use your own if you ship a fork. |
| `ARCHS` | `arm64 x86_64` | Set `ARCHS=arm64` for a faster local build. |
| `CONFIG` | `release` | `debug` or `release` |
| `SIGN_IDENTITY` | `-` (ad hoc) | A `Developer ID Application: …` name to sign for distribution. |

The app is signed with the hardened runtime and
`Resources/Tunnels.entitlements`, and it is not sandboxed (see
[Privacy and security](privacy-and-security.md#how-the-app-is-built)). An
ad-hoc signed build runs on the Mac that built it. To give the app to
someone else, make a [release](releasing.md).

## Test

```bash
swift test                      # on a Mac or on Linux
scripts/test-linux.sh           # everything, in Docker, including the real-sshd tests
```

`swift test` runs the unit and integration tests, about 60 of them, in about
10 seconds. Four end-to-end tests are skipped unless `TUNNELS_REAL_SSHD=1`
is set. They start a real `sshd` on port 22022 and edit
`~/.ssh/known_hosts`, so run them only in Docker, through
`scripts/test-linux.sh`, never on your own Mac.

The end-to-end tests check that:

- local and reverse forwards carry traffic;
- the server going away and coming back is handled;
- a wrong key stops after exactly 2 connections, each offering only that key,
  even with four other keys loaded in the agent;
- an unknown host key stops at once.

## The app icon

`Resources/AppIcon.icns` is drawn by code. To change it, edit
`scripts/make-icon.swift` and run `scripts/make-icon.sh`. The script writes
`Resources/Icon/icon-1024.png` and the `.icns` file.

## Running two copies

Set `TUNNELS_HOME` to another folder to keep a development copy's tunnels
apart from your own:

```bash
TUNNELS_HOME=/tmp/tunnels-dev build/Tunnels.app/Contents/MacOS/Tunnels
```

## Before you open a pull request

- `swift build` produces no new warnings.
- `swift test` passes.
- Any sentence a person reads is in `Wording.swift`, in plain words, and
  says what happened and what to do.
- A change a user would notice has a line under `## [Unreleased]` in
  [CHANGELOG.md](../CHANGELOG.md).

See [CONTRIBUTING.md](../CONTRIBUTING.md).
