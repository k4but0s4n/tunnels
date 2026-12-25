import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// The Tunnels bar widget and its panel, built like Omarchy's own Tailscale
// and Dropbox panels: the same hero, rows, cursor and keys, in the theme's
// colours. All the work happens in tunnelsd; this only shows its state and
// sends it commands through the `tunnels` command.
Panel {
  id: root
  moduleName: "k4but0s4n.tunnels"
  ipcTarget: "k4but0s4n.tunnels"
  manageIpc: false

  property var shell: null
  property var manifest: null

  // One shared watcher for every monitor: the plugin's own service. Under a
  // replacement bar that can't hand it out, this widget runs its own.
  readonly property var sharedService: {
    var s = root.shell || (root.bar ? root.bar.shell : null)
    return s && typeof s.serviceFor === "function" ? s.serviceFor("k4but0s4n.tunnels") : null
  }
  readonly property var svc: sharedService || (ownService.item ? ownService.item : null)

  readonly property var tunnels: svc ? svc.tunnels : []
  readonly property bool serviceRunning: svc ? svc.running : false
  readonly property string iconState: !serviceRunning ? "off" : (svc ? svc.overall : "empty")

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null
  readonly property Item rowColumn: panel.loadedContent ? panel.loadedContent.rowColumn : null

  // "list"; "form" while adding or editing a tunnel; "details" for one
  // tunnel's log and history; "settings".
  property string view: "list"
  property string formEditingId: ""
  property string detailsId: ""

  property int rowIndex: 0
  property string focusSection: "rows"   // "header" or "rows"
  property bool cursorActive: false
  property double nowMs: Date.now()

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: Model.readable(bar ? bar.urgent : Commons.Color.urgent, Commons.Color.urgent, Commons.Color.background, foreground)
  readonly property color warning: Model.readable(Commons.Color.warning, Commons.Color.accent, Commons.Color.background, foreground)
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var selected: tunnels.length > 0 ? tunnels[Math.max(0, Math.min(rowIndex, tunnels.length - 1))] : null

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Loader {
    id: ownService
    active: root.sharedService === null
    source: "Service.qml"
    onLoaded: if (item && "settings" in item) item.settings = Qt.binding(function() { return root.settings })
  }

  function stateColor(t) {
    if (!t) return root.foreground
    if (t.state === "failed") return root.urgent
    if (t.state === "waiting" || t.state === "connecting" || t.state === "offline") return root.warning
    if (t.state === "paused" || t.state === "standby") return root.dim
    return root.foreground
  }

  function moveCursor(dy) {
    cursorActive = true
    if (dy === 0) return
    if (focusSection === "header") {
      if (dy > 0 && tunnels.length > 0) { focusSection = "rows"; rowIndex = 0 }
      return
    }
    if (dy < 0 && rowIndex === 0) { focusSection = "header"; if (panelFlick) panelFlick.contentY = 0; return }
    rowIndex = Math.max(0, Math.min(tunnels.length - 1, rowIndex + dy))
    scrollCursorIntoView()
  }

  function activateCursor() {
    if (!svc) return
    if (!serviceRunning) { svc.startService(); return }
    if (focusSection === "header") svc.setAllPaused(Model.anyActive(tunnels))
    else svc.toggle(selected)
  }

  function scrollCursorIntoView() {
    if (!panelFlick || !rowColumn || rowIndex >= rowColumn.children.length) return
    var item = rowColumn.children[rowIndex]
    Qt.callLater(function() {
      if (!item || !panelFlick) return
      var margin = Style.space(6)
      var top = item.mapToItem(panelFlick.contentItem, 0, 0).y
      var bottom = top + item.height
      var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
      if (top < panelFlick.contentY + margin) panelFlick.contentY = Math.max(0, top - margin)
      else if (bottom > panelFlick.contentY + panelFlick.height - margin)
        panelFlick.contentY = Math.min(maxY, bottom + margin - panelFlick.height)
    })
  }

  // The new-tunnel / edit form, inside the panel.
  function showForm(t) {
    if (!root.serviceRunning) { root.openUi(t ? ["--select", t.name] : ["--new"]); return }
    root.formEditingId = t ? t.id : ""
    root.view = "form"
  }

  function closeForm(message) {
    root.view = "list"
    if (message && root.svc) root.svc.say(message, false)
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  // One tunnel's log and history, inside the panel.
  function showDetails(t) {
    if (!t) return
    if (!root.serviceRunning) { root.openUi(["--select", t.name]); return }
    root.detailsId = t.id
    root.view = "details"
  }

  function showSettings() { root.view = "settings" }

  function openUi(extra) {
    if (svc) svc.openUi(extra)
    root.close()
  }

  function openApp() {
    if (svc) svc.openApp(null)
    root.close()
  }

  onOpenedChanged: if (opened) {
    if (view !== "form") view = "list"
    cursorActive = false
    nowMs = Date.now()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }
  onTunnelsChanged: if (rowIndex >= tunnels.length) rowIndex = Math.max(0, tunnels.length - 1)

  // Live "Up · 2 h" and "Retry in 12 s", only while the panel is open.
  Timer {
    interval: 1000
    repeat: true
    running: root.opened
    onTriggered: root.nowMs = Date.now()
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function status(): string { return Model.summary(root.tunnels, root.serviceRunning) }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    tooltipText: Model.tooltip(root.tunnels, root.serviceRunning, root.nowMs)
    iconComponent: Component {
      Item {
        TunnelsIcon {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          iconSize: button.iconSize
          color: root.barForeground
          state: root.iconState
        }
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.openApp()
      else if (buttonCode === Qt.MiddleButton) { if (root.svc) root.svc.setAllPaused(Model.anyActive(root.tunnels)) }
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(root.view === "list" ? 620 : 760))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias rowColumn: rowColumn
      implicitHeight: root.view === "form" && formLoader.item ? formLoader.item.implicitHeight
                    : (root.view !== "list" && pageLoader.item ? pageLoader.item.implicitHeight : column.implicitHeight)
      anchors.fill: parent
      // The form's text fields get every key while it is open.
      blocked: root.view !== "list"
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dy)
      }
      onActivateRequested: root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (!root.svc) return
        var s = root.selected
        if (t === "r" && s) root.svc.reconnect(s)
        else if (t === "o" && s && s.url) root.svc.openUrl(s.url)
        else if (t === "l" && s) root.showDetails(s)
        else if (t === ",") root.showSettings()
        else if (t === "e" && s) root.showForm(s)
        else if (t === "n") root.showForm(null)
        else if (t === "p") root.svc.setAllPaused(Model.anyActive(root.tunnels))
        else if (t === "a" && s && s.group) root.svc.toggleGroup(s.group)
        else if (t === "s" && !root.serviceRunning) root.svc.startService()
      }

      Flickable {
        id: formFlick
        anchors.fill: parent
        visible: root.view === "form"
        contentWidth: width
        contentHeight: formLoader.item ? formLoader.item.implicitHeight : 0
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Loader {
          id: formLoader
          width: formFlick.width
          active: root.view === "form"
          sourceComponent: TunnelForm {
            objectName: "tunnelForm"
            width: formLoader.width
            svc: root.svc
            editingId: root.formEditingId
            foreground: root.foreground
            urgent: root.urgent
            warning: root.warning
            fontFamily: root.fontFamily
            onFinished: function(message) { root.closeForm(message) }
          }
          onLoaded: item.forceActiveFocus()
        }
      }

      // Log and history, or settings.
      Flickable {
        id: pageFlick
        anchors.fill: parent
        visible: root.view === "details" || root.view === "settings"
        contentWidth: width
        contentHeight: pageLoader.item ? pageLoader.item.implicitHeight : 0
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Loader {
          id: pageLoader
          width: pageFlick.width
          active: root.view === "details" || root.view === "settings"
          sourceComponent: root.view === "settings" ? settingsPage : detailsPage
          onLoaded: { pageFlick.contentY = 0; item.forceActiveFocus() }
        }

        Component {
          id: detailsPage
          TunnelDetails {
            objectName: "tunnelDetails"
            width: pageLoader.width
            svc: root.svc
            tunnelId: root.detailsId
            foreground: root.foreground
            urgent: root.urgent
            warning: root.warning
            fontFamily: root.fontFamily
            onFinished: function(message) { root.closeForm(message) }
            onEditRequested: function(t) { root.showForm(t) }
          }
        }

        Component {
          id: settingsPage
          TunnelSettings {
            objectName: "tunnelSettings"
            width: pageLoader.width
            svc: root.svc
            foreground: root.foreground
            urgent: root.urgent
            warning: root.warning
            fontFamily: root.fontFamily
            onFinished: function(message) { root.closeForm(message) }
            onImportRequested: root.openUi(["--import"])
          }
        }
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        visible: root.view === "list"
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          Item {
            id: header
            width: parent.width
            implicitHeight: hero.implicitHeight
            readonly property bool ringVisible: root.cursorActive && root.focusSection === "header"

            PanelHero {
              id: hero
              width: parent.width
              title: "Tunnels"
              meta: Model.summary(root.tunnels, root.serviceRunning).toUpperCase()
              foreground: root.foreground
              fontFamily: root.fontFamily
              iconComponent: Component {
                TunnelsIcon {
                  iconSize: Style.font.display
                  color: root.foreground
                  cutoutColor: Commons.Color.popups.background
                  state: root.iconState
                  strokeScale: 0.8
                }
              }
              trailingControl: Component {
                Row {
                  spacing: Style.space(8)

                  PanelActionButton {
                    iconText: "󰒓"
                    tooltipText: "Settings (,)"
                    foreground: hero.foreground
                    fontFamily: hero.fontFamily
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.showSettings()
                  }

                  PanelActionButton {
                    iconText: "󰖲"
                    tooltipText: "Open Tunnels"
                    foreground: hero.foreground
                    fontFamily: hero.fontFamily
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.openApp()
                  }

                  PanelActionButton {
                    visible: root.serviceRunning
                    iconText: "󰐕"
                    tooltipText: "New tunnel (n)"
                    foreground: hero.foreground
                    fontFamily: hero.fontFamily
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.showForm(null)
                  }

                  ToggleSwitch {
                    id: allSwitch
                    visible: root.serviceRunning && root.tunnels.length > 0
                    anchors.verticalCenter: parent.verticalCenter
                    checked: Model.anyActive(root.tunnels)
                    hasCursor: header.ringVisible
                    foreground: hero.foreground
                    onHovered: function(on) { if (on) { root.cursorActive = true; root.focusSection = "header" } }
                    onToggled: if (root.svc) root.svc.setAllPaused(Model.anyActive(root.tunnels))

                    PanelToolTip {
                      visible: allSwitch.containsMouse
                      text: allSwitch.checked ? "Pause all (p)" : "Resume all (p)"
                      fontFamily: hero.fontFamily
                    }
                  }
                }
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // The service is not running.
          Column {
            visible: !root.serviceRunning
            width: parent.width
            spacing: Style.space(12)

            Text {
              width: parent.width
              text: "The background service keeps your tunnels up while you're logged in. It isn't running, so nothing is connected."
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            ActionRow {
              width: parent.width
              glyph: "󰐊"
              label: "Start the service"
              detail: "systemctl --user enable --now tunnels"
              hasCursor: root.cursorActive
              onActivated: if (root.svc) root.svc.startService()
            }
          }

          // No tunnels yet.
          Column {
            visible: root.serviceRunning && root.tunnels.length === 0
            width: parent.width
            spacing: Style.space(6)

            Text {
              width: parent.width
              text: "No tunnels yet."
              textFormat: Text.PlainText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }
            ActionRow {
              width: parent.width
              glyph: "󰆍"
              label: "Import from ~/.ssh/config"
              detail: "They arrive paused, so nothing logs in by surprise"
              onActivated: root.openUi(["--import"])
            }
            ActionRow {
              width: parent.width
              glyph: "󰐕"
              label: "New tunnel"
              detail: "Paste an ssh command, or fill in the fields"
              onActivated: root.showForm(null)
            }
          }

          // The tunnels.
          Column {
            id: rowColumn
            visible: root.serviceRunning && root.tunnels.length > 0
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: root.tunnels
              // One item per tunnel, so the cursor's row index still finds
              // it: the group's header (when this tunnel starts one), then
              // the tunnel's row.
              Column {
                id: rowItem
                required property var modelData
                required property int index
                readonly property string header: Model.groupHeader(root.tunnels, index)
                width: rowColumn.width
                spacing: Style.space(4)
                Item { width: 1; height: Style.space(4); visible: rowItem.header !== "" && rowItem.index > 0 }
                GroupHeader {
                  visible: rowItem.header !== ""
                  width: parent.width
                  name: rowItem.header
                }
                TunnelRow {
                  width: parent.width
                  tunnel: rowItem.modelData
                  rowIndex: rowItem.index
                }
              }
            }
          }

          // A new version (tunnelsd checks once a day; Settings turns it off).
          ActionRow {
            visible: root.serviceRunning && !!root.svc && !!root.svc.newVersion
            width: parent.width
            glyph: "󰚰"
            label: root.svc ? "Tunnels " + root.svc.newVersion + " is available" : ""
            detail: "Update now: opens a terminal, your tunnels reconnect once"
            onActivated: if (root.svc) root.svc.installUpdate()
          }

          Text {
            visible: root.svc && root.svc.message !== ""
            width: parent.width
            text: root.svc ? root.svc.message : ""
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: root.svc && root.svc.messageIsError ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          PanelSeparator { foreground: root.foreground; visible: root.serviceRunning && root.tunnels.length > 0 }

          Flow {
            visible: root.serviceRunning && root.tunnels.length > 0
            width: parent.width
            spacing: Style.space(14)
            KeyHint { key: "↵"; label: "pause/resume" }
            KeyHint { key: "r"; label: "reconnect" }
            KeyHint { key: "o"; label: "open" }
            KeyHint { key: "l"; label: "log" }
            KeyHint { key: "n"; label: "new" }
            KeyHint { key: "a"; label: "group on/off"; visible: root.tunnels.some(function(t) { return !!t.group }) }
            KeyHint { key: ","; label: "settings" }
          }
        }
      }
    }
  }

  component KeyHint: Row {
    property string key: ""
    property string label: ""
    spacing: Style.space(5)
    Text { text: parent.key; textFormat: Text.PlainText; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
    Text { text: parent.label; textFormat: Text.PlainText; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
  }

  component ActionRow: CursorSurface {
    id: actionRow
    property string glyph: ""
    property string label: ""
    property string detail: ""
    signal activated()
    foreground: root.foreground
    implicitHeight: actionContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: actionRow.hasCursor = true
      onExited: actionRow.hasCursor = false
      onClicked: actionRow.activated()
    }

    RowLayout {
      id: actionContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(10)

      Text {
        text: actionRow.glyph
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignVCenter
      }
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text { Layout.fillWidth: true; text: actionRow.label; textFormat: Text.PlainText; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.body; elide: Text.ElideRight }
        Text { Layout.fillWidth: true; text: actionRow.detail; textFormat: Text.PlainText; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; elide: Text.ElideRight }
      }
    }
  }

  // A group's name, how many of it are up, and one switch for the group.
  component GroupHeader: RowLayout {
    id: groupHeader
    property string name: ""
    readonly property bool isGroup: name !== "No group"
    spacing: Style.space(8)
    Text {
      Layout.leftMargin: Style.space(10)
      text: groupHeader.name
      textFormat: Text.PlainText
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      font.capitalization: Font.AllUppercase
      font.letterSpacing: 0.6
    }
    Text {
      text: Model.groupSummary(root.tunnels, groupHeader.name)
      textFormat: Text.PlainText
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    Item { Layout.fillWidth: true }
    ToggleSwitch {
      id: groupSwitch
      visible: groupHeader.isGroup
      Layout.rightMargin: Style.space(10)
      checked: Model.anyActive(Model.groupMembers(root.tunnels, groupHeader.name))
      cursorRing: false
      trackHeight: Math.max(12, Math.round(Style.spacing.controlHeight * 0.34))
      foreground: root.foreground
      onToggled: if (root.svc) root.svc.toggleGroup(groupHeader.name)
      PanelToolTip {
        visible: groupSwitch.containsMouse
        text: (groupSwitch.checked ? "Pause " : "Resume ") + groupHeader.name + " (a)"
        fontFamily: root.fontFamily
      }
    }
  }

  component TunnelRow: CursorSurface {
    id: row
    property var tunnel: null
    property int rowIndex: 0
    readonly property bool isCurrent: root.focusSection === "rows" && root.rowIndex === rowIndex
    readonly property color tone: root.stateColor(tunnel)

    hasCursor: root.cursorActive && isCurrent
    foreground: root.foreground
    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      onEntered: { root.cursorActive = true; root.focusSection = "rows"; root.rowIndex = row.rowIndex }
      onClicked: function(mouse) {
        if (!root.svc) return
        if (mouse.button === Qt.RightButton) root.showDetails(row.tunnel)
        else if (mouse.button === Qt.MiddleButton) root.svc.reconnect(row.tunnel)
        else root.rowIndex = row.rowIndex
      }
    }

    ColumnLayout {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(3)

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)

        // State by shape as well as colour.
        Item {
          Layout.preferredWidth: Style.space(12)
          Layout.preferredHeight: Style.space(12)
          Layout.alignment: Qt.AlignVCenter
          Rectangle {
            visible: row.tunnel && row.tunnel.state === "up"
            anchors.centerIn: parent
            width: parent.width * 0.75; height: width; radius: width / 2
            color: row.tone
          }
          Rectangle {
            visible: row.tunnel && (row.tunnel.state === "waiting" || row.tunnel.state === "connecting" || row.tunnel.state === "offline")
            anchors.centerIn: parent
            width: parent.width * 0.8; height: width; radius: width / 2
            color: "transparent"
            border.width: Math.max(1.5, width * 0.16)
            border.color: row.tone
          }
          // Standby (on demand, or held by a network rule): a hollow square.
          Rectangle {
            visible: row.tunnel && row.tunnel.state === "standby"
            anchors.centerIn: parent
            width: parent.width * 0.62; height: width; radius: width * 0.18
            color: "transparent"
            border.width: Math.max(1.5, width * 0.18)
            border.color: row.tone
          }
          Row {
            visible: row.tunnel && row.tunnel.state === "paused"
            anchors.centerIn: parent
            spacing: Math.max(2, parent.width * 0.2)
            Rectangle { width: Math.max(2, parent.parent.width * 0.18); height: parent.parent.height * 0.75; color: row.tone }
            Rectangle { width: Math.max(2, parent.parent.width * 0.18); height: parent.parent.height * 0.75; color: row.tone }
          }
          Text {
            visible: row.tunnel && row.tunnel.state === "failed"
            anchors.centerIn: parent
            text: "!"
            color: row.tone
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
          }
        }

        Text {
          Layout.fillWidth: true
          text: row.tunnel ? row.tunnel.name : ""
          textFormat: Text.PlainText
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          elide: Text.ElideRight
        }

        Text {
          text: Model.statusText(row.tunnel, root.nowMs)
          textFormat: Text.PlainText
          color: row.tone
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        ToggleSwitch {
          id: rowSwitch
          checked: row.tunnel ? !row.tunnel.paused : false
          cursorRing: false
          trackHeight: Math.max(14, Math.round(Style.spacing.controlHeight * 0.4))
          foreground: root.foreground
          onToggled: if (root.svc) root.svc.toggle(row.tunnel)
        }
      }

      Text {
        Layout.fillWidth: true
        Layout.leftMargin: Style.space(22)
        text: row.tunnel ? (row.tunnel.route || row.tunnel.description) : ""
        textFormat: Text.PlainText
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }

      Text {
        visible: row.tunnel && !!row.tunnel.problem && (row.tunnel.state === "failed" || row.isCurrent)
        Layout.fillWidth: true
        Layout.leftMargin: Style.space(22)
        text: row.tunnel && row.tunnel.problem ? row.tunnel.problem : ""
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: row.tone
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      // The current row opens up: server, service check, and its actions.
      ColumnLayout {
        visible: row.isCurrent && root.cursorActive
        Layout.fillWidth: true
        Layout.leftMargin: Style.space(22)
        Layout.topMargin: Style.space(4)
        spacing: Style.space(4)

        Detail { label: "Server"; value: row.tunnel && row.tunnel.server ? row.tunnel.server : "" }
        Detail { label: "Service"; value: row.tunnel && row.tunnel.service ? row.tunnel.service : ""; visible: value !== "" }

        RowLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(4)
          spacing: Style.space(6)
          PanelActionButton { iconText: "󰑐"; tooltipText: "Reconnect (r)"; foreground: root.foreground; fontFamily: root.fontFamily; onClicked: if (root.svc) root.svc.reconnect(row.tunnel) }
          PanelActionButton { iconText: "󰏌"; tooltipText: "Open " + (row.tunnel && row.tunnel.url ? row.tunnel.url : "") + " (o)"; visible: row.tunnel && !!row.tunnel.url; foreground: root.foreground; fontFamily: root.fontFamily; onClicked: if (root.svc) root.svc.openUrl(row.tunnel.url) }
          PanelActionButton { iconText: "󰏫"; tooltipText: "Edit (e)"; foreground: root.foreground; fontFamily: root.fontFamily; onClicked: root.showForm(row.tunnel) }
          PanelActionButton { iconText: "󰉹"; tooltipText: "Log and details (l)"; foreground: root.foreground; fontFamily: root.fontFamily; onClicked: root.showDetails(row.tunnel) }
          Item { Layout.fillWidth: true }
        }
      }
    }
  }

  component Detail: RowLayout {
    property string label: ""
    property string value: ""
    Layout.fillWidth: true
    spacing: Style.space(8)
    Text { text: parent.label; textFormat: Text.PlainText; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
    Item { Layout.fillWidth: true }
    Text { text: parent.value; textFormat: Text.PlainText; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.caption; elide: Text.ElideLeft; Layout.maximumWidth: Style.space(260) }
  }
}
