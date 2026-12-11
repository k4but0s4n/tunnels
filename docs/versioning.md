# Versioning

Tunnels uses [Semantic Versioning 2.0](https://semver.org/spec/v2.0.0.html):
`MAJOR.MINOR.PATCH`, for example `0.8.0`.

## What each number means for Tunnels

| Bump | When | Examples |
| --- | --- | --- |
| **MAJOR** | A user has to do something by hand after updating, or an older Tunnels can no longer read the list. | Dropping support for a macOS version; a `tunnels.json` change that the previous major version cannot read; removing or renaming a `tunnels` command. |
| **MINOR** | Something new that needs nothing from the user. | A new screen or setting, a new forward type, a new `tunnels` command, a new field in `tunnels.json` that older versions ignore. |
| **PATCH** | Fixes only. | A bug fix, a wording fix, a crash fix. |

**The anti-ban rules are not part of the version contract**
(one key, 3 logins per 10 minutes, stop after 2 refusals). They only ever get
stricter, never looser, in any release.

**Before 1.0**, as Semantic Versioning allows, a minor version may change
things that would otherwise need a major one. The changelog always says so
under **Changed** or **Removed**. The control-socket protocol is internal
until 1.0.

**Pre-releases** are tagged `v0.9.0-beta.1`, `v0.9.0-rc.1` and so on, and
are marked as pre-releases on GitHub.

## Where the version is written

| Place | Role |
| --- | --- |
| `VERSION` | The source of truth. One line, for example `0.8.0`. |
| `Sources/TunnelsCore/Version.swift` | `TunnelsVersion.string`, used by `tunnels --version`. A test fails if it differs from `VERSION`. |
| `Info.plist` → `CFBundleShortVersionString` | Filled in from `VERSION` by `scripts/build-app.sh`. Shown at the bottom of Settings. |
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
scripts/bump-version.sh 0.9.0
```

The script:

1. checks that the version is valid semver, is new, and has no tag yet;
2. writes it to `VERSION` and `Version.swift`;
3. turns `## [Unreleased]` in the changelog into `## [0.9.0] - <today>`,
   with a fresh, empty `Unreleased` section above it, and updates the
   compare links at the bottom.

Then:

```bash
git diff                                   # check; tidy the 0.9.0 notes
swift test
git commit -am "Release 0.9.0"
git tag -a v0.9.0 -m "Tunnels 0.9.0"
git push origin main v0.9.0
```

From there, [Releasing](releasing.md) builds, signs, notarizes and
publishes the DMG.

## Branches

`main` should always build and pass its tests. Work happens on short-lived
branches that are merged through pull requests. A fix to an older release,
if one is ever needed, goes on a `release/X.Y` branch cut from its tag, and
is tagged `vX.Y.(Z+1)` there.
