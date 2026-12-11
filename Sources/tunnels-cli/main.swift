import Foundation
import TunnelsCore

// `tunnels list | pause NAME | resume NAME | reconnect NAME | --version`
// Talks to the running app; when the app is not running, edits the saved
// list so the change applies at its next start.

func usage() -> Never {
    print("""
    Usage:
      tunnels list             Show each tunnel and its state
      tunnels pause NAME       Pause a tunnel
      tunnels resume NAME      Resume a tunnel
      tunnels reconnect NAME   Reconnect now (app must be running)
      tunnels --version        Show the version
    NAME is the tunnel's name (any case) or a unique start of it.
    """)
    exit(2)
}

func printList(_ list: [TunnelSummary]) {
    if list.isEmpty { print("No tunnels yet. Add one from the Tunnels menu."); return }
    let width = min(max(list.map(\.name.count).max() ?? 0, 4), 30)
    for s in list {
        let name = s.name.padding(toLength: width, withPad: " ", startingAt: 0)
        print("\(name)  \(s.status)")
        print("\(String(repeating: " ", count: width))  \(s.description)")
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }
args.removeFirst()
let name = args.isEmpty ? nil : args.joined(separator: " ")

switch cmd {
case "list", "pause", "resume", "reconnect":
    break
case "-h", "--help", "help":
    usage()
case "-v", "--version", "version":
    print("tunnels \(TunnelsVersion.string)")
    exit(0)
default:
    FileHandle.standardError.write("Unknown command \(cmd).\n".data(using: .utf8)!)
    usage()
}
if cmd != "list" && name == nil { usage() }

let client = ControlClient()
do {
    let resp = try client.send(ControlRequest(command: cmd, name: name))
    if let list = resp.tunnels { printList(list) }
    if let m = resp.message { (resp.ok ? print(m) : FileHandle.standardError.write((m + "\n").data(using: .utf8)!)) }
    exit(resp.ok ? 0 : 1)
} catch {
    // The app is not running: work on the saved file.
    let store = TunnelStore()
    let (list, warning) = store.load()
    if let w = warning { FileHandle.standardError.write((w + "\n").data(using: .utf8)!) }
    switch cmd {
    case "list":
        print("(Tunnels is not running; showing the saved list.)")
        printList(list.map {
            TunnelSummary(id: $0.id, name: $0.name, paused: $0.paused,
                          status: $0.paused ? "Paused" : "Will start with the app", description: Wording.describe($0))
        })
        exit(0)
    case "reconnect":
        FileHandle.standardError.write("Tunnels is not running. Open the app to connect.\n".data(using: .utf8)!)
        exit(1)
    default:
        do {
            let t = try TunnelManager.find(name!, in: list)
            var updated = list
            let i = updated.firstIndex { $0.id == t.id }!
            updated[i].paused = (cmd == "pause")
            try store.save(updated)
            print(cmd == "pause" ? "\(t.name) will stay paused when Tunnels starts." : "\(t.name) will start when Tunnels starts.")
            exit(0)
        } catch {
            FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
