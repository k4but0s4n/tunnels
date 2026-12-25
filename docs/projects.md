# Project tunnels: `.tunnels.toml`

Put the tunnels a project needs in a `.tunnels.toml` file at the root of its
repository, and everyone on the team gets the same ones:

```toml
# Tunnels this project needs. https://github.com/k4but0s4n/tunnels
[[tunnel]]
name = "Staging DB"
server = "deploy@db.staging.example.net"   # or a Host from ~/.ssh/config
forward = "5433:localhost:5432"             # like ssh -L LOCAL:HOST:PORT
env = { DATABASE_URL = "postgres://app@localhost:5433/app" }

[[tunnel]]
name = "Redis"
server = "staging"                          # a Host in ~/.ssh/config
forwards = ["6380:cache:6379", "8025:8025"]
env = { REDIS_URL = "redis://localhost:6380" }
```

Each `[[tunnel]]` takes:

| Key | |
|---|---|
| `name` | What Tunnels shows. |
| `server` | `user@host`, `user@host:port`, or a `Host` from `~/.ssh/config`. |
| `port` | The SSH port, if not 22 or in `server`. |
| `forward` / `forwards` | One or more `LOCAL:HOST:PORT` (or `LOCAL:PORT` for the server itself). |
| `socks` | A SOCKS proxy on this local port. |
| `env` | Variables `tunnels run` sets for your command. `{port}` is the tunnel's port on this computer. You see each value before you approve the file. `PATH`, `BASH_ENV`, `LD_…` and `DYLD_…` can't be set. |
| `key` | Optional: the path of the key file to use, such as `"~/.ssh/acme_ed25519"`, if each person has it. Never the key itself. |

## Terminal snippets

A project can also give the built-in terminal its commands:

```toml
[[snippet]]
name = "Tail the app log"
command = "journalctl -fu acme-web"
server = "deploy@db.staging.example.net"   # optional: only in tabs on this server
```

They show under **Snippets** and in ⌘K with the project's name, once the
project's tunnels are added. Because the repository wrote them and not you,
they always show the command and ask before they run.

## Running

```sh
tunnels run -- npm run dev
```

starts the project's tunnels, waits until they're up (30 seconds at most), sets
the `env` variables, runs your command, and pauses the tunnels it started when
the command ends. With no command, it prints `export` lines instead:
`eval "$(tunnels run)"`.

`tunnels up` and `tunnels down` start or pause the project's tunnels without
running anything. `tunnels project` shows the file and adds its tunnels,
paused, without running anything. On the Mac, the window shows them under the
project's name, with the variables each one sets, and the `tunnels run` command
to copy.

## Start them in the folder

A project's tunnels can start when you `cd` into its folder. That takes two
yeses and one line:

1. `tunnels project` shows the file and asks whether to add its tunnels, and
   then whether to start them when you enter the folder.
2. Your shell needs a line that tells Tunnels where you are. Add it yourself;
   Tunnels never changes your shell's files:

   ```sh
   eval "$(tunnels hook zsh)"      # ~/.zshrc
   eval "$(tunnels hook bash)"     # ~/.bashrc
   tunnels hook fish | source      # ~/.config/fish/config.fish
   ```

```
$ cd acme-web
tunnels ● Staging DB, Redis: starting  (2 logins)
$ cd ..
tunnels ‖ Staging DB, Redis: pausing in 30 seconds
```

- It starts only tunnels that are in your list, paused, and still as the file
  says. For one that you edited, or saved from an earlier file, run `tunnels up`.
  What you started
  yourself, also with `tunnels up`, isn't paused when you leave.
- They are paused 30 seconds after the last shell left the folder or its window
  closed, so `cd ..` and back is one login. Every start counts toward the login
  limit.
- It never sets a variable and never runs a command from the file. For that
  there is `tunnels run`.
- With a file that you haven't approved, or that changed since, it starts
  nothing and says so once. `tunnels project` shows what is different.
- On the Mac, **Settings › Advanced** has a switch for each project, and copies
  the line for your shell. In the Linux window, press **Project** beside the
  project's group. Without either, run `tunnels project` again and answer no.

## Safety

- **Nothing connects until you approve the file**, once, in the terminal or in
  the Linux window (**Tunnels from a project** in its menu). If
  the file changes in any way, Tunnels asks again.
- **Entering a folder logs in only after a second yes**, for that file exactly
  as it was then.
- **The key is always yours.** A project file can only name the *path* of a
  key file, used if that file exists on your computer; otherwise Tunnels uses
  the one `~/.ssh/config` sets for the server, or `~/.ssh/id_ed25519`. You can
  change it in the tunnel's settings, and that choice stays.
- **Only forwards to this computer.** A project file can't open a reverse
  forward or share a port of yours.
- The login limit, host-key checks and every other rule apply as for any
  tunnel.
