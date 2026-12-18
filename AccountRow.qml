import QtQuick
import qs.Commons
import qs.Commons as Commons

// One account in Agent Hopper's popup. Everything it shows arrives ready-made
// in `row` as flat fields (see BarWidget.accountRows), so it reads nothing from outside
// itself, and a click comes back out through `picked`.
Rectangle {
  id: root

  property var row: ({})
  readonly property var popupColors: Commons.Color.popups
  property color textColor: popupColors.text
  property color mutedColor: Commons.Util.alpha(popupColors.text, 0.62)
  property int numberColumn: Style.space(46)
  property int markerColumn: Style.space(14)

  signal picked(string accountId)

  readonly property var fonts: Style.font
  readonly property var gaps: Style.spacing
  readonly property bool pickable: row.pickable === true
  readonly property bool signedOut: row.signedOut === true

  function field(name) { return row && row[name] !== undefined && row[name] !== null ? String(row[name]) : "" }
  function tone(name) { return field(name) !== "" ? field(name) : String(root.textColor) }

  height: gaps.popupRowHeight
  color: area.containsMouse && pickable ? Style.hoverFill : (row.current === true ? Style.selectedFill : "transparent")
  radius: Style.cornerRadius > 0 ? Style.space(4) : 0

  component Cell: Text {
    readonly property var fonts: Style.font
    horizontalAlignment: Text.AlignRight
    textFormat: Text.PlainText
    font.family: fonts.family
    font.pixelSize: fonts.body
    font.features: ({ "tnum": 1 })
  }

  Row {
    anchors.fill: parent
    anchors.leftMargin: Style.space(2)
    anchors.rightMargin: Style.space(2)

    Text {
      width: root.markerColumn
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: root.row.current === true ? "●" : (root.row.pending === true ? "○" : "")
      color: Commons.Color.accent
      font.family: root.fonts.family
      font.pixelSize: root.fonts.caption
    }

    Text {
      width: parent.width - root.markerColumn - root.numberColumn * (root.signedOut ? 2 : 4)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: root.field("name")
      color: root.signedOut ? root.mutedColor : root.textColor
      font.family: root.fonts.family
      font.pixelSize: root.fonts.body
      font.bold: root.row.current === true
      elide: Text.ElideRight
    }

    Cell {
      visible: root.signedOut
      width: root.numberColumn * 2
      anchors.verticalCenter: parent.verticalCenter
      text: root.field("signedOutText")
      color: Commons.Color.urgent
      font.pixelSize: root.fonts.bodySmall
    }

    Cell { visible: !root.signedOut; width: root.numberColumn; anchors.verticalCenter: parent.verticalCenter; text: root.field("shortText"); color: root.tone("shortColor") }
    Cell { visible: !root.signedOut; width: root.numberColumn; anchors.verticalCenter: parent.verticalCenter; text: root.field("weeklyText"); color: root.tone("weeklyColor") }
    Cell { visible: !root.signedOut; width: root.numberColumn; anchors.verticalCenter: parent.verticalCenter; text: root.field("shortLeft"); color: root.tone("shortColor") }
    Cell { visible: !root.signedOut; width: root.numberColumn; anchors.verticalCenter: parent.verticalCenter; text: root.field("weeklyLeft"); color: root.tone("weeklyColor") }
  }

  MouseArea {
    id: area
    anchors.fill: parent
    hoverEnabled: true
    enabled: root.pickable
    cursorShape: root.pickable ? Qt.PointingHandCursor : Qt.ArrowCursor
    onClicked: root.picked(root.field("id"))
  }
}
