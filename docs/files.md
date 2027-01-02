# Files and settings

All of Tunnels' files are in one folder:

```
~/Library/Application Support/Tunnels/     on the Mac
~/.config/tunnels/                         on Linux ($XDG_CONFIG_HOME/tunnels)
```

The folder can be read only by you (mode 700), and so can each file in it
(mode 600).

| File | What it is |
| --- | --- |
| `tunnels.json` | The tunnel list, including which tunnels are paused. Mode 600. |
| `hosts.json` | The terminal hosts you saved, with their group, tags, options and theme. One made from an entry in `~/.ssh/config` also keeps that entry's name. A password is never here: it is in the Keychain. Mac only. |
| `identities.json` | Identities: a user and a way to log in shared by several hosts. Mac only. |
| `snippets.json`, `terminal-recents.json` | Your snippets, and the hosts you connected to last (up to 500). Mac only. |
| `workspaces.json`, `last-sessions.json` | Your workspaces, and the sessions that were open last: names, folders, layout and a command that waits, never what a session printed. Mac only. |
| `server-checks.json` | What **Keys** found: each server's software, encryption and ways to log in, the public keys that can log in where you read them and the names you gave them, and the web consoles you added. No key that opens anything. Mac only. |
| `encryption.json` | Which servers Tunnels may only reach with post-quantum encryption. |
| `ways.json` | The other ways to reach a server, for a tunnel that has more than one. Mac only. |
| `monitored.json` | The servers you chose to monitor all the time: which entry of your Terminal list, its user and address. No key and no password. Mac only. |
| `server-health.json` | The last readings of your servers and a week of how full their disks were. Mac only. |
| `proxmox-health.json` | The last readings of what your Proxmox servers and ESXi hosts have, and a week of how full their disks and memory were. Mac only. |
| `proxmox.json` | Your Proxmox servers and ESXi hosts: address, the ID of the token or the name of the user, the certificate you confirmed, and whether agents may read it. The secret or password is in the Keychain. Mac only. |
| `sase.json` | Your SASE tenants: name, where it is hosted, workspace, how their MCP server runs, and what each said last. The API key is in the Keychain. Mac only. |
| `sase-changes.json` | What you changed in a SASE tenant from this Mac in the last 30 days, so that it can be put back: the names you typed or chose, and for a list of rules, a group's members or an object what was there before. No key and no token. Mac only. |
| `sase/` | The MCP packages you chose, unpacked. One that no tenant uses is deleted. Mac only. |
| `setup.json` | Which of your computers keep the same setup, what they share, and its changes in the last 30 days. It holds the tunnels, hosts and snippets that changed, with the paths of your keys, but no key and no password. Mac only. |
| `open-with.json` | Which app opens each service, and your own rules. |
| `projects.json` | The `.tunnels.toml` files you approved, and which version of each. |
| `agents.json` | The projects where an AI agent may always start a tunnel. |
| `agents-lately.json` | The last things AI agents asked or did, and when each was last used, for **Settings › AI**. |
| `ai.json` | The AIs you connected (which kind, the account's address, the model) and what a question may include. Never a key or a sign-in: those are in the Keychain or the keyring. |
| `agent-keys/` | The public halves of keys that live in an ssh agent. |
| `relay_ed25519` | A key made only for sharing through a free relay. |
| `widget.json` | Mac only: what the desktop widgets show: the names and states of your tunnels, networks and servers, their last hour of traffic, and how full the servers are. Also what each tunnel connects (`localhost:5433 → db:5432`), the public address of a share that is on, the names of your open Terminal sessions, and the last things that happened. No address of a network under Connect, no key and no password. A server that has no name of its own, as it is only used by a tunnel, is there by its address, as on the **Servers** page. |
| `control.sock` | The local socket that the `tunnels` command talks to. It exists only while the app runs. On Linux it is `$XDG_RUNTIME_DIR/tunnels.sock` instead. |
| `removed.json` | Tunnels removed in the last 30 days (at most 50), for Undo, **Recently removed** and `tunnels restore`. Mode 600. |
| `tunnels.v1-backup.json` | A copy of a `tunnels.json` in another format version (older, or from a newer Tunnels), kept once before Tunnels rewrites it. |
| `children.pids` | The ssh processes that are running, so that Tunnels can clean them up after a crash. |
| `history.json` | When each tunnel was up, down or paused in the last 24 hours, for the history bar. |
| `settings.json` | Linux only: the two notification switches (`notifyStops`, `notifyBack`) and the daily update check (`checkUpdates`). The Mac keeps its settings in its own preferences. |
| `update.json` | Linux only: when the update check last ran, the latest version it found, and the last version you were told about (so each is announced once). |
| `tunnels.unreadable-<time>.json` | A list that could not be read, set aside (see below). |

To use another folder, for example to run two copies side by side, set
`TUNNELS_HOME` in the environment of both the app and the command.

## `tunnels.json`

Tunnels writes the file atomically, as pretty-printed JSON with sorted keys.
Version 2 looks like this:

```json
{
  "tunnels" : [
    {
      "forwards" : [
        {
          "id" : "6E1B…",
          "kind" : "local",
          "listenPort" : 9443,
          "targetHost" : "localhost",
          "targetPort" : 9443
        }
      ],
      "host" : "server.example.com",
      "id" : "0C2F…",
      "keyPath" : "/Users/me/.ssh/id_ed25519",
      "name" : "Cloud web",
      "paused" : false,
      "port" : 22,
      "user" : "deploy"
    }
  ],
  "version" : 2
}
```

**Tunnel fields**

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | UUID | Made up when missing. |
| `name` | string | Defaults to `host`. |
| `host` | string | Required. The server's name or address. |
| `port` | number | Defaults to 22. |
| `user` | string | The user to log in as. |
| `keyPath` | string | The path to the private key. The key itself is never stored. |
| `forwards` | array | See below. |
| `jump` | object | Optional: `host`, `port` (default 22), `user`, `keyPath`. |
| `sshConfigHost` | string | Optional: the `Host` from `~/.ssh/config` it was made from. |
| `paused` | bool | Defaults to `false`. |

**Forward fields**

| Field | Meaning |
| --- | --- |
| `kind` | `local` (`-L`), `remote` (`-R`) or `dynamic` (SOCKS, `-D`). |
| `listenPort` | Local and SOCKS: the port on this Mac. Remote: the port on the server. |
| `bindAddress` | Remote only, optional: the address the server listens on. Missing means `localhost`. |
| `targetHost`, `targetPort` | Where the traffic goes. For `local`, as the server sees it. For `remote`, as this Mac sees it. Not used for `dynamic`. |

**Older and newer files**

- Version 1, the first format, was a bare array with one forward per tunnel,
  `identityFile` and `enabled`. It is still read, and it is rewritten as
  version 2 on the next save.
- A file from a newer version of Tunnels is read as far as this version
  understands it.
- A file that cannot be read is never overwritten. It is moved aside as
  `tunnels.unreadable-<time>.json`, the app starts with an empty list, and
  it tells you so.

You can edit the file by hand while Tunnels is closed.

## Import and export

**Settings › General › Export…** (also **File › Export Tunnels…**) writes the
list in the same format, with every tunnel set to not paused. **Import…** adds
tunnels from such a file, with new ids so that they never clash with the
tunnels you have. The file holds key paths, not keys, so the keys must be at
the same paths on the other Mac. A share's password is left out; importing
gives that share a new password, which you find in its details.

## Things Tunnels reads, and rarely writes

- `~/.ssh/config`, and the files it `Include`s, are read when you pick a
  `Host` in the editor.
- Your key files: Tunnels reads the start of each one to check whether it
  has a passphrase, and asks `ssh-keygen` for its fingerprint.
- `~/.ssh/known_hosts` is read by `ssh` itself. Tunnels reads it to tell
  whether a server is known. It writes to it when you
  check a new server's fingerprint and press **It matches**, it adds that
  server's key at the end, as ssh does. It removes a server's lines only when
  you forget that server under **Known servers** (`ssh-keygen -R`, which keeps
  a `known_hosts.old`).

## The control socket

`control.sock` is a Unix socket in the folder above, so only you can reach
it. Each request is one line of JSON, and so is each answer:

```json
{"command":"pause","name":"Cloud web"}
```

```json
{"ok":true,"message":"Paused Cloud web."}
```

`command` is `list`, `pause`, `resume`, `reconnect` and others. A `list` answer
carries `tunnels`, an array of `{id, name, paused, status, description}`.
This protocol is internal and may change between versions. In scripts, use
`tunnels status --json` or `tunnels watch`.
