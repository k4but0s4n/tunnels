# Tunnels for VS Code and Cursor

Your SSH tunnels and shares in the sidebar, next to your code.

- **This project's tunnels** from its `.tunnels.toml`, with **tunnels up** to
  start them (the first time, a terminal asks you to approve the file).
- Every other tunnel under **Personal**. Click one to copy its address
  (`localhost:5433`, or a share's `https://` link); the ▶ button starts or
  pauses it.
- **Share port…**: a public HTTPS link for a local port, through the free
  relay, for an hour.
- **Open in Tunnels**: the Mac app's window.
- The status bar shows `Tunnels: 2 up · 1 shared`.
- In the command palette: **Tunnels: Start…**, **Tunnels: Stop…**,
  **Tunnels: Share port…**.

It needs the `tunnels` command: install it from the Mac app (Settings ›
Advanced), or with `tunnelsd` on Linux. If it isn't on your `PATH`, set
**Tunnels: Path**.

The extension only runs `tunnels`; it never sees a key or a password.

## Install from the repository

```sh
cd extensions/vscode
npx @vscode/vsce package
code --install-extension tunnels-0.1.0.vsix     # or: cursor --install-extension …
```
