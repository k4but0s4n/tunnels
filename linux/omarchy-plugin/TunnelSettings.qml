import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Settings inside the panel, with the Mac app's three pages: General, Keys
// and About. The values live with the service (`tunnels form settings`,
// `form set`, `form keys`), so the panel, the terminal and tunnelsd agree.
FocusScope {
  id: settings

  property var svc: null
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Model.readable(Commons.Color.urgent, Commons.Color.accent, Commons.Color.background, foreground)
  property color warning: Model.readable(Commons.Color.warning, Commons.Color.accent, Commons.Color.background, foreground)
  readonly property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  signal finished(string message)
  signal importRequested()

  property string page: "general"
  property var values: ({})
  property var keys: []
  property bool keysLoaded: false
  property bool diagnosticsNames: false
  property string message: ""
  property bool messageIsError: false
  readonly property int gap: Style.space(8)
  readonly property string repo: "https://github.com/k4but0s4n/tunnels"

  implicitHeight: column.implicitHeight

  function run(proc, args) {
    if (!settings.svc || proc.running) return
    proc.command = settings.svc.argv(args)
    proc.running = true
  }

  function load() { run(loadProc, ["form", "settings"]) }

  function setValue(key, on) {
    var v = Object.assign({}, settings.values)
    v[key] = on
    settings.values = v
    setProc.key = key
    run(setProc, ["form", "set", key, on ? "on" : "off"])
  }

  function say(text, isError) {
    settings.message = text
    settings.messageIsError = !!isError
    clearTimer.restart()
  }

  function copyDiagnostics() {
    if (!settings.svc || copyProc.running) return
    var cmd = settings.svc.argv(["diagnostics"].concat(settings.diagnosticsNames ? ["--names"] : []))
    // The report goes straight from `tunnels` to the clipboard.
    copyProc.command = ["sh", "-c", 'out=$("$@") || exit 3; printf "%s\\n" "$out" | wl-copy', "sh"].concat(cmd)
    copyProc.running = true
  }

  // How `tunnels update` will install, from `tunnels form settings`.
  function updateHow(method) {
    switch (String(method || "")) {
      case "aur": return "It came from the AUR: update it with your AUR helper (yay -Syu tunnels-bin)."
      case "deb": return "Update downloads the new .deb, checks it and installs it with apt (asks for your password)."
      case "rpm": return "Update downloads the new .rpm, checks it and installs it with dnf or zypper (asks for your password)."
      case "unknown": return "It's in a system folder: update it the way you installed it."
      default: return "Update downloads the new release, checks it and installs it in your home folder, no sudo."
    }
  }

  function open(url) { Quickshell.execDetached(["xdg-open", url]) }

  Component.onCompleted: { load(); settings.forceActiveFocus() }
  onPageChanged: if (page === "keys") run(keysProc, ["form", "keys"])

  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape) { settings.finished(""); event.accepted = true }
    else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Right || event.key === Qt.Key_L) {
      settings.page = settings.page === "general" ? "keys" : (settings.page === "keys" ? "about" : "general"); event.accepted = true
    } else if (event.key === Qt.Key_Backtab || event.key === Qt.Key_Left || event.key === Qt.Key_H) {
      settings.page = settings.page === "about" ? "keys" : (settings.page === "keys" ? "general" : "about"); event.accepted = true
    }
  }

  Process {
    id: loadProc
    running: false
    stdout: StdioCollector { id: loadOut; waitForEnd: true }
    onExited: {
      var r
      try { r = JSON.parse(String(loadOut.text || "").trim()) } catch (e) { return }
      if (r.ok) settings.values = r
    }
  }

  Process {
    id: setProc
    property string key: ""
    running: false
    stdout: StdioCollector { id: setOut; waitForEnd: true }
    onExited: {
      var r
      try { r = JSON.parse(String(setOut.text || "").trim()) } catch (e) { r = { ok: false, message: "No answer." } }
      if (!r.ok) settings.say(r.message, true)
      settings.load()
    }
  }

  Process {
    id: keysProc
    running: false
    stdout: StdioCollector { id: keysOut; waitForEnd: true }
    onExited: {
      var r
      try { r = JSON.parse(String(keysOut.text || "").trim()) } catch (e) { return }
      if (r.ok) { settings.keys = r.keys; settings.keysLoaded = true }
    }
  }

  Process {
    id: copyProc
    running: false
    onExited: function(exitCode) {
      if (exitCode === 0) settings.say(settings.diagnosticsNames ? "Copied the diagnostics." : "Copied the diagnostics, with names hidden.", false)
      else if (exitCode === 3) settings.say("The service isn't running, so there's nothing to report.", true)
      else settings.say("Could not copy: wl-copy is missing (sudo pacman -S wl-clipboard).", true)
    }
  }

  // "Check now": `tunnels update --check` saves what it found, then the
  // page reloads to show it.
  Process {
    id: checkProc
    running: false
    stdout: StdioCollector { id: checkOut; waitForEnd: true }
    stderr: StdioCollector { id: checkErr; waitForEnd: true }
    onExited: function(exitCode) {
      var text = String((exitCode === 0 ? checkOut.text : checkErr.text) || "").trim().split("\n")[0]
      settings.say(text, exitCode !== 0)
      settings.load()
    }
  }

  Timer { id: clearTimer; interval: 5000; onTriggered: settings.message = "" }

  component Caption: Text {
    textFormat: Text.PlainText
    color: settings.dim
    font.family: settings.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: Style.font.caption * 0.12
    font.capitalization: Font.AllUppercase
    topPadding: Style.space(6)
  }

  component Body: Text {
    textFormat: Text.PlainText
    color: settings.foreground
    font.family: settings.fontFamily
    font.pixelSize: Style.font.bodySmall
    wrapMode: Text.Wrap
  }

  component Mono: Text {
    textFormat: Text.PlainText
    color: settings.accent
    font.family: settings.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WrapAnywhere
  }

  // A setting: its name and a line on what it does, with a switch.
  component SwitchRow: Item {
    id: sw
    property string label: ""
    property string detail: ""
    property bool checked: false
    signal toggled(bool on)
    width: parent ? parent.width : 0
    implicitHeight: Math.max(swText.implicitHeight, toggle.implicitHeight) + Style.space(4)
    Column {
      id: swText
      width: parent.width - toggle.width - Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      Text { width: parent.width; text: sw.label; textFormat: Text.PlainText; color: settings.foreground; font.family: settings.fontFamily; font.pixelSize: Style.font.body; wrapMode: Text.Wrap }
      Text { width: parent.width; visible: sw.detail.length > 0; text: sw.detail; textFormat: Text.PlainText; color: settings.dim; font.family: settings.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.Wrap }
    }
    ToggleSwitch {
      id: toggle
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: sw.checked
      cursorRing: false
      trackHeight: Math.max(14, Math.round(Style.spacing.controlHeight * 0.4))
      foreground: settings.foreground
      onToggled: sw.toggled(!sw.checked)
    }
    MouseArea {
      anchors.fill: swText
      cursorShape: Qt.PointingHandCursor
      onClicked: sw.toggled(!sw.checked)
    }
  }

  // A line with a button at the right.
  component ButtonRow: Item {
    id: br
    property string label: ""
    property string detail: ""
    property string buttonText: ""
    property string buttonIcon: ""
    signal clicked()
    width: parent ? parent.width : 0
    implicitHeight: Math.max(brText.implicitHeight, brButton.implicitHeight) + Style.space(4)
    Column {
      id: brText
      width: parent.width - brButton.width - Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      Text { width: parent.width; text: br.label; textFormat: Text.PlainText; color: settings.foreground; font.family: settings.fontFamily; font.pixelSize: Style.font.body; wrapMode: Text.Wrap }
      Text { width: parent.width; visible: br.detail.length > 0; text: br.detail; textFormat: Text.PlainText; color: settings.dim; font.family: settings.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.Wrap }
    }
    Button {
      id: brButton
      anchors.right: parent.right
      anchors.rightMargin: 1
      anchors.verticalCenter: parent.verticalCenter
      text: br.buttonText
      iconText: br.buttonIcon
      bordered: true
      foreground: settings.foreground
      accent: settings.accent
      onClicked: br.clicked()
    }
  }

  Column {
    id: column
    width: parent.width
    spacing: settings.gap

    Item {
      width: parent.width
      implicitHeight: Math.max(backButton.implicitHeight, titleText.implicitHeight)
      PanelActionButton {
        id: backButton
        anchors.verticalCenter: parent.verticalCenter
        iconText: "󰁍"
        tooltipText: "Back to the list (Esc)"
        foreground: settings.foreground
        fontFamily: settings.fontFamily
        onClicked: settings.finished("")
      }
      Text {
        id: titleText
        x: backButton.width + Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        text: "Settings"
        textFormat: Text.PlainText
        color: settings.foreground
        font.family: settings.fontFamily
        font.pixelSize: Style.font.body * 1.25
        font.bold: true
      }
    }

    ButtonGroup {
      options: [
        { value: "general", label: "General", tooltip: "Start, notifications, troubleshooting" },
        { value: "keys", label: "Keys", tooltip: "The keys your tunnels use" },
        { value: "about", label: "About", tooltip: "Version and links" }
      ]
      value: settings.page
      foreground: settings.foreground
      accent: settings.accent
      fontFamily: settings.fontFamily
      onChanged: function(v) { settings.page = v }
    }

    Body {
      width: parent.width
      visible: settings.message.length > 0
      text: settings.message
      color: settings.messageIsError ? settings.urgent : settings.dim
    }

    // MARK: General
    Column {
      visible: settings.page === "general"
      width: parent.width
      spacing: settings.gap

      SwitchRow {
        label: "Start with your session"
        detail: "The service starts when you log in and keeps your tunnels up (systemctl --user enable tunnels)"
        checked: !!settings.values.openAtLogin
        onToggled: function(on) { settings.setValue("openAtLogin", on) }
      }

      Caption { text: "Notifications" }
      SwitchRow {
        label: "Tell me when a tunnel stops for good"
        detail: "A refused key, a changed server identity, or a port that's taken"
        checked: settings.values.notifyStops !== false
        onToggled: function(on) { settings.setValue("notifyStops", on) }
      }
      SwitchRow {
        label: "Tell me when it's back after a long drop"
        detail: "Only after more than 5 minutes down, never for short drops"
        checked: settings.values.notifyBack !== false
        onToggled: function(on) { settings.setValue("notifyBack", on) }
      }

      Caption { text: "Updates" }
      SwitchRow {
        label: "Check for updates once a day"
        detail: "Asks GitHub for the latest release's number, and tells you once when there's a new one. Nothing about you or your tunnels is sent."
        checked: settings.values.checkUpdates !== false
        onToggled: function(on) { settings.setValue("checkUpdates", on) }
      }
      ButtonRow {
        visible: !!settings.values.latest
        label: "Tunnels " + (settings.values.latest || "") + " is available"
        detail: "You have " + (settings.values.version || "?") + ". " + settings.updateHow(settings.values.installMethod)
        buttonText: settings.values.installMethod === "aur" ? "What's new" : "Update"
        buttonIcon: "󰚰"
        onClicked: {
          if (settings.values.installMethod === "aur") settings.open(settings.repo + "/releases/tag/v" + settings.values.latest)
          else if (settings.svc) settings.svc.installUpdate()
        }
      }
      ButtonRow {
        visible: !settings.values.latest
        label: "You have Tunnels " + (settings.values.version || "")
        detail: (settings.values.checkedAt ? "Checked " + settings.values.checkedAt + ". " : "")
          + settings.updateHow(settings.values.installMethod)
        buttonText: checkProc.running ? "Checking…" : "Check now"
        buttonIcon: "󰑓"
        onClicked: settings.run(checkProc, ["update", "--check"])
      }

      Caption { text: "Troubleshooting" }
      ButtonRow {
        label: "Diagnostics for a bug report"
        detail: "Versions, each tunnel's setup and state, recent events and ssh's last lines. Never keys or passphrases."
        buttonText: copyProc.running ? "Copying…" : "Copy"
        buttonIcon: "󰆏"
        onClicked: settings.copyDiagnostics()
      }
      SwitchRow {
        label: "Include tunnel, server and user names"
        detail: "Off: names, IP addresses, key paths and fingerprints are replaced, so the report is safe to post publicly."
        checked: settings.diagnosticsNames
        onToggled: function(on) { settings.diagnosticsNames = on }
      }

      Caption { text: "Your tunnel list" }
      ButtonRow {
        label: "Kept in " + (settings.values.folder || "~/.config/tunnels") + "/tunnels.json"
        detail: "Names, servers and key paths. Never the keys."
        buttonText: "Open folder"
        buttonIcon: "󰉋"
        onClicked: settings.open(String(settings.values.folder || "~/.config/tunnels").replace(/^~/, Quickshell.env("HOME")))
      }
      ButtonRow {
        label: "Import from ~/.ssh/config"
        detail: "Hosts with a LocalForward, RemoteForward or DynamicForward. They arrive paused."
        buttonText: "Import"
        buttonIcon: "󰆍"
        onClicked: settings.importRequested()
      }
    }

    // MARK: Keys
    Column {
      visible: settings.page === "keys"
      width: parent.width
      spacing: settings.gap

      Caption { text: "Keys your tunnels use" }
      Body {
        width: parent.width
        visible: settings.keysLoaded && settings.keys.length === 0
        text: "No tunnels yet."
        color: settings.dim
      }
      Body {
        width: parent.width
        visible: !settings.keysLoaded
        text: "Checking your keys…"
        color: settings.dim
      }
      Repeater {
        model: settings.keys
        Item {
          required property var modelData
          width: column.width
          implicitHeight: keyColumn.implicitHeight + Style.space(4)
          Text {
            id: keyMark
            width: Style.space(18)
            text: modelData.tone === "good" ? "✓" : (modelData.tone === "warn" ? "!" : "✗")
            textFormat: Text.PlainText
            color: modelData.tone === "good" ? settings.foreground : (modelData.tone === "warn" ? settings.warning : settings.urgent)
            font.family: settings.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
          }
          Column {
            id: keyColumn
            x: keyMark.width
            width: parent.width - x
            spacing: Style.space(1)
            Text { width: parent.width; text: modelData.path; textFormat: Text.PlainText; color: settings.foreground; font.family: settings.fontFamily; font.pixelSize: Style.font.body; wrapMode: Text.WrapAnywhere }
            Text {
              width: parent.width
              text: modelData.status
              textFormat: Text.PlainText
              color: modelData.tone === "good" ? settings.dim : (modelData.tone === "warn" ? settings.warning : settings.urgent)
              font.family: settings.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
            Text { width: parent.width; text: "Used by " + modelData.usedBy.join(", "); textFormat: Text.PlainText; color: settings.dim; font.family: settings.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.Wrap }
          }
        }
      }

      Caption { text: "Keys with a passphrase" }
      Body { width: parent.width; text: "Tunnels never asks for a passphrase. Add the key to your ssh agent once, in a terminal:" }
      Mono { width: parent.width; text: "ssh-add ~/.ssh/your_key" }

      Caption { text: "Staying unbanned" }
      Body {
        width: parent.width
        color: settings.dim
        text: "Each tunnel offers only its own key, never more than 3 logins go to one server in 10 minutes, and a tunnel stops after the server refuses its key twice. These rules can't be turned off."
      }
    }

    // MARK: About
    Column {
      visible: settings.page === "about"
      width: parent.width
      spacing: settings.gap

      Item { width: 1; height: Style.space(6) }
      TunnelsIcon {
        anchors.horizontalCenter: parent.horizontalCenter
        iconSize: Style.font.display * 1.6
        color: settings.foreground
        cutoutColor: Commons.Color.popups.background
        state: "allUp"
        strokeScale: 0.8
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: "Tunnels"
        textFormat: Text.PlainText
        color: settings.foreground
        font.family: settings.fontFamily
        font.pixelSize: Style.font.body * 1.4
        font.bold: true
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: "Version " + (settings.values.version || "…")
        textFormat: Text.PlainText
        color: settings.dim
        font.family: settings.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Flow {
        width: parent.width
        spacing: Style.space(8)
        topPadding: Style.space(6)
        Button { text: "Releases"; iconText: "󰏌"; bordered: true; foreground: settings.foreground; accent: settings.accent; onClicked: settings.open(settings.repo + "/releases") }
        Button { text: "Documentation"; iconText: "󰈙"; bordered: true; foreground: settings.foreground; accent: settings.accent; onClicked: settings.open(settings.repo + "/tree/main/docs") }
        Button { text: "Report a problem"; iconText: "󰃤"; bordered: true; foreground: settings.foreground; accent: settings.accent; onClicked: settings.open(settings.repo + "/issues") }
      }
      Body {
        width: parent.width
        topPadding: Style.space(6)
        horizontalAlignment: Text.AlignHCenter
        color: settings.dim
        text: "Tunnels connects only to your servers. No account, no tracking, no telemetry. Open source under the MIT License."
      }
    }

    Caption { text: "Tab next page  ·  Esc back" }
  }
}
