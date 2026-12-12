import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// One tunnel's log and history inside the panel, like the Mac app's "Log and
// history" window: the last 24 hours as a bar, what happened in plain words,
// and ssh's own output. Everything comes from `tunnels form details ID`,
// refreshed every 3 seconds while it is open.
FocusScope {
  id: details

  property var svc: null
  property string tunnelId: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Model.readable(Commons.Color.urgent, Commons.Color.accent, Commons.Color.background, foreground)
  property color warning: Model.readable(Commons.Color.warning, Commons.Color.accent, Commons.Color.background, foreground)
  readonly property color dim: Qt.darker(foreground, 1.55)
  property string fontFamily: Style.font.family

  signal finished(string message)
  signal editRequested(var tunnel)

  property var info: null
  property string message: ""
  property bool messageIsError: false
  readonly property int gap: Style.space(8)
  readonly property int shownLines: 60

  implicitHeight: column.implicitHeight

  function load() {
    if (!details.svc || loadProc.running || details.tunnelId === "") return
    loadProc.command = details.svc.argv(["form", "details", details.tunnelId])
    loadProc.running = true
  }

  function toneColor(tone) {
    if (tone === "good") return details.foreground
    if (tone === "warn") return details.warning
    if (tone === "bad") return details.urgent
    return details.dim
  }

  function segmentColor(kind) {
    if (kind === "up") return details.accent
    if (kind === "down") return details.urgent
    if (kind === "paused") return Qt.rgba(details.foreground.r, details.foreground.g, details.foreground.b, 0.35)
    return Qt.rgba(details.foreground.r, details.foreground.g, details.foreground.b, 0.08)
  }

  function stateTone(s) {
    if (s === "up") return details.foreground
    if (s === "paused") return details.dim
    return details.info && details.info.problem ? details.urgent : details.warning
  }

  function copy(text, what) {
    copyProc.what = what
    copyProc.command = ["sh", "-c", 'printf "%s\\n" "$1" | wl-copy', "sh", text]
    copyProc.running = true
  }

  Component.onCompleted: { load(); details.forceActiveFocus() }

  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Left || event.key === Qt.Key_H) {
      details.finished(""); event.accepted = true
    } else if (event.text === "r" && details.svc && details.info) {
      details.svc.reconnect({ id: details.tunnelId }); event.accepted = true
    } else if (event.text === "e" && details.info) {
      details.editRequested({ id: details.tunnelId, name: details.info.name }); event.accepted = true
    }
  }

  Timer { interval: 3000; repeat: true; running: true; onTriggered: details.load() }

  Process {
    id: loadProc
    running: false
    stdout: StdioCollector { id: loadOut; waitForEnd: true }
    onExited: {
      var r
      try { r = JSON.parse(String(loadOut.text || "").trim()) } catch (e) { return }
      if (r.ok) { details.info = r; if (details.messageIsError) details.message = "" }
      else { details.message = r.message || "No details."; details.messageIsError = true }
    }
  }

  Process {
    id: copyProc
    property string what: ""
    running: false
    onExited: function(exitCode) {
      details.message = exitCode === 0 ? "Copied " + copyProc.what + "." : "Could not copy: wl-copy is missing (sudo pacman -S wl-clipboard)."
      details.messageIsError = exitCode !== 0
      clearTimer.restart()
    }
  }
  Timer { id: clearTimer; interval: 4000; onTriggered: if (!details.messageIsError) details.message = "" }

  component Caption: Text {
    textFormat: Text.PlainText
    color: details.dim
    font.family: details.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: Style.font.caption * 0.12
    font.capitalization: Font.AllUppercase
  }

  component Body: Text {
    textFormat: Text.PlainText
    color: details.foreground
    font.family: details.fontFamily
    font.pixelSize: Style.font.bodySmall
    wrapMode: Text.Wrap
  }

  Column {
    id: column
    width: parent.width
    spacing: details.gap

    // Back, the name and the state.
    Item {
      width: parent.width
      implicitHeight: Math.max(backButton.implicitHeight, titleColumn.implicitHeight)
      PanelActionButton {
        id: backButton
        anchors.verticalCenter: titleColumn.verticalCenter
        iconText: "󰁍"
        tooltipText: "Back to the list (Esc)"
        foreground: details.foreground
        fontFamily: details.fontFamily
        onClicked: details.finished("")
      }
      Column {
        id: titleColumn
        x: backButton.width + Style.space(8)
        width: parent.width - x
        spacing: Style.space(2)
        Text {
          width: parent.width
          text: details.info ? details.info.name : "Loading…"
          textFormat: Text.PlainText
          color: details.foreground
          font.family: details.fontFamily
          font.pixelSize: Style.font.body * 1.25
          font.bold: true
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          text: details.info ? details.info.status : ""
          textFormat: Text.PlainText
          color: details.info ? details.stateTone(details.info.state) : details.dim
          font.family: details.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }
      }
    }

    Body {
      width: parent.width
      visible: details.info !== null
      text: details.info ? details.info.route : ""
      color: details.dim
      font.pixelSize: Style.font.caption
    }

    Body {
      width: parent.width
      visible: details.info !== null && !!details.info.problem
      text: details.info && details.info.problem ? details.info.problem : ""
      color: details.urgent
    }

    Body {
      width: parent.width
      visible: details.message.length > 0
      text: details.message
      color: details.messageIsError ? details.urgent : details.dim
    }

    Row {
      spacing: Style.space(8)
      visible: details.info !== null
      Button {
        text: "Reconnect"
        iconText: "󰑐"
        bordered: true
        foreground: details.foreground
        accent: details.accent
        tooltipText: "Reconnect now (r). Counts toward the 3 logins in 10 minutes."
        onClicked: if (details.svc) details.svc.reconnect({ id: details.tunnelId })
      }
      Button {
        text: "Edit"
        iconText: "󰏫"
        bordered: true
        foreground: details.foreground
        accent: details.accent
        tooltipText: "Edit this tunnel (e)"
        onClicked: details.editRequested({ id: details.tunnelId, name: details.info ? details.info.name : "" })
      }
    }

    PanelSeparator { foreground: details.foreground; width: parent.width }

    // MARK: Last 24 hours
    Item {
      width: parent.width
      implicitHeight: histCaption.implicitHeight
      Caption { id: histCaption; text: "Last 24 hours" }
      Text {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: details.info ? details.info.history.summary : ""
        textFormat: Text.PlainText
        color: details.foreground
        font.family: details.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Row {
      id: bar
      width: parent.width
      height: Style.space(18)
      spacing: 1
      readonly property var segs: details.info ? details.info.history.segments : []
      Repeater {
        model: bar.segs
        Rectangle {
          required property var modelData
          width: bar.segs.length > 0 ? (bar.width - (bar.segs.length - 1)) / bar.segs.length : 0
          height: bar.height
          radius: Math.max(1, Style.space(1))
          color: details.segmentColor(modelData)
        }
      }
    }

    Item {
      width: parent.width
      implicitHeight: Style.font.caption * 1.4
      Repeater {
        model: details.info ? details.info.history.axis : []
        Text {
          required property var modelData
          required property int index
          readonly property int count: details.info ? details.info.history.axis.length : 1
          x: index === count - 1 ? parent.width - width : (count > 1 ? parent.width * index / (count - 1) - (index === 0 ? 0 : width / 2) : 0)
          text: modelData
          textFormat: Text.PlainText
          color: details.dim
          font.family: details.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }

    Flow {
      width: parent.width
      spacing: Style.space(12)
      Repeater {
        model: [["up", "Up"], ["down", "Down"], ["paused", "Paused"], ["unknown", "Service not running"]]
        Row {
          required property var modelData
          spacing: Style.space(4)
          Rectangle {
            width: Style.space(9); height: width; radius: Math.max(1, Style.space(1))
            anchors.verticalCenter: parent.verticalCenter
            color: details.segmentColor(modelData[0])
          }
          Text {
            text: modelData[1]
            textFormat: Text.PlainText
            color: details.dim
            font.family: details.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    PanelSeparator { foreground: details.foreground; width: parent.width }

    // MARK: What happened
    Caption { text: "What happened" }
    Body {
      visible: details.info !== null && details.info.events.length === 0
      width: parent.width
      text: "Nothing yet since the service started."
      color: details.dim
    }
    Repeater {
      model: details.info ? details.info.events.slice(0, 25) : []
      Item {
        required property var modelData
        width: column.width
        implicitHeight: Math.max(timeText.implicitHeight, eventColumn.implicitHeight)
        Text {
          id: timeText
          width: Style.space(84)
          text: modelData.time
          textFormat: Text.PlainText
          color: details.dim
          font.family: details.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Column {
          id: eventColumn
          x: timeText.width + Style.space(6)
          width: parent.width - x
          Text {
            width: parent.width
            text: modelData.label
            textFormat: Text.PlainText
            color: details.toneColor(modelData.tone)
            font.family: details.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            wrapMode: Text.Wrap
          }
          Text {
            width: parent.width
            visible: modelData.detail.length > 0
            text: modelData.detail
            textFormat: Text.PlainText
            color: details.dim
            font.family: details.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }
        }
      }
    }

    PanelSeparator { foreground: details.foreground; width: parent.width }

    // MARK: ssh output
    Item {
      width: parent.width
      implicitHeight: Math.max(outCaption.implicitHeight, copyButton.implicitHeight)
      Caption {
        id: outCaption
        anchors.verticalCenter: parent.verticalCenter
        text: "ssh output · last " + details.shownLines + " lines"
      }
      Button {
        id: copyButton
        anchors.right: parent.right
        anchors.rightMargin: 1
        text: "Copy"
        iconText: "󰆏"
        bordered: true
        foreground: details.foreground
        accent: details.accent
        tooltipText: "Copy the last 200 lines"
        enabled: details.info !== null && details.info.log.length > 0
        onClicked: details.copy(details.info.log.join("\n"), "the ssh output")
      }
    }
    Rectangle {
      width: parent.width
      implicitHeight: logText.implicitHeight + Style.space(12)
      color: Qt.rgba(details.foreground.r, details.foreground.g, details.foreground.b, 0.05)
      radius: Style.cornerRadius
      Text {
        id: logText
        x: Style.space(6); y: Style.space(6)
        width: parent.width - Style.space(12)
        text: !details.info ? "" : (details.info.log.length === 0 ? "No output yet." : details.info.log.slice(-details.shownLines).join("\n"))
        textFormat: Text.PlainText
        color: details.foreground
        font.family: details.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WrapAnywhere
      }
    }
    Body {
      width: parent.width
      text: "The output names your servers and users. Check it before you share it."
      color: details.dim
      font.pixelSize: Style.font.caption
    }

    Caption { text: "The ssh command"; topPadding: Style.space(4) }
    Item {
      width: parent.width
      implicitHeight: Math.max(cmdText.implicitHeight, cmdCopy.implicitHeight)
      Text {
        id: cmdText
        width: parent.width - cmdCopy.width - Style.space(8)
        text: details.info ? details.info.command : ""
        textFormat: Text.PlainText
        color: details.dim
        font.family: details.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WrapAnywhere
      }
      PanelActionButton {
        id: cmdCopy
        anchors.right: parent.right
        iconText: "󰆏"
        tooltipText: "Copy the command"
        foreground: details.foreground
        fontFamily: details.fontFamily
        onClicked: if (details.info) details.copy(details.info.command, "the ssh command")
      }
    }

    Caption { text: "Esc back  ·  r reconnect  ·  e edit"; topPadding: Style.space(4) }
  }
}
