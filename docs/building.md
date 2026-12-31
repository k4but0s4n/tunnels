# Building and testing

## What you need

- macOS 14 or later.
- Xcode 26 or later. The app uses the Liquid Glass APIs from the macOS 26
  SDK. It still runs on macOS 14 and 15, where it falls back to standard
  materials. Building the universal app (Apple silicon and Intel) needs the
  full Xcode, not just the Command Line Tools.
- For the Tunnels Connect receiver: Go 1.27 or later. Without it,
  `scripts/build-app.sh` builds the app without the receiver; a release needs
  it.
- For **Networks**: Go too, and on Linux what `scripts/build-openvpn.sh` names.
  It downloads the source of OpenVPN and OpenSSL, in fixed versions with a
  checksum, and builds them once.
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
[Privacy and security](privacy-and-security.md#how-the-app-is-built)). The
receiver inside it is sandboxed, with `Resources/Receiver.entitlements`. An
ad-hoc signed build runs on the Mac that built it. To give the app to
someone else, make a [release](releasing.md).

## Test

```bash
swift test                      # on a Mac or on Linux
scripts/test-linux.sh           # everything, in Docker, including the real-sshd tests
```

On Linux, `swift build` and `swift test` remove `Package.resolved`, because the
Linux build has no dependencies. The Mac build needs it: run
`git checkout Package.resolved` before you commit.

`swift test` runs the unit and integration tests, more than 300 of them, in
about 20 seconds. The nine end-to-end tests are skipped unless
`TUNNELS_REAL_SSHD=1` is set. They start a real `sshd` on port 22022 and edit
`~/.ssh/known_hosts`, so run them only in Docker, through
`scripts/test-linux.sh`, never on your own Mac.

The Linux window needs GTK's development files (Ubuntu 24.04:
`libadwaita-1-dev libvte-2.91-gtk4-dev libsecret-1-dev`) and is built only when
asked:

```bash
TUNNELS_APP=1 swift build --product tunnels-app
scripts/build-app-linux.sh --docker   # its packages, in Docker
scripts/test-app-linux.sh             # installs them, opens the window, takes pictures
```

## On GitHub

The workflows in `.github/workflows`:

- **Linux tests** (`linux-tests.yml`) runs every test, the real-sshd ones
  included, in the same `swift:6.0-noble` container as
  `scripts/test-linux.sh`, on every push and pull request. It also checks
  the Omarchy plugin and the install scripts, and builds the `.deb` as
  a release does, then installs it from a test APT repository on Ubuntu
  22.04, 24.04 and 26.04 and Debian 12 and 13, and runs the `.tar.gz` on Arch. Linux runners are free.
- **Linux release** (`linux-release.yml`) builds the Linux downloads and
  packages and attaches them to a published release (see
  [Releasing](releasing.md#linux)).
- **Mac build** (`mac-build.yml`) runs `swift test` and
  `scripts/build-app.sh` on a Mac and keeps the ad-hoc signed app for 7 days.
  It runs only when started by hand (**Actions → Mac build → Run
  workflow**), so it never holds up a pull request. It uses
  no secrets: signed, notarized releases are still made on a Mac with
  `scripts/release.sh`.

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

It is the menu bar icon's drawing ("Through the hill", in
`Sources/TunnelsApp/MenuBarIcon.swift`) on the brand gradient. Change both
together so they keep matching.

## The DMG window

The installer window is drawn by code too. `scripts/make-dmg-background.swift`
draws the 660 × 420 background (1x and 2x); `scripts/make-dmg-background.sh`
joins them into `Resources/DMG/background.tiff`. `scripts/make-dmg.sh` makes
the DMG: it has Finder place the app on the left and the Applications link on
the right, hides the toolbar and path bar, and gives the disk the app's icon.

Finder does the layout through AppleScript, so the first run asks whether
your terminal may control Finder. Without that permission the DMG still
works, but looks plain, and the script says so. Finder draws the icon labels
in black on a background picture, even in dark mode, so keep the background
light.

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
