# AI agents (MCP)

`tunnels mcp` is a [Model Context Protocol](https://modelcontextprotocol.io)
server, so an AI coding agent such as Claude Code or Cursor can see your
tunnels and ask to start one when it needs the staging database.

On the Mac and in the Linux window, **Settings › AI › Agents that use
Tunnels** lists the agents it found on your computer: Claude Code, Codex and
Grok Build. **Connect…** runs the agent's own command that adds Tunnels to its
list, and **Remove** takes it out again. For Cursor, VS Code, Antigravity or
another agent, **Copy** gives you the settings to paste where it keeps its MCP
servers.

By hand it is:

```sh
claude mcp add --scope user tunnels -- tunnels mcp
codex mcp add tunnels -- tunnels mcp
grok mcp add tunnels -- tunnels mcp
```

This works with every plan, because the agent stays in its own app. For an AI
inside Tunnels, see [AI in Tunnels](ai.md).

## What an agent can do

| Tool | Asks you? |
|---|---|
| `list_tunnels`: names, states, routes and addresses | No |
| `explain_tunnel`: why one doesn't work: its state, its problem and the end of its log, with names left in. The agent draws its own conclusion; no other AI is asked | No |
| `stop_tunnel`: pause one | No |
| `start_tunnel`: resume one | **Yes**, unless you chose *Always allow in this project* |
| `suggest_tunnel`: a new tunnel, with a reason. You get the filled-in form, check the server and choose the key | **Yes, every time** |
| `share_port`: a public HTTPS address for a local port, for 1 hour, through the free relay | **Yes, every time** |
| `list_requests`: the webhook inspector's list for a share | No |
| `proxmox_status`, on the Mac: the hosts, VMs, containers and storage of your Proxmox servers and ESXi hosts, only those with **Agents may read it** on. It can't change anything | No |

On the Mac, a window asks: **Allow once**, **Always allow in this project**
(start only), or **Deny**. The Linux window asks the same, and a notification
brings you to it when it is closed. In a terminal on Linux, `tunnels agents`
lists the questions and `tunnels agents allow|always|deny ID` answers, and asks
you to type yes. On the Mac the command can only say no: yes comes from the
window. A question nobody answers in 2
minutes is dropped, and nothing starts or is added.

Under **Lately**, the same page shows what agents asked and did, and how each
was allowed.

`tunnels agents forget` takes back every *always allow*. In the Linux window,
**Settings → AI**, **Asks you** beside **Start a tunnel** takes them back one
folder at a time, also on the Mac.

## What an agent can't do with these tools

- See or choose a key, a password, or a server's address beyond the tunnel's
  name and route.
- Add, edit or remove tunnels. A suggestion adds nothing until you save the
  form.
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
