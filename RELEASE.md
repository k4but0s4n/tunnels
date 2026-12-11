# Releasing Tunnels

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

3. **Bundle id.** Pick your own, for example `com.yourname.tunnels`, and use
   it for every release (macOS ties notifications and Open at login to it).

## Each release

```
git tag v1.0.0
NOTARY_PROFILE=tunnels-notary BUNDLE_ID=com.yourname.tunnels scripts/release.sh
```

The script:

1. checks the notary profile works and finds the Developer ID certificate
   (or uses `DEVELOPER_ID="Developer ID Application: Name (TEAMID)"`);
2. builds Release for arm64 and x86_64 (`scripts/build-app.sh`);
3. signs the `tunnels` helper, then the app, with
   `codesign --options runtime --timestamp`;
4. zips the app, submits it with
   `xcrun notarytool submit --keychain-profile … --wait`, and staples it;
5. makes the DMG (with an Applications link), signs it, notarizes it and
   staples it;
6. checks with `codesign --verify --deep --strict`, `spctl -a -vv`, and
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
