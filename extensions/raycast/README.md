# Tunnels for Raycast

Search your tunnels from Raycast, as in the mockup:

- **↵ Start or stop** the selected tunnel.
- **⌘S Share a port**: a public HTTPS link through the free relay, for an
  hour, copied when it's up.
- **⌘C Copy local address**: `localhost:5433`, a `.localhost` name, or a
  share's link.
- **⌘K** for every action, including **Open in Tunnels**.

Each row shows its state in words (`Up · 12 min`, `Ready · connects when
used`, `Paused`, `Shared · 48 min left`) beside a coloured dot.

It needs the `tunnels` command (Tunnels › Settings › Advanced › Install). Set
its path in the extension's preferences if it isn't `/usr/local/bin/tunnels`.

```sh
cd extensions/raycast
npm install
npm run dev        # opens it in Raycast
```

The icon is in `assets/icon.png`.
