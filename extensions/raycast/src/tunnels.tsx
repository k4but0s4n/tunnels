// Tunnels for Raycast: search tunnels, start or stop, copy the address, share
// a port. It only runs the `tunnels` command; it never sees a key.
import {
  Action,
  ActionPanel,
  Clipboard,
  Color,
  Form,
  Icon,
  List,
  getPreferenceValues,
  showToast,
  Toast,
  useNavigation,
} from "@raycast/api";
import { execFile } from "child_process";
import { useCallback, useEffect, useState } from "react";

type Summary = {
  id: string;
  name: string;
  paused: boolean;
  status: string;
  state?: string;
  route?: string;
  url?: string;
  share?: boolean;
  stopsAt?: number;
  mode?: string;
  localPort?: number;
};

function run(args: string[], timeout = 15000): Promise<string> {
  const { tunnelsPath } = getPreferenceValues<{ tunnelsPath?: string }>();
  return new Promise((resolve, reject) => {
    execFile(tunnelsPath || "/usr/local/bin/tunnels", args, { timeout }, (err, stdout, stderr) => {
      if (err) reject(new Error((stderr || stdout || err.message).trim()));
      else resolve(stdout);
    });
  });
}

/** "Up · 12 min", "Ready · connects when used", "Shared · 48 min left": in words, not colour alone. */
export function statusLine(t: Summary, now = Date.now() / 1000): string {
  if (t.share && t.state === "up") {
    const left = t.stopsAt ? Math.max(0, Math.round((t.stopsAt - now) / 60)) : null;
    return left === null ? "Shared" : `Shared · ${left} min left`;
  }
  if (t.state === "standby" && t.mode) return "Ready · connects when used";
  return t.status;
}

function dot(t: Summary): Color {
  if (t.state === "failed") return Color.Red;
  if (t.state === "paused") return Color.Orange;
  if (t.share || t.state === "standby") return Color.Blue;
  if (t.state === "up") return Color.Green;
  return Color.SecondaryText;
}

/** The route shown under the name: a share's link, else where it listens here. */
export function subtitle(t: Summary): string {
  if (t.share && t.url) return t.url;
  if (t.url && !t.url.startsWith("https://") && t.url.includes(".localhost")) return t.url.replace(/^https?:\/\//, "");
  if (t.localPort) return `localhost:${t.localPort}`;
  return t.route ?? "";
}

function ShareForm({ onDone }: { onDone: () => void }) {
  const { pop } = useNavigation();
  return (
    <Form
      actions={
        <ActionPanel>
          <Action.SubmitForm
            title="Share"
            icon={Icon.Globe}
            onSubmit={async (v: { port: string }) => {
              const toast = await showToast({ style: Toast.Style.Animated, title: `Sharing port ${v.port}…` });
              try {
                const out = await run(["share", "--relay", v.port, "--for", "1h"], 60000);
                const url = out.match(/https:\/\/\S+/)?.[0];
                if (url) await Clipboard.copy(url);
                toast.style = Toast.Style.Success;
                toast.title = url ? "Link copied" : "Shared";
                toast.message = url ?? out.trim().split("\n").pop();
              } catch (e) {
                toast.style = Toast.Style.Failure;
                toast.title = "Couldn't share";
                toast.message = (e as Error).message;
              }
              onDone();
              pop();
            }}
          />
        </ActionPanel>
      }
    >
      <Form.TextField id="port" title="Port on this Mac" placeholder="3000" />
      <Form.Description text="A public HTTPS link through the free relay localhost.run, for 1 hour. Traffic passes through their servers." />
    </Form>
  );
}

export default function Command() {
  const [items, setItems] = useState<Summary[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setItems(JSON.parse(await run(["list", "--json"])));
      setError(null);
    } catch (e) {
      setError((e as Error).message);
    }
    setLoading(false);
  }, []);

  useEffect(() => {
    load();
    const t = setInterval(load, 3000);
    return () => clearInterval(t);
  }, [load]);

  async function toggle(t: Summary) {
    const verb = t.paused ? "resume" : "pause";
    try {
      await run([verb, t.id]);
      await showToast({ style: Toast.Style.Success, title: t.paused ? `Starting ${t.name}` : `Paused ${t.name}` });
    } catch (e) {
      await showToast({ style: Toast.Style.Failure, title: "Tunnels said no", message: (e as Error).message });
    }
    load();
  }

  return (
    <List isLoading={loading} searchBarPlaceholder="Search tunnels">
      {error ? (
        <List.EmptyView icon={Icon.Plug} title="Tunnels isn't running" description={error} />
      ) : (
        <List.Section title="Tunnels">
          {items.map((t) => (
            <List.Item
              key={t.id}
              title={t.name}
              subtitle={subtitle(t)}
              icon={{ source: Icon.CircleFilled, tintColor: dot(t) }}
              accessories={[{ text: statusLine(t) }]}
              keywords={[t.route ?? "", t.url ?? ""]}
              actions={
                <ActionPanel>
                  <Action title="Start or Stop" icon={t.paused ? Icon.Play : Icon.Pause} onAction={() => toggle(t)} />
                  <Action.Push
                    title="Share a Port"
                    icon={Icon.Globe}
                    shortcut={{ modifiers: ["cmd"], key: "s" }}
                    target={<ShareForm onDone={load} />}
                  />
                  <Action.CopyToClipboard
                    title="Copy Local Address"
                    content={subtitle(t)}
                    shortcut={{ modifiers: ["cmd"], key: "c" }}
                  />
                  <Action.OpenInBrowser title="Open in Tunnels" url="tunnels://open" icon={Icon.AppWindow} />
                </ActionPanel>
              }
            />
          ))}
        </List.Section>
      )}
    </List>
  );
}
