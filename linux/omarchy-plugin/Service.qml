import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// One `tunnels watch` for the whole shell, however many monitors draw the bar
// widget. tunnelsd pushes a JSON line whenever anything changes, so nothing
// here polls. When the service is not running the watch exits; it is retried
// with a growing wait (2 s up to 30 s), which costs one short process each
// time and nothing while tunnelsd runs.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property var settings: ({})

  readonly property string command: {
    var c = settings && settings.command ? String(settings.command) : "tunnels"
    return c.length > 0 ? c : "tunnels"
  }

  // Live state, from the last line tunnelsd sent.
  property bool running: false
  property bool everConnected: false
  property var tunnels: []
  property string overall: "empty"
  // A newer release, when tunnelsd's daily check found one ("" otherwise).
  property string newVersion: ""
  // The last action's answer ("Paused Cloud web.") or problem.
  property string message: ""
  property bool messageIsError: false

  property int _retryMs: 2000

  readonly property int upCount: tunnels.filter(function(t) { return t.state === "up" }).length
  readonly property int pausedCount: tunnels.filter(function(t) { return t.state === "paused" }).length
  readonly property int failedCount: tunnels.filter(function(t) { return t.state === "failed" }).length
  readonly property int waitingCount: tunnels.filter(function(t) {
    return t.state === "waiting" || t.state === "connecting" || t.state === "offline"
  }).length

  function apply(line) {
    var s = String(line || "").trim()
    if (s.length === 0) return
    var r
    try { r = JSON.parse(s) } catch (e) { return }
    root.tunnels = Model.sortByGroup(Array.isArray(r.tunnels) ? r.tunnels : [])
    root.overall = r.overall ? String(r.overall) : "empty"
    root.newVersion = r.update ? String(r.update) : ""
    root.running = true
    root.everConnected = true
    root._retryMs = 2000
  }

  // `tunnels <args…>` as a command line. ~/.local/bin is added to PATH, where
  // the install script puts it, since the shell's own PATH may not have it.
  function argv(args) {
    return ["sh", "-c", 'PATH="$PATH:$HOME/.local/bin"; exec "$0" "$@"', root.command].concat(args)
  }

  // Runs `tunnels <args…>` and shows its one-line answer.
  function run(args) {
    var argv = root.argv(args)
    if (action.running) {
      root._queue.push(argv)
      return
    }
    action.command = argv
    action.running = true
  }
  property var _queue: []

  // A short note under the list that goes away by itself.
  function say(text, isError) {
    root.message = text || ""
    root.messageIsError = !!isError
    clearMessage.restart()
  }

  function toggle(t) { if (t) run([t.paused ? "resume" : "pause", t.id]) }
  function reconnect(t) { if (t) run(["reconnect", t.id]) }
  function pauseAll() { run(["pause-all"]) }
  function resumeAll() { run(["resume-all"]) }
  function setAllPaused(paused) { paused ? pauseAll() : resumeAll() }
  // Pauses the group when any of it runs, else resumes it.
  function toggleGroup(group) {
    if (!group) return
    run([Model.anyActive(Model.groupMembers(root.tunnels, group)) ? "pause" : "resume", "@" + group])
  }
  function undoRemove(id) { if (id) run(["restore", id]) }

  // Opens `tunnels ui` (floating, like Omarchy's other TUIs).
  function openUi(extra) {
    Quickshell.execDetached(root.argv(["ui"].concat(extra || [])))
  }
  // The window, when the tunnels-app package is installed; else `tunnels ui`.
  function openApp(t) { Quickshell.execDetached(root.argv(["app", "--or-ui"].concat(t ? [t.id] : []))) }
  // `tunnels update` opens in a terminal (it may ask for a password).
  function installUpdate() { Quickshell.execDetached(root.argv(["update"])) }
  function checkForUpdate() { run(["update", "--check"]) }
  function openUrl(url) { if (url) Quickshell.execDetached(["xdg-open", String(url)]) }
  function startService() {
    root.message = "Starting the service…"
    root.messageIsError = false
    starter.running = true
  }

  // systemctl's own answer, so a service that will not start says why
  // instead of "Starting the service…" staying up.
  Process {
    id: starter
    running: false
    command: ["systemctl", "--user", "enable", "--now", "tunnels"]
    stderr: StdioCollector { id: starterErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.message = ""
        retry.interval = 1500
        retry.restart()
        startCheck.restart()
      } else {
        var why = String(starterErr.text || "").trim().split("\n")[0]
        root.message = "Could not start it. " + (why.length > 0 ? why + " " : "") + "See: journalctl --user -u tunnels"
        root.messageIsError = true
      }
    }
  }

  // The service started but went away again (it crashed on start): say so.
  Timer {
    id: startCheck
    interval: 4000
    onTriggered: if (!root.running && root.message === "") {
      root.message = "The service stopped right after starting. See: journalctl --user -u tunnels"
      root.messageIsError = true
    }
  }

  Process {
    id: watcher
    command: root.argv(["watch"])
    running: true
    stdout: SplitParser { onRead: function(line) { root.apply(line) } }
    onExited: function(exitCode) {
      root.running = false
      retry.interval = root._retryMs
      root._retryMs = Math.min(30000, root._retryMs * 2)
      retry.restart()
    }
  }

  Timer {
    id: retry
    repeat: false
    onTriggered: if (!watcher.running) watcher.running = true
  }

  Process {
    id: action
    running: false
    stdout: StdioCollector { id: actionOut; waitForEnd: true }
    stderr: StdioCollector { id: actionErr; waitForEnd: true }
    onExited: function(exitCode) {
      var text = String((exitCode === 0 ? actionOut.text : actionErr.text) || actionOut.text || "").trim()
      root.message = text.split("\n")[0]
      root.messageIsError = exitCode !== 0
      clearMessage.restart()
      if (root._queue.length > 0) {
        action.command = root._queue.shift()
        action.running = true
      }
    }
  }

  Timer {
    id: clearMessage
    interval: 8000
    onTriggered: root.message = ""
  }
}
