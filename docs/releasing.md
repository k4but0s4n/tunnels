# Releasing

Tunnels ships as a Developer ID signed, notarized and stapled app inside a
signed, notarized and stapled DMG, so it opens on any Mac without a
Gatekeeper warning.

## One-time setup

1. **Developer ID Application certificate.** You need a paid Apple Developer
   account. In Xcode: Settings → Accounts → your team → Manage Certificates →
   + → *Developer ID Application*. (Or create it at
   developer.apple.com → Certificates.) Check it is in your login keychain:

   ```
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

2. **Notarization profile.** Create an app-specific password at
   appleid.apple.com (Sign-In and Security → App-Specific Passwords), then
   store it in the Keychain under a profile name:

   ```
   xcrun notarytool store-credentials "tunnels-notary" \
     --apple-id "YOUR_APPLE_ID_EMAIL" --team-id "YOUR_TEAM_ID"
   ```

   `notarytool` asks for the password and keeps it in the Keychain. The
   release script only ever passes the profile name.

3. **Bundle id.** The default is `io.github.k4but0s4n.tunnels`. Keep the
   same one for every release: macOS ties notifications and Open at login to
   it. A fork should set its own with `BUNDLE_ID`.

## Each release

First make the version, as [Versioning](versioning.md#making-a-version)
describes:

```
scripts/bump-version.sh 1.0.0
git commit -am "Release 1.0.0"
git tag -a v1.0.0 -m "Tunnels 1.0.0"
```

Build from a full, clean clone: the build number is the count of commits, so a
shallow clone gives one that is too low, and copies out there wouldn't update.
`NOTARY_PROFILE` is the name you chose in the one-time setup. The tag must be on
the commit you build. Never delete a release's tag: GitHub turns the release
into a draft, and updates stop.

Then build, notarize and publish:

```
NOTARY_PROFILE=tunnels-notary scripts/release.sh
git push origin main v1.0.0
gh release create v1.0.0 build/Tunnels-1.0.0.dmg \
  --title "Tunnels 1.0.0" --notes-file <(scripts/release-notes.sh 1.0.0)
```

OpenVPN is GPL-2.0, so its source has to be beside every download that holds it.
Attach what `scripts/build-openvpn.sh` built from, for a release with a Mac app too
(the Linux workflow attaches them by itself):

```
gh release upload v1.0.0 build/sources/openvpn-*.tar.gz build/sources/openssl-*.tar.gz --clobber
```

`release-notes.sh` puts "Which file do I need?" above the changelog's notes; add
`mac` or `linux` for a release that is for one of them. Add `--prerelease` for a version such as `1.1.0-beta.1`.

The script:

1. checks that there are no uncommitted changes and that `HEAD` is tagged
   `vVERSION`, where the version comes from the `VERSION` file. For a test
   build of an untagged commit, set `ALLOW_UNTAGGED=1`;
2. checks the notary profile works and finds the Developer ID certificate
   (or uses `DEVELOPER_ID="Developer ID Application: Name (TEAMID)"`);
3. builds Release for arm64 and x86_64 (`scripts/build-app.sh`), with exactly
   the library versions in `Package.resolved`. To move to a newer library, run
   `swift package update` on a Mac, test, and commit that file;
4. signs the `tunnels` helper, then the app, with
   `codesign --options runtime --timestamp`;
5. zips the app, submits it with
   `xcrun notarytool submit --keychain-profile … --wait`, and staples it;
6. makes the DMG with `scripts/make-dmg.sh` (the branded window, see
   [Building](building.md#the-dmg-window)), signs it, notarizes it and
   staples it;
7. checks with `codesign --verify --deep --strict`, `spctl -a -vv`, and
   `xcrun stapler validate`.

Output: `build/Tunnels-VERSION.dmg`.

If `NOTARY_PROFILE` is missing, or the profile is not in the Keychain, the
script prints the exact `xcrun notarytool store-credentials` command and
stops. If the Keychain does not answer (for example the Mac is locked), it
waits and retries for up to 3 minutes. It never asks for a password and
never prints one.

If Apple rejects a submission, the script prints the notary log, which names
the file and the problem.

## Checking on another Mac

Copy the DMG to a Mac that has never seen it (or download it from where you
host it, so it gets the quarantine flag), open it, drag Tunnels to
Applications and open it. There should be no warning. To check by hand:

```
spctl -a -t open --context context:primary-signature -vv Tunnels-1.0.0.dmg
spctl -a -vv /Applications/Tunnels.app
```

Both should say `accepted` and `source=Notarized Developer ID`.

## One system or both

Nobody should be asked to install a version that changes nothing for them.
So a release is for the Mac, for Linux, or for both, whichever it changes.
Code they share (`TunnelsCore`) usually means both. There is one series of
version numbers: each system skips the ones that aren't for it.

| | Title | What to attach | Last step |
| --- | --- | --- | --- |
| **Both** | `Tunnels X.Y.Z` | The DMG, its `.sha256` and `appcast.xml`; sign the Linux files | `scripts/finish-release.sh X.Y.Z both` |
| **Linux** | `Tunnels X.Y.Z for Linux` | Nothing by hand; sign the Linux files | `scripts/finish-release.sh X.Y.Z linux` |
| **Mac** | `Tunnels X.Y.Z for Mac` | The DMG, its `.sha256` and `appcast.xml` | `scripts/finish-release.sh X.Y.Z mac` |

Always publish it as a pre-release first. The title matters: the **Linux
release** workflow builds nothing for one that ends in "for Mac".

Copies that are already installed look at the release GitHub calls the latest:
Linux at its version, the Mac at the `appcast.xml` in it. `finish-release.sh`
keeps both right. A Linux release becomes the latest and takes the Mac's
`appcast.xml` along unchanged. A Mac release doesn't become the latest; its
`appcast.xml` goes into the one that is. It refuses a release that is missing
a file or a signature, and `scripts/test-finish-release.sh` tries every case.

After a Mac release, update [Homebrew](#homebrew). After a Linux one, update
[the AUR package](#the-aur-packages).

## Automatic updates (Sparkle)

Tunnels updates itself with [Sparkle 2](https://sparkle-project.org), from
1.0.0 on. A build has updates on only when it carries both a feed and a
public key; builds without them never check, and their Settings show no
Updates section.

The signing key is in the login Keychain of the Mac that makes releases,
under the account name `tunnels`. Its public half, built into every release:

```
fFov0z1mxGFgVG6z2zdB6tG96MykStq2KajD5e59Igo=
```

Losing the private key means existing copies can no longer accept updates.
Keep its backup somewhere safe, such as a password manager. To make a backup,
or to move the key to another Mac:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account tunnels -x key-backup.txt   # export
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account tunnels -f key-backup.txt   # import
```

### Releasing with updates

1. Release as usual, with two more variables:

   ```sh
   SPARKLE_FEED_URL=https://github.com/k4but0s4n/tunnels/releases/latest/download/appcast.xml \
   SPARKLE_PUBLIC_KEY=fFov0z1mxGFgVG6z2zdB6tG96MykStq2KajD5e59Igo= \
   NOTARY_PROFILE=… scripts/release.sh
   ```

   The script builds the app with the feed and key in its Info.plist, signs
   the DMG with the private key (`sign_update`, from the Keychain), and writes
   `build/appcast.xml` describing that one version.

2. Publish it as a pre-release with the DMG, its `.sha256` and
   `build/appcast.xml`, then finish it as in [One system or both](#one-system-or-both):

   ```sh
   (cd build && shasum -a 256 Tunnels-X.Y.Z.dmg > Tunnels-X.Y.Z.dmg.sha256)
   gh release create vX.Y.Z --prerelease build/Tunnels-X.Y.Z.dmg build/Tunnels-X.Y.Z.dmg.sha256 build/appcast.xml …
   ```

   `releases/latest/download/appcast.xml` always describes the newest version
   for the Mac, so copies of Tunnels find it. Pre-releases are skipped, so test
   builds never reach other people automatically.

Copies built without the key (0.11.0 and earlier test builds) can't update
themselves: install 1.0.0 by hand, once.

## Linux

Publishing the GitHub release starts the **Linux release** workflow. For
x86_64 and arm64 it builds, on Ubuntu 22.04 so the binaries need only
glibc 2.35:

| File | For |
| --- | --- |
| `Tunnels-X.Y.Z-linux-desktop-CPU.tar.gz` | Any Linux, and `linux/get.sh`: static Swift binaries, the systemd unit, the Omarchy plugin, `install.sh`, and the window in `window/`. Made by `scripts/bundle-linux.sh`. `CPU` is `x86_64` or `arm64`. |
| `tunnels_X.Y.Z-1_amd64.deb`, `_arm64.deb` | Debian, Ubuntu and their relatives |
| `tunnels-app_X.Y.Z-1_….deb` | The window, built on Ubuntu 24.04 by `scripts/build-app-linux.sh`, for that, Debian 13, Arch and newer |

each with a `.sha256`, and attaches them to the release. The
service and the window are built first as `tunnels-X.Y.Z-linux-ARCH.tar.gz` and
`tunnels-app-X.Y.Z-linux-ARCH.tar.gz`, which are not attached: up to 4.1 they
were, for copies older than 4.0. The `tunnels` `.deb` is
made from the `.tar.gz` by `scripts/package-linux.sh` with
[nfpm](https://nfpm.goreleaser.com) (`packaging/linux/nfpm.yaml`), which
`scripts/get-nfpm.sh` downloads at a pinned version and checks against its
SHA-256. To build them locally:

```sh
scripts/build-linux.sh --docker                   # the .tar.gz, in Docker
PATH="$(scripts/get-nfpm.sh):$PATH" scripts/package-linux.sh   # the .deb
```

The **Linux tests** workflow builds the `.deb` the same way on every push,
and installs and runs it on each Ubuntu and Debian we support. It also builds
the window (`scripts/build-app-linux.sh --docker`), opens it on a virtual
screen (`scripts/test-app-linux.sh`) and keeps the pictures with the run.

`linux/get.sh` always installs the newest full release (it follows
`releases/latest`), so it needs no change per release.

### Signing the Linux downloads

A `.sha256` file only shows that a download is complete: whoever could
replace the download could replace it too. So the downloads are also signed,
with a key that never goes to GitHub. Once, on your own Mac:

```sh
ssh-keygen -t ed25519 -C "Tunnels releases" -f ~/.ssh/tunnels-release   # with a passphrase; keep a backup
```

Put the first two words of `~/.ssh/tunnels-release.pub` (`ssh-ed25519 AAAA…`)
in `releaseKey` in `Sources/TunnelsCore/UpdateCheck.swift` and in
`release_key` in `linux/get.sh`. From then on `get.sh` and `tunnels update`
refuse a download without a good signature. The keys in use since 3.5.0:

| Key | Fingerprint |
| --- | --- |
| Linux downloads | `SHA256:bzW/2cn7FEHwWd80mfxAp20DGxtVoe8ZYkRq7K1gbvc` |
| APT repository | `E27631AAE5232687F07AEE2EBFBCFD118C5B43D0` |

For each release, once the workflow has attached the files:

```sh
scripts/sign-linux.sh X.Y.Z    # downloads, checks, signs, and attaches the .sig files
```

It first checks GitHub's record (an attestation) that the **Linux release**
workflow built each file from the commit your copy has as `vX.Y.Z`, and signs
nothing without it.

So that nobody meets a release without signatures, publish it as a pre-release
first. The Linux files are built and signed while the version before it is
still the latest, and the last step makes it the latest for everyone, on the
Mac too:

```sh
gh release create vX.Y.Z --prerelease …    # then wait for the Linux release workflow
scripts/sign-linux.sh X.Y.Z
scripts/sign-apt.sh X.Y.Z
scripts/finish-release.sh X.Y.Z both
```

### The APT repository

Ubuntu and Debian get updates from an APT repository on GitHub Pages,
`https://k4but0s4n.github.io/tunnels`. `apt` needs an OpenPGP key, so it has a
key of its own. Once, on your own Mac:

```sh
brew install gnupg
export GPG_TTY=$(tty)
gpg --quick-generate-key "Tunnels APT repository" ed25519 sign never    # with a passphrase
gpg --armor --export "Tunnels APT repository" > packaging/apt/tunnels.asc    # the public half: commit it
gpg --armor --export-secret-keys "Tunnels APT repository" > tunnels-apt-secret.asc    # a backup: keep it off this Mac, then delete it here
```

and in the repository's settings on GitHub, under **Pages**, set the source to
**GitHub Actions**.

For each release, after `sign-linux.sh`:

```sh
scripts/sign-apt.sh X.Y.Z
```

It takes the packages of this release and the one before it, checks their
release signatures, writes the index on your Mac, signs it, attaches it to the
release and starts the **APT repository** workflow. That one has no key: it
checks everything again and publishes the site. `scripts/test-apt.sh` tries
all of this with throwaway keys, and so do the checks on GitHub.

There is no `Valid-Until` in the index, because renewing it would need the
key between releases. Copies come over HTTPS, and `apt` doesn't go back to an
older index than the one it has.

If the key is lost or stolen, make a new one, replace `tunnels.asc`, and say
so in the release notes: people have to fetch the new key by hand.

### The AUR packages

Then update the AUR packages:

```sh
scripts/update-aur.sh X.Y.Z    # pkgver and sha256sums from the release
```

and, on Arch, copy `packaging/aur/*` into a clone of
`ssh://aur@aur.archlinux.org/tunnels-bin.git`, run
`makepkg --printsrcinfo > .SRCINFO`, commit and push. Do the same with
`packaging/aur-app/*` for `tunnels-app-bin`.

The Omarchy plugin's version in `linux/omarchy-plugin/manifest.json` follows
`VERSION` (`scripts/bump-version.sh` sets it).

## Homebrew

The cask is in `packaging/homebrew/tunnels.rb`. It is published in a tap,
a separate public repository named `homebrew-tap`, so people can run
`brew install --cask k4but0s4n/tap/tunnels`.

After each release for the Mac:

```sh
scripts/update-cask.sh X.Y.Z          # the cask, and the Mac download in README.md and docs/installing.md
```

then copy `packaging/homebrew/tunnels.rb` to `Casks/tunnels.rb` in the tap
and push it. Once updates are on, the cask says `auto_updates true`, so
Homebrew leaves updating to Sparkle.

The tap needs the main repository's releases to be public: Homebrew
downloads the DMG without logging in.
