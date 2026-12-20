// Tunnels for VS Code and Cursor. Plain JavaScript, no dependencies: it runs
// the `tunnels` command and shows what it says. Nothing here sees a key.
"use strict";
const vscode = require("vscode");
const { execFile } = require("child_process");
const path = require("path");

const REFRESH_MS = 3000;

/** Runs `tunnels ARGS…` and resolves with stdout; rejects with its message. */
function run(args, timeout = 15000) {
  const exe = vscode.workspace.getConfiguration("tunnels").get("path") || "tunnels";
  return new Promise((resolve, reject) => {
    execFile(exe, args, { timeout, cwd: projectFolder() || undefined }, (err, stdout, stderr) => {
      if (err) reject(new Error((stderr || stdout || err.message).trim()));
      else resolve(stdout);
    });
  });
}

/** The first workspace folder, where `tunnels up` looks for .tunnels.toml. */
function projectFolder() {
  const f = vscode.workspace.workspaceFolders;
  return f && f.length ? f[0].uri.fsPath : null;
}

/** "Up · 12 min", "Shared", "Paused"… in words, never by colour alone. */
function statusWord(t) {
  if (t.share && t.state === "up") return t.url && t.url.startsWith("https://") ? "Shared" : "Sharing…";
  switch (t.state) {
    case "up": return "Up";
    case "paused": return "Paused";
    case "failed": return "Stopped";
    case "standby": return "Ready";
    default: return t.status || t.state || "";
  }
}

function icon(t) {
  const color = t.state === "failed" ? "charts.red"
    : t.state === "paused" ? "charts.yellow"
    : t.share && t.state === "up" ? "charts.blue"
    : t.state === "up" ? "charts.green" : "descriptionForeground";
  return new vscode.ThemeIcon(t.state === "paused" ? "debug-pause" : "circle-filled", new vscode.ThemeColor(color));
}

/** What to copy: a share's address, else localhost:PORT. */
function address(t) {
  if (t.share && t.url) return t.url;
  if (t.localPort) return `localhost:${t.localPort}`;
  return t.url || "";
}

class TunnelsTree {
  constructor() {
    this.items = [];
    this.error = null;
    this._onDidChange = new vscode.EventEmitter();
    this.onDidChangeTreeData = this._onDidChange.event;
  }

  set(items, error) {
    this.items = items;
    this.error = error;
    this._onDidChange.fire();
  }

  getTreeItem(e) { return e; }

  getChildren(parent) {
    if (this.error) return [];
    const folder = projectFolder();
    const mine = this.items.filter((t) => folder && t.project === folder);
    const others = this.items.filter((t) => !(folder && t.project === folder));
    if (parent) return parent.children;
    const make = (t) => {
      const i = new vscode.TreeItem(t.name);
      i.description = statusWord(t);
      i.tooltip = new vscode.MarkdownString(`**${t.name}** · ${t.status}\n\n${t.route || ""}${t.url ? `\n\n${t.url}` : ""}`);
      i.iconPath = icon(t);
      i.contextValue = t.share ? "tunnel share" : "tunnel";
      i.command = { command: "tunnels.copyItem", title: "Copy address", arguments: [i] };
      i.tunnel = t;
      // The route under the name, as in the mockup.
      const route = t.share && t.url ? t.url : t.route;
      if (route) i.description = `${statusWord(t)} · ${route}`;
      return i;
    };
    if (!mine.length) return others.map(make);
    const section = (label, list, open) => {
      const s = new vscode.TreeItem(label, open ? vscode.TreeItemCollapsibleState.Expanded : vscode.TreeItemCollapsibleState.Collapsed);
      s.children = list.map(make);
      s.contextValue = "section";
      return s;
    };
    const out = [section(`${path.basename(folder)} · .tunnels.toml`, mine, true)];
    if (others.length) out.push(section("Personal", others, false));
    return out;
  }
}

function activate(context) {
  const tree = new TunnelsTree();
  const view = vscode.window.createTreeView("tunnels.list", { treeDataProvider: tree });
  const bar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
  bar.command = "tunnels.list.focus";
  context.subscriptions.push(view, bar);

  async function refresh() {
    try {
      const list = JSON.parse(await run(["list", "--json"]));
      tree.set(list, null);
      const folder = projectFolder();
      vscode.commands.executeCommand("setContext", "tunnels.hasProject",
        !!folder && require("fs").existsSync(path.join(folder, ".tunnels.toml")));
      const up = list.filter((t) => t.state === "up" && !t.share).length;
      const shared = list.filter((t) => t.state === "up" && t.share).length;
      bar.text = `$(arrow-swap) Tunnels: ${up} up${shared ? ` · ${shared} shared` : ""}`;
      bar.tooltip = list.map((t) => `${t.name}: ${t.status}`).join("\n");
      bar.show();
      view.description = folder && list.some((t) => t.project === folder) ? `${path.basename(folder)} · .tunnels.toml` : undefined;
    } catch (e) {
      tree.set([], e.message);
      bar.text = "$(arrow-swap) Tunnels: not running";
      bar.tooltip = e.message;
      bar.show();
    }
  }

  async function pick(placeholder, filter) {
    const list = tree.items.filter(filter);
    if (!list.length) { vscode.window.showInformationMessage("No tunnel fits."); return null; }
    const choice = await vscode.window.showQuickPick(
      list.map((t) => ({ label: t.name, description: statusWord(t), detail: t.route, t })),
      { placeHolder: placeholder });
    return choice ? choice.t : null;
  }

  async function act(args, done) {
    try {
      const out = await run(args, 120000);
      vscode.window.showInformationMessage(done || out.trim().split("\n").pop() || "Done.");
    } catch (e) {
      vscode.window.showErrorMessage(e.message);
    }
    refresh();
  }

  const reg = (id, fn) => context.subscriptions.push(vscode.commands.registerCommand(id, fn));
  reg("tunnels.refresh", refresh);
  reg("tunnels.up", () => {
    // Approving a project file needs a terminal the first time.
    const term = vscode.window.createTerminal({ name: "Tunnels", cwd: projectFolder() || undefined });
    term.sendText("tunnels up");
    term.show();
    setTimeout(refresh, 1500);
  });
  reg("tunnels.down", () => act(["down"]));
  reg("tunnels.start", async () => {
    const t = await pick("Start a tunnel", (t) => t.state !== "up");
    if (t) act(["resume", t.id]);
  });
  reg("tunnels.stop", async () => {
    const t = await pick("Pause a tunnel", (t) => t.state !== "paused");
    if (t) act(["pause", t.id]);
  });
  reg("tunnels.toggleItem", (item) => {
    const t = item && item.tunnel;
    if (t) act([t.state === "paused" ? "resume" : "pause", t.id]);
  });
  reg("tunnels.copyItem", async (item) => {
    const a = item && item.tunnel && address(item.tunnel);
    if (!a) return;
    await vscode.env.clipboard.writeText(a);
    vscode.window.setStatusBarMessage(`Copied ${a}`, 2500);
  });
  reg("tunnels.requestsItem", async (item) => {
    if (!item || !item.tunnel) return;
    try {
      const out = await run(["requests", item.tunnel.id]);
      const doc = await vscode.workspace.openTextDocument({ content: out, language: "log" });
      vscode.window.showTextDocument(doc, { preview: true });
    } catch (e) { vscode.window.showErrorMessage(e.message); }
  });
  reg("tunnels.share", async () => {
    const port = await vscode.window.showInputBox({
      prompt: "Share a port on this computer through the free relay (localhost.run), for 1 hour",
      placeHolder: "3000",
      validateInput: (v) => (/^\d+$/.test(v) && +v > 0 && +v < 65536 ? null : "A port number, such as 3000"),
    });
    if (!port) return;
    await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: `Sharing port ${port}…` }, async () => {
      try {
        const out = await run(["share", "--relay", port, "--for", "1h"], 60000);
        const m = out.match(/https:\/\/\S+/);
        if (m) {
          await vscode.env.clipboard.writeText(m[0]);
          const open = await vscode.window.showInformationMessage(`Shared at ${m[0]} (copied).`, "Open");
          if (open) vscode.env.openExternal(vscode.Uri.parse(m[0]));
        } else {
          vscode.window.showInformationMessage(out.trim());
        }
      } catch (e) { vscode.window.showErrorMessage(e.message); }
    });
    refresh();
  });
  reg("tunnels.open", () => vscode.env.openExternal(vscode.Uri.parse("tunnels://open")));

  refresh();
  const timer = setInterval(() => { if (view.visible || bar) refresh(); }, REFRESH_MS);
  context.subscriptions.push({ dispose: () => clearInterval(timer) });
  context.subscriptions.push(vscode.workspace.onDidChangeWorkspaceFolders(refresh));
}

function deactivate() {}

module.exports = { activate, deactivate, statusWord, address };
