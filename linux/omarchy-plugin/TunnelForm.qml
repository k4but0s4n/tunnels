import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// The new-tunnel and edit form inside the panel: the graphical version of
// the Mac app's editor. It holds no rules of its own: `tunnels form check`
// gives the route and the live checks, `form parse` fills the fields from a
// pasted ssh command, and `form save` goes through the same validation and
// the same add/update as everything else. A tunnel to a server this computer
// doesn't know yet is saved paused, and the form then shows the server's
// fingerprint ("Meet the server") and starts it once trusted.
FocusScope {
  id: form

  property var svc: null
  property string editingId: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Model.readable(Commons.Color.urgent, Commons.Color.accent, Commons.Color.background, foreground)
  property color warning: Model.readable(Commons.Color.warning, Commons.Color.accent, Commons.Color.background, foreground)
  property color good: Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  // The form asks the panel to go back to the list.
  signal finished(string message)

  property string kind: "local"
  property string step: "fields"   // "fields" or "trust"
  property var checks: []
  property string route: ""
  property bool canSave: false
  property bool busy: false
  property string message: ""
  property bool messageIsError: false
  property bool loading: false

  // Meeting the server.
  property string savedId: ""
  property string savedName: ""
  property bool startAfterTrust: true
  property string trustServer: ""
  property string trustType: ""
  property string trustFingerprint: ""
  property string trustGrouped: ""
  property string trustHint: ""

  readonly property bool editing: editingId !== ""
  readonly property int labelWidth: Style.space(92)
  readonly property int gap: Style.space(8)

  implicitHeight: (step === "fields" ? fieldsColumn.implicitHeight : trustColumn.implicitHeight)

  function fields() {
    return {
      kind: form.kind, editing: form.editingId,
      name: nameField.text, group: groupField.text, server: serverField.text, key: keyField.text,
      jump: jumpField.text, idle: idleField.text, networks: networksField.text, portA: portField.text, targetB: targetField.text
    }
  }

  function fill(f, k) {
    form.loading = true
    if (k) form.kind = k
    nameField.text = f.name || ""
    groupField.text = f.group || ""
    serverField.text = f.server || ""
    keyField.text = f.key || ""
    jumpField.text = f.jump || ""
    idleField.text = f.idle || ""
    networksField.text = f.networks || ""
    portField.text = f.portA || ""
    targetField.text = f.targetB || ""
    form.loading = false
    recheck()
  }

  function call(proc, args) {
    if (!form.svc) return
    proc.command = form.svc.argv(args)
    proc.running = true
  }

  function json(text) {
    try { return JSON.parse(String(text || "").trim()) } catch (e) { return null }
  }

  function recheck() { if (!form.loading) checkTimer.restart() }

  function say(text, isError) { form.message = text || ""; form.messageIsError = !!isError }

  function save() {
    if (form.busy) return
    form.busy = true
    say("Saving…", false)
    call(saveProc, ["form", "save", JSON.stringify(fields())])
  }

  function pasteCommand() {
    var t = pasteField.text.trim()
    if (t.length === 0) return
    call(parseProc, ["form", "parse", t])
  }

  function cancel() { form.finished("") }

  // Paste reads the clipboard with wl-paste: Qt's own clipboard can come up
  // empty in a layer-shell panel, so Ctrl+V, Shift+Insert and the paste
  // button all go through here.
  property Item pasteTarget: null
  function pasteInto(field) {
    if (pasteProc.running) return
    form.pasteTarget = field
    pasteProc.running = true
  }
  function isPasteKey(event) {
    return ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V)
        || ((event.modifiers & Qt.ShiftModifier) && event.key === Qt.Key_Insert)
  }

  function labelFor(which) {
    if (which === "port") return form.kind === "remote" ? "Server port" : "Local port"
    return form.kind === "remote" ? "Send to" : "To"
  }

  Component.onCompleted: {
    call(getProc, editingId !== "" ? ["form", "get", editingId] : ["form", "get"])
    Qt.callLater(function() { (form.editing ? nameField : pasteField).forceActiveFocus() })
  }

  // Esc goes back to the list (and closes nothing); Tab walks the fields.
  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape) { form.cancel(); event.accepted = true; return }
    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      var back = event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier)
      var next = form.Window.activeFocusItem ? form.Window.activeFocusItem.nextItemInFocusChain(!back) : null
      if (next) next.forceActiveFocus()
      event.accepted = true
      return
    }
    if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_S) {
      if (form.step === "fields") form.save()
      event.accepted = true
    }
  }

  Timer { id: checkTimer; interval: 350; onTriggered: if (checkProc.running) restart(); else form.call(checkProc, ["form", "check", JSON.stringify(form.fields())]) }

  Process {
    id: pasteProc
    command: ["sh", "-c", "wl-paste --no-newline --type text/plain 2>/dev/null || wl-paste --no-newline 2>/dev/null"]
    stdout: StdioCollector { id: pasteOut; waitForEnd: true }
    onExited: function(exitCode) {
      var t = String(pasteOut.text || "").replace(/\r?\n/g, " ").trim()
      var f = form.pasteTarget
      if (!f) return
      if (t.length === 0) { form.say("The clipboard is empty, or wl-paste is missing (sudo pacman -S wl-clipboard).", true); return }
      if (f.selectedText && f.selectedText.length > 0) f.remove(f.selectionStart, f.selectionEnd)
      f.insert(f.cursorPosition, t)
      f.forceActiveFocus()
      if (f === pasteField && /^\s*(\$\s*)?(\S*\/)?ssh\s/.test(t)) form.pasteCommand()
    }
  }

  Process {
    id: getProc
    stdout: StdioCollector { id: getOut; waitForEnd: true }
    onExited: {
      var r = form.json(getOut.text)
      if (r && r.ok) {
        form.fill(r.fields || {}, r.kind)
        if (form.editing && r.canEdit === false) form.say("This tunnel has several forwards or a key from an agent: edit it with e in tunnels ui.", true)
      } else form.say(r && r.message ? r.message : "Could not load the form.", true)
    }
  }

  Process {
    id: checkProc
    stdout: StdioCollector { id: checkOut; waitForEnd: true }
    onExited: {
      var r = form.json(checkOut.text)
      if (!r) return
      form.checks = r.checks || []
      form.route = r.route || ""
      form.canSave = !!r.ok
    }
  }

  Process {
    id: parseProc
    stdout: StdioCollector { id: parseOut; waitForEnd: true }
    onExited: {
      var r = form.json(parseOut.text)
      if (r && r.ok) {
        var keepName = nameField.text
        var keepGroup = groupField.text
        form.fill(r.fields || {}, r.kind)
        if (keepName.length > 0) nameField.text = keepName
        if (keepGroup.length > 0) groupField.text = keepGroup
        pasteField.text = ""
        form.say(r.message || "Filled in from the command. Check the fields, then save.", false)
        nameField.forceActiveFocus()
        nameField.selectAll()
      } else form.say(r && r.message ? r.message : "That doesn't look like an ssh command.", true)
    }
  }

  Process {
    id: saveProc
    stdout: StdioCollector { id: saveOut; waitForEnd: true }
    onExited: {
      form.busy = false
      var r = form.json(saveOut.text)
      if (!r || !r.ok) { form.say(r && r.message ? r.message : "Not saved.", true); return }
      form.savedId = r.id
      form.savedName = r.name
      if (r.needsTrust) {
        form.step = "trust"
        form.say("Asking " + serverField.text + " for its identity (no login)…", false)
        form.call(scanProc, ["form", "scan", r.id])
      } else form.finished(r.message || ("Saved " + r.name + "."))
    }
  }

  Process {
    id: scanProc
    stdout: StdioCollector { id: scanOut; waitForEnd: true }
    onExited: {
      var r = form.json(scanOut.text)
      if (r && r.ok) {
        form.trustServer = r.server
        form.trustType = r.type
        form.trustFingerprint = r.fingerprint
        form.trustGrouped = r.grouped
        form.trustHint = r.hint
        form.say("", false)
        trustButton.forceActiveFocus()
      } else {
        form.trustFingerprint = ""
        form.say((r && r.message ? r.message : "The server did not answer.") + " " + form.savedName + " is saved, paused.", true)
      }
    }
  }

  Process {
    id: trustProc
    stdout: StdioCollector { id: trustOut; waitForEnd: true }
    onExited: {
      form.busy = false
      var r = form.json(trustOut.text)
      if (!r || !r.ok) { form.say(r && r.message ? r.message : "Not trusted.", true); return }
      if (r.more) {
        // Behind a jump host: the next server.
        form.trustFingerprint = ""
        form.say("Trusted. Now the server behind the jump host…", false)
        form.call(scanProc, ["form", "scan", form.savedId])
      } else form.finished("Trusted " + form.trustServer + ". " + form.savedName + " is starting.")
    }
  }

  // MARK: The fields

  component Caption: Text {
    textFormat: Text.PlainText
    color: form.dim
    font.family: form.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: Style.font.caption * 0.12
    font.capitalization: Font.AllUppercase
  }

  component FieldRow: Item {
    id: row
    property string label: ""
    property alias field: input
    property alias text: input.text
    property string placeholder: ""
    width: parent ? parent.width : 0
    implicitHeight: input.implicitHeight
    Text {
      anchors.verticalCenter: parent.verticalCenter
      width: form.labelWidth
      text: row.label
      textFormat: Text.PlainText
      color: input.activeFocus ? form.foreground : form.dim
      font.family: form.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }
    TextField {
      id: input
      x: form.labelWidth
      width: row.width - form.labelWidth
      foreground: form.foreground
      accent: form.accent
      placeholderText: row.placeholder
      onTextChanged: form.recheck()
      Keys.onPressed: function(event) { if (form.isPasteKey(event)) { form.pasteInto(input); event.accepted = true } }
      onAccepted: {
        var next = input.nextItemInFocusChain(true)
        if (next) next.forceActiveFocus()
      }
    }
  }

  Column {
    id: fieldsColumn
    visible: form.step === "fields"
    width: parent.width
    spacing: form.gap

    Item {
      width: parent.width
      implicitHeight: titleText.implicitHeight
      Text {
        id: titleText
        text: form.editing ? "Edit " + nameField.text : "New tunnel"
        textFormat: Text.PlainText
        color: form.foreground
        font.family: form.fontFamily
        font.pixelSize: Style.font.body * 1.25
        font.bold: true
      }
    }

    Caption { text: "Paste an ssh command"; visible: !form.editing }
    Item {
      visible: !form.editing
      width: parent.width
      implicitHeight: pasteField.implicitHeight
      TextField {
        id: pasteField
        objectName: "pasteField"
        width: parent.width - pasteButton.width - Style.space(6)
        foreground: form.foreground
        accent: form.accent
        placeholderText: "ssh -N -L 5432:localhost:5432 user@server   ↵"
        onAccepted: form.pasteCommand()
        Keys.onPressed: function(event) { if (form.isPasteKey(event)) { form.pasteInto(pasteField); event.accepted = true } }
      }
      Button {
        id: pasteButton
        anchors.right: parent.right
        anchors.rightMargin: 1
        height: pasteField.height
        text: "Paste"
        iconText: "󰆒"
        tooltipText: "Paste the ssh command from the clipboard"
        bordered: true
        foreground: form.foreground
        accent: form.accent
        onClicked: { pasteField.text = ""; form.pasteInto(pasteField) }
      }
    }
    Caption { text: form.editing ? "Kind" : "Or fill it in"; topPadding: form.editing ? 0 : form.gap }

    ButtonGroup {
      id: kindGroup
      options: [
        { value: "local", label: "Forward", tooltip: "A port on this computer reaches a service behind the server (-L)" },
        { value: "remote", label: "Reverse", tooltip: "A port on the server reaches a service on this computer (-R)" },
        { value: "dynamic", label: "SOCKS", tooltip: "A web proxy on this computer that goes out through the server (-D)" }
      ]
      value: form.kind
      foreground: form.foreground
      accent: form.accent
      fontFamily: form.fontFamily
      onChanged: function(v) { form.kind = v; form.recheck() }
    }

    Text {
      width: parent.width
      text: form.route.length > 0 ? form.route
            : (form.kind === "remote" ? "server :port  →  this computer  →  host:port"
               : form.kind === "dynamic" ? "apps  →  SOCKS :port  →  server  →  anywhere"
               : "This computer :port  →  server  →  host:port")
      textFormat: Text.PlainText
      color: form.route.length > 0 ? form.accent : form.dim
      font.family: form.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WrapAnywhere
      topPadding: Style.space(2)
      bottomPadding: Style.space(4)
    }

    FieldRow { id: nameRow; label: "Name"; placeholder: "Cloud web" }
    FieldRow { id: groupRow; label: "Group"; placeholder: "optional: Work, Home lab" }
    FieldRow { id: serverRow; label: "Server"; placeholder: "user@host or user@host:port" }
    FieldRow { id: keyRow; label: "Key"; placeholder: "~/.ssh/id_ed25519" }
    FieldRow { id: jumpRow; label: "Jump via"; placeholder: "optional: user@bastion" }
    FieldRow { id: idleRow; label: "On demand"; placeholder: "optional: minutes unused before it stops" }
    FieldRow { id: networksRow; label: "Wi-Fi"; placeholder: "optional: only Home, Studio · not Cafe" }
    FieldRow {
      id: portRow
      label: form.labelFor("port")
      placeholder: form.kind === "remote" ? "8080 (opened on the server)" : "9443"
    }
    FieldRow {
      id: targetRow
      visible: form.kind !== "dynamic"
      label: form.labelFor("target")
      placeholder: form.kind === "remote" ? "localhost:3000 on this computer" : "localhost:443 as the server sees it"
    }

    Caption { text: "Checks"; topPadding: form.gap }
    Repeater {
      model: form.checks
      delegate: Row {
        required property var modelData
        width: fieldsColumn.width
        spacing: Style.space(8)
        Text {
          text: modelData.ok ? "✓" : (modelData.warning ? "!" : "✗")
          color: modelData.ok ? form.good : (modelData.warning ? form.warning : form.urgent)
          font.family: form.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          width: Style.space(12)
        }
        Text {
          width: parent.width - Style.space(20)
          text: modelData.text
          textFormat: Text.PlainText
          color: modelData.ok ? form.dim : (modelData.warning ? form.warning : form.urgent)
          font.family: form.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
        }
      }
    }

    Text {
      width: parent.width
      visible: form.message.length > 0
      text: form.message
      textFormat: Text.PlainText
      color: form.messageIsError ? form.urgent : form.warning
      font.family: form.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
      topPadding: Style.space(4)
    }

    Row {
      spacing: Style.space(8)
      topPadding: Style.space(6)
      Button {
        text: form.busy ? "Saving…" : (form.editing ? "Save" : "Add tunnel")
        bordered: true
        focusable: true
        enabled: form.canSave && !form.busy
        opacity: enabled ? 1 : 0.5
        foreground: form.foreground
        accent: form.accent
        onClicked: form.save()
      }
      Button {
        text: "Cancel"
        focusable: true
        foreground: form.foreground
        accent: form.accent
        onClicked: form.cancel()
      }
    }

    Caption { text: "Tab next field  ·  ↵ next  ·  Ctrl+S save  ·  Esc back"; topPadding: Style.space(4) }
  }

  // The fields' aliases, for fill() and fields().
  readonly property Item nameField: nameRow.field
  readonly property Item groupField: groupRow.field
  readonly property Item serverField: serverRow.field
  readonly property Item keyField: keyRow.field
  readonly property Item jumpField: jumpRow.field
  readonly property Item idleField: idleRow.field
  readonly property Item networksField: networksRow.field
  readonly property Item portField: portRow.field
  readonly property Item targetField: targetRow.field

  // MARK: Meeting the server

  Column {
    id: trustColumn
    visible: form.step === "trust"
    width: parent.width
    spacing: form.gap

    Text {
      text: "Meet the server"
      textFormat: Text.PlainText
      color: form.foreground
      font.family: form.fontFamily
      font.pixelSize: Style.font.body * 1.25
      font.bold: true
    }
    Text {
      width: parent.width
      text: form.trustFingerprint.length > 0
            ? form.trustServer + " is new to this computer. It says its identity is:"
            : form.savedName + " is saved, paused, until this computer knows its server."
      textFormat: Text.PlainText
      color: form.foreground
      font.family: form.fontFamily
      font.pixelSize: Style.font.body
      wrapMode: Text.Wrap
    }
    Rectangle {
      visible: form.trustFingerprint.length > 0
      width: parent.width
      implicitHeight: fpText.implicitHeight + Style.space(16)
      color: "transparent"
      border.color: form.accent
      border.width: Math.max(1, Style.space(1))
      Text {
        id: fpText
        anchors.centerIn: parent
        width: parent.width - Style.space(16)
        horizontalAlignment: Text.AlignHCenter
        text: form.trustType + "\n" + form.trustGrouped
        textFormat: Text.PlainText
        color: form.accent
        font.family: form.fontFamily
        font.pixelSize: Style.font.body * 1.15
        font.bold: true
        wrapMode: Text.Wrap
        lineHeight: 1.3
      }
    }
    Text {
      visible: form.trustFingerprint.length > 0
      width: parent.width
      text: "Compare it with what the server's owner sees. On the server they can run:\n" + form.trustHint
      textFormat: Text.PlainText
      color: form.dim
      font.family: form.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
    }
    Text {
      width: parent.width
      visible: form.message.length > 0
      text: form.message
      textFormat: Text.PlainText
      color: form.messageIsError ? form.urgent : form.warning
      font.family: form.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
    }
    Row {
      spacing: Style.space(8)
      topPadding: Style.space(6)
      Button {
        id: trustButton
        visible: form.trustFingerprint.length > 0
        text: form.busy ? "Trusting…" : "It matches: trust and start"
        bordered: true
        focusable: true
        enabled: !form.busy
        foreground: form.foreground
        accent: form.accent
        onClicked: {
          form.busy = true
          form.call(trustProc, ["form", "trust", form.savedId, form.trustFingerprint, "--start"])
        }
      }
      Button {
        text: form.trustFingerprint.length > 0 ? "Not now" : "Back to the list"
        focusable: true
        foreground: form.foreground
        accent: form.accent
        onClicked: form.finished(form.savedName + " is saved, paused. Check its server later with i in tunnels ui.")
      }
    }
  }
}
