# Installing Tunnels

## What you need

- macOS 14 Sonoma or later.
- A Mac with Apple silicon or an Intel processor. A single app runs on both.
- An SSH key for each server you want to reach. Tunnels uses Apple's own
  `/usr/bin/ssh`, so there is nothing else to install.

## Install

1. Download `Tunnels-VERSION.dmg` from the
   [Releases page](https://github.com/k4but0s4n/tunnels/releases).
2. Open the DMG, then drag **Tunnels** onto **Applications**.
3. Open Tunnels from Applications. It has no Dock icon: look for its icon in
   the menu bar, at the top right of the screen.

The app is signed with a Developer ID certificate and notarized by Apple, so
macOS opens it without a warning. To check that by hand:

```bash
spctl -a -vv /Applications/Tunnels.app
```

The output should say `accepted` and `source=Notarized Developer ID`.

The first time a tunnel stops or comes back, macOS asks whether Tunnels may
send notifications. See [Notifications](user-guide.md#notifications) for
what it sends.

## Open at login

Turn on **Open at login** in the menu or in Settings. Tunnels registers itself
with macOS, and you can also see it in System Settings → General → Login
Items.

## The `tunnels` command (optional)

The app contains a command-line tool. To use it from Terminal, link it once:

```bash
sudo ln -sf /Applications/Tunnels.app/Contents/Helpers/tunnels /usr/local/bin/tunnels
```

Then run `tunnels --version` to check that it works. See
[Command line](command-line.md).

## Keys with a passphrase

Tunnels never asks for a passphrase or a password. If your key has a
passphrase, add it to the macOS Keychain once:

```bash
ssh-add --apple-use-keychain ~/.ssh/your_key
```

## Updating

Download the new DMG and drag Tunnels onto Applications again, replacing the
old copy. Quit Tunnels first. Your tunnels are kept, because they live in
`~/Library/Application Support/Tunnels/`, not inside the app. The
[changelog](../CHANGELOG.md) lists what changed in each version.

To see which version you have, look at the bottom of Settings, or run
`tunnels --version`.

## Removing

1. Quit Tunnels from its menu. Any tunnel it started closes.
2. Drag `/Applications/Tunnels.app` to the Trash.
3. Optionally, remove your tunnel list and the command link:

   ```bash
   rm -r ~/Library/Application\ Support/Tunnels
   sudo rm /usr/local/bin/tunnels
   ```

Tunnels never writes to `~/.ssh/config` or to your keys. The one file in
`~/.ssh` that can change is `known_hosts`. Tunnels itself does not write to
it, but `ssh` adds a server there when you accept its key in Terminal.
