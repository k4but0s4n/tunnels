import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// The Tunnels mark, drawn natively: a tunnel arch in a hill, on a 24-unit
// grid, stroked in the bar's foreground. A small badge tells the state by
// shape, not only colour: a dot while reconnecting, "!" when one stopped, a
// pause bar when all are paused, a slash when the service is off.
Item {
  id: root

  property real iconSize: Style.font.icon
  property color color: Commons.Color.foreground
  property color badgeColor: Model.readable(Commons.Color.urgent, Commons.Color.accent, Commons.Color.bar.background, color)
  property color warnColor: Model.readable(Commons.Color.warning, Commons.Color.accent, Commons.Color.bar.background, color)
  property color cutoutColor: Commons.Color.bar.background
  // empty, allUp, reconnecting, failed, allPaused, off
  property string state: "allUp"
  property real strokeScale: 1.0

  readonly property real unit: iconSize / 24
  readonly property real stroke: Math.max(1.25, 2 * unit * strokeScale)

  width: iconSize
  height: iconSize
  implicitWidth: iconSize
  implicitHeight: iconSize
  opacity: state === "allPaused" || state === "off" || state === "empty" ? 0.55 : 1.0

  Shape {
    anchors.fill: parent
    preferredRendererType: Shape.CurveRenderer

    ShapePath {
      strokeColor: root.color
      strokeWidth: root.stroke
      fillColor: "transparent"
      capStyle: ShapePath.FlatCap
      joinStyle: ShapePath.MiterJoin
      // Outer arch.
      startX: 3 * root.unit; startY: 21 * root.unit
      PathLine { x: 3 * root.unit; y: 11 * root.unit }
      PathArc { x: 21 * root.unit; y: 11 * root.unit; radiusX: 9 * root.unit; radiusY: 9 * root.unit }
      PathLine { x: 21 * root.unit; y: 21 * root.unit }
    }

    ShapePath {
      strokeColor: root.color
      strokeWidth: root.stroke
      fillColor: "transparent"
      capStyle: ShapePath.FlatCap
      // Inner arch: the tunnel itself.
      startX: 8 * root.unit; startY: 21 * root.unit
      PathLine { x: 8 * root.unit; y: 13 * root.unit }
      PathArc { x: 16 * root.unit; y: 13 * root.unit; radiusX: 4 * root.unit; radiusY: 4 * root.unit }
      PathLine { x: 16 * root.unit; y: 21 * root.unit }
    }

    ShapePath {
      strokeColor: root.color
      strokeWidth: root.stroke
      fillColor: "transparent"
      capStyle: ShapePath.FlatCap
      // The ground.
      startX: 1 * root.unit; startY: 21 * root.unit
      PathLine { x: 23 * root.unit; y: 21 * root.unit }
    }
  }

  // Service off: a slash across.
  Rectangle {
    visible: root.state === "off"
    anchors.centerIn: parent
    width: parent.width * 1.2
    height: Math.max(1.5, root.stroke)
    color: root.color
    rotation: -45
  }

  // Badge, top right, on a cutout so it reads at 16 px.
  Rectangle {
    id: badge
    visible: root.state === "reconnecting" || root.state === "failed" || root.state === "allPaused"
    width: Math.max(6, root.iconSize * 0.46)
    height: width
    radius: root.state === "allPaused" ? 0 : width / 2
    x: root.iconSize - width * 0.7
    y: -width * 0.25
    color: root.state === "allPaused" ? "transparent" : root.cutoutColor

    Rectangle {
      visible: root.state === "reconnecting"
      anchors.centerIn: parent
      width: parent.width * 0.62
      height: width
      radius: width / 2
      color: root.warnColor

      SequentialAnimation on opacity {
        running: root.state === "reconnecting" && Style.duration(1000) > 0
        loops: Animation.Infinite
        NumberAnimation { to: 0.35; duration: Style.duration(900); easing.type: Easing.InOutSine }
        NumberAnimation { to: 1.0; duration: Style.duration(900); easing.type: Easing.InOutSine }
      }
    }

    Rectangle {
      visible: root.state === "failed"
      anchors.centerIn: parent
      width: parent.width * 0.8
      height: width
      radius: width / 2
      color: root.badgeColor

      Text {
        anchors.centerIn: parent
        text: "!"
        color: Commons.Color.background
        font.family: Style.font.family
        font.pixelSize: Math.max(6, parent.height * 0.85)
        font.bold: true
      }
    }

    Row {
      visible: root.state === "allPaused"
      anchors.centerIn: parent
      spacing: Math.max(1, badge.width * 0.18)
      Rectangle { width: Math.max(1.5, badge.width * 0.2); height: badge.height * 0.7; color: root.color }
      Rectangle { width: Math.max(1.5, badge.width * 0.2); height: badge.height * 0.7; color: root.color }
    }
  }
}
