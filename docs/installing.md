# Installing Tunnels

This page is about the Mac. For Linux (the .deb, the one-line
installer and the Omarchy panel), see [Tunnels on Linux](linux.md).

## What you need

- macOS 14 Sonoma or later.
- A Mac with Apple silicon or an Intel processor. A single app runs on both.
- An SSH key for each server you want to reach. Tunnels uses Apple's own
  `/usr/bin/ssh`, so there is nothing else to install.

## Install

With Homebrew:

```sh
brew trust k4but0s4n/tap                    # once: Homebrew asks you to trust taps that aren't its own
brew install --cask k4but0s4n/tap/tunnels
```

This installs the app and the `tunnels` command. Tunnels then updates itself.
Or by hand:

1. Download [Tunnels-5.5.1.dmg](https://github.com/k4but0s4n/tunnels/releases/download/v5.5.1/Tunnels-5.5.1.dmg).
2. Open the DMG, then drag **Tunnels** onto **Applications**.
3. Open Tunnels from Applications. Its window opens, and its icon shows in the
   menu bar, at the top right of the screen, for a glance and quick switches.

The app is signed with a Developer ID certificate and notarized by Apple, so
macOS opens it without a warning. To check that by hand:

```bash
spctl -a -vv /Applications/Tunnels.app
```

The output should say `accepted` and `source=Notarized Developer ID`.

On the first run, if `~/.ssh/config` lists servers, Tunnels offers to make
tunnels for them. See [First run](user-guide.md#first-run).

To let an AI you already use explain problems, connect it in **Settings › AI**.
It is optional: see [AI in Tunnels](ai.md).

The first time Tunnels starts, macOS asks whether it may send notifications.
See [Notifications](user-guide.md#notifications) for what it sends.

## Open at login

Turn on **Open at login** in **Settings › General**, or under the gear in the
menu. Your tunnels then come up without opening the window. Tunnels registers
itself with macOS, and you can also see it in System Settings → General → Login
Items.

## The `tunnels` command (optional)

The app contains a command-line tool. Open **Settings › Advanced** and press
**Install** next to **The tunnels command**. This puts a link in
`~/.local/bin`, and needs no password. If that folder is not on your `PATH`,
Settings shows the line to add to `~/.zshrc`. Or, to install it for every user:

```bash
sudo ln -sf /Applications/Tunnels.app/Contents/Helpers/tunnels /usr/local/bin/tunnels
```

Then run `tunnels --version` to check that it works. See
[Command line](command-line.md).

## Keys with a passphrase

Tunnels never asks for a passphrase or a password. If your key has a
passphrase, press **Unlock key…** when a tunnel says that the key is locked:
Terminal asks for the passphrase, once. Or add it to the macOS Keychain
yourself:

```bash
ssh-add --apple-use-keychain ~/.ssh/your_key
```

## Updating

Tunnels looks for a new version by itself and says so in the menu and in the
sidebar, also when macOS blocks notifications. **Settings › About and updates** has **Check
now** and the switch for the automatic check. An update ends your open
terminal sessions, and your tunnels come back by themselves.

By hand: quit Tunnels, download the new DMG and drag Tunnels onto
Applications again, replacing the old copy. Your tunnels are kept, because
they live in `~/Library/Application Support/Tunnels/`, not inside the app.
The [changelog](../CHANGELOG.md) lists what changed in each version.

To see which version you have, open **Settings › About and updates**, or run
`tunnels --version`.

## Removing

1. Quit Tunnels (⌘Q, or the gear in its menu). Every tunnel and session it
   started closes.
2. Drag `/Applications/Tunnels.app` to the Trash.
3. Optionally, remove your tunnel list and the command link:

   ```bash
   rm -r ~/Library/Application\ Support/Tunnels
   rm ~/.local/bin/tunnels     # or: sudo rm /usr/local/bin/tunnels
   ```

   If you turned on **Whole network** under Connect › Networks, first choose **Stop
   allowing whole networks…** at the bottom of that page.
   With Homebrew, `brew uninstall --cask tunnels` removes the app and the
   command. A terminal host's password, if you saved one, is in the Keychain
   as "Tunnels terminal password"; delete it in Keychain Access.

Tunnels never writes to `~/.ssh/config` or changes a key you have. In
`~/.ssh`, `known_hosts` changes only when you confirm a server's fingerprint
or forget a server, and a new key appears only when you press **Generate
key**. Both stay after you remove the app, just as they would for ssh.
