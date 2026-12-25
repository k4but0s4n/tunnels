# AI agents (MCP)

`tunnels mcp` is a [Model Context Protocol](https://modelcontextprotocol.io)
server, so an AI coding agent such as Claude Code or Cursor can see your
tunnels and ask to start one when it needs the staging database.

```sh
claude mcp add tunnels -- tunnels mcp
```

For Cursor or VS Code, add a server with the command `tunnels` and the argument
`mcp` in their MCP settings.

On the Mac and in the Linux window, **Settings › AI agents** has the command with a **Copy** button,
and **Show an example** shows what you'll see when an agent asks, such as
Claude Code asking to start "Staging DB".

## What an agent can do

| Tool | Asks you? |
|---|---|
| `list_tunnels`: names, states, routes and addresses | No |
| `stop_tunnel`: pause one | No |
| `start_tunnel`: resume one | **Yes**, unless you chose *Always allow in this project* |
| `share_port`: a public HTTPS address for a local port, for 1 hour, through the free relay | **Yes, every time** |
| `list_requests`: the webhook inspector's list for a share | No |

On the Mac, a window asks: **Allow once**, **Always allow in this project**
(start only), or **Deny**. The Linux window asks the same, and a notification
brings you to it when it is closed. In a terminal on Linux, `tunnels agents`
lists the questions and `tunnels agents allow|always|deny ID` answers, and asks
you to type yes. On the Mac the command can only say no: yes comes from the
window. A question nobody answers in 2
minutes is dropped, and nothing starts.

`tunnels agents forget` takes back every *always allow*. In the Linux window,
**Settings → AI agents** takes them back one folder at a time.

## What an agent can't do with these tools

- See or choose a key, a password, or a server's address beyond the tunnel's
  name and route.
- Add, edit or remove tunnels.
- Get around the login limit or host-key checks: an allowed start is the same
  as you pressing Resume.

## An agent that can run commands

The questions cover the tools above. An agent that you also let run commands
on your computer works as you: it can run `tunnels resume NAME` or any other
`tunnels` command, or `ssh` itself, without a question from Tunnels. Have the
agent ask before it runs `tunnels` and `ssh` commands (its own permission
settings do this), or don't let it run commands.

`list_requests` returns what visitors to a public address wrote. Tunnels
removes control characters and tells the agent to treat it as data, but be
careful with an agent that acts on it by itself.
