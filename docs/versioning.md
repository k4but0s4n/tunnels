# Versioning

Tunnels uses [Semantic Versioning 2.0](https://semver.org/spec/v2.0.0.html):
`MAJOR.MINOR.PATCH`, for example `3.0.1`.

## What each number means for Tunnels

| Bump | When | Examples |
| --- | --- | --- |
| **MAJOR** | A user has to do something by hand after updating, or an older Tunnels can no longer read the list. | Dropping support for a macOS version; a `tunnels.json` change that the previous major version cannot read; removing or renaming a `tunnels` command. 3.0.0 is one too: the Mac app moved from a menu to a window. So is 5.0.0, for how much the Mac app now does beyond tunnels; nothing has to be done by hand after it. |
| **MINOR** | Something new that needs nothing from the user. | A new screen or setting, a new forward type, a new `tunnels` command, a new field in `tunnels.json` that older versions ignore. |
| **PATCH** | Fixes only. | A bug fix, a security fix, a wording fix, a crash fix. 3.0.1 is one. |

**The anti-ban rules are not part of the version contract**
(one key, 3 logins per 10 minutes, stop after 2 refusals). They only ever get
stricter, never looser, in any release.

The control-socket protocol is internal and not part of the contract either.

**One series for both systems.** A release can be for the Mac, for Linux or for
both ([Releasing](releasing.md#one-system-or-both)). Each system skips the
numbers that aren't for it, so a number always means the same code.

**Pre-releases** are tagged `v3.1.0-beta.1`, `v3.1.0-rc.1` and so on, and
are marked as pre-releases on GitHub.

## Where the version is written

| Place | Role |
| --- | --- |
| `VERSION` | The source of truth. One line, for example `3.0.1`. |
| `Sources/TunnelsCore/Version.swift` | `TunnelsVersion.string`, used by `tunnels --version`. A test fails if it differs from `VERSION`. |
| `Info.plist` → `CFBundleShortVersionString` | Filled in from `VERSION` by `scripts/build-app.sh`. Shown in **Settings › About and updates**. |
| `Info.plist` → `CFBundleVersion` | The build number: the count of commits on the branch. It always grows. |
| Git tag `vX.Y.Z` | Marks the commit a release was built from. `scripts/release.sh` refuses to run unless `HEAD` carries the tag for `VERSION`. |
| [CHANGELOG.md](../CHANGELOG.md) | What changed, in [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format. |
| GitHub Releases | The notarized DMG, with that version's changelog section as notes. |

## The changelog

Every pull request with a change that a user would notice adds a line under
`## [Unreleased]`, in one of these groups: **Added**, **Changed**,
**Deprecated**, **Removed**, **Fixed**, **Security**. Write it for users, in
plain words: what they will see, not which file changed.

## Making a version

```bash
scripts/bump-version.sh 3.1.0
```

The script:

1. checks that the version is valid semver, is new, and has no tag yet;
2. writes it to `VERSION` and `Version.swift`;
3. turns `## [Unreleased]` in the changelog into `## [3.1.0] - <today>`,
   with a fresh, empty `Unreleased` section above it, and updates the
   compare links at the bottom.

Then:

```bash
git diff                                   # check; tidy the 3.1.0 notes
swift test
git commit -am "Release 3.1.0"
git tag -a v3.1.0 -m "Tunnels 3.1.0"
git push origin main v3.1.0
```

From there, [Releasing](releasing.md) builds, signs, notarizes and
publishes the DMG.

## Branches

`main` should always build and pass its tests. Work happens on short-lived
branches that are merged through pull requests. A fix to an older release,
if one is ever needed, goes on a `release/X.Y` branch cut from its tag, and
is tagged `vX.Y.(Z+1)` there.
