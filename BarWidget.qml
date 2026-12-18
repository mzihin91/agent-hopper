import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui as Ui
import "Model.js" as Model

// Agent Hopper on the bar: the active account's first three characters, its
// 5-hour and weekly usage, and the time until each resets, every part tinted
// by how close it is to its limit. Click for every account and the
// auto-switch toggle; right-click to refresh.
Ui.BarWidget {
  id: root
  moduleName: "io.github.mzihin91.agent-hopper"

  readonly property string pluginId: "io.github.mzihin91.agent-hopper"
  // Lets the bar say when a fullscreen window covers it.
  readonly property bool acceptsUnderFullscreen: true

  // The plugin's service does the watching and switching, once for every
  // monitor. A bar that can't reach it (a replacement bar gets no service
  // access) builds a read-only tracker of its own after a short grace period.
  // Read through `var` handles: the bar facade and the style groups are typed
  // as plain QtObject, which hides their members from qmllint.
  readonly property var api: bar
  readonly property var fonts: Style.font
  readonly property var gaps: Style.spacing
  readonly property var popupColors: Commons.Color.popups
  readonly property var barColors: Commons.Color.bar

  readonly property var service: api && api.shell ? api.shell.serviceFor(pluginId) : null
  property bool fallbackAllowed: false
  readonly property var tracker: service ? service : (fallbackLoader.item ? fallbackLoader.item : null)

  readonly property var cfg: tracker ? tracker.settings : Model.settingsFrom(root.settings)
  readonly property var active: tracker ? tracker.active : null
  readonly property real now: tracker ? tracker.now : Date.now()

  readonly property real shortPct: active ? Model.effectivePercent(active.short, now) : -1
  readonly property real weeklyPct: active ? Model.effectivePercent(active.weekly, now) : -1
  readonly property real shortReset: active ? Model.effectiveReset(active.short, now) : 0
  readonly property real weeklyReset: active ? Model.effectiveReset(active.weekly, now) : 0
  readonly property string shortLevel: Model.level(shortPct, cfg.warnAt, cfg.criticalAt)
  readonly property string weeklyLevel: Model.level(weeklyPct, cfg.warnAt, cfg.criticalAt)
  readonly property string nameLevel: active && active.signInNeeded
    ? "critical" : Model.worseLevel(shortLevel, weeklyLevel)

  readonly property string nameText: active ? Model.shortName(active.label) : "—"
  readonly property string shortText: percentText(shortPct, !vertical)
  readonly property string weeklyText: percentText(weeklyPct, !vertical)
  readonly property string shortTimeText: timeText(shortReset)
  readonly property string weeklyTimeText: timeText(weeklyReset)

  readonly property string fontFamily: api && api.fontFamily !== "" ? api.fontFamily : fonts.family
  readonly property color foreground: api ? api.barForeground : barColors.text
  readonly property color dividerColor: Commons.Util.alpha(foreground, 0.28)
  readonly property real padX: Style.spaceReal(8.5)
  readonly property real padY: Style.spaceReal(6)

  property bool popupOpen: false
  function close() { popupOpen = false }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onSettingsChanged: shareSettings()
  onServiceChanged: shareSettings()
  Component.onCompleted: shareSettings()

  function shareSettings() {
    if (root.service && typeof root.service.adoptSettings === "function") root.service.adoptSettings(root.settings)
  }

  // ------------------------------------------------------------- text

  function percentText(percent, withSign) {
    if (percent < 0) return "–"
    return Commons.I18n.formatNumber(Math.round(percent)) + (withSign ? "%" : "")
  }

  function timeText(resetMs) {
    const left = Model.remaining(resetMs, root.now)
    return left ? Commons.I18n.formatNumber(left.value) + left.unit : "–"
  }

  function spanText(resetMs) {
    const parts = Model.spanParts(resetMs, root.now)
    if (!parts) return ""
    const f = Commons.I18n.formatNumber
    if (parts.days > 0) return strings.t("duration.days").arg(f(parts.days)).arg(f(parts.hours))
    if (parts.hours > 0) return strings.t("duration.hours").arg(f(parts.hours)).arg(f(parts.minutes))
    return strings.t("duration.minutes").arg(f(parts.minutes))
  }

  function windowLine(key, percent, resetMs) {
    const span = spanText(resetMs)
    return span !== ""
      ? strings.t(key).arg(percentText(percent, true)).arg(span)
      : strings.t(key + "NoReset").arg(percentText(percent, true))
  }

  function labelFor(id) {
    const acct = root.tracker ? Model.findAccount(root.tracker.accounts, id) : null
    return acct ? acct.label : id
  }

  function clockText(ms) {
    return new Date(ms).toLocaleTimeString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat)
  }

  readonly property bool holding: !!tracker && !!active && tracker.holdId !== ""
    && tracker.holdId === active.id && tracker.autoSwitch && tracker.multi

  readonly property string lastSwitchText: {
    const last = tracker ? tracker.lastSwitch : null
    if (!last) return ""
    if (!last.ok) return strings.t("last.failed").arg(clockText(last.at)).arg(Model.shortName(labelFor(last.to)))
    return strings.t("last.ok")
      .arg(clockText(last.at))
      .arg(Model.shortName(labelFor(last.from)))
      .arg(Model.shortName(labelFor(last.to)))
      .arg(strings.t("reason." + last.reason, last.reason))
  }

  readonly property string tooltip: {
    if (!active) {
      return strings.t("noData").arg(Model.providerName(cfg.provider)) + "\n" + strings.t("noData.hint")
    }
    const lines = [active.label + (active.plan !== "" ? " · " + active.plan : "")]
    lines.push(windowLine("tooltip.short", shortPct, shortReset))
    lines.push(windowLine("tooltip.weekly", weeklyPct, weeklyReset))
    if (active.signInNeeded) lines.push(strings.t("tooltip.signIn"))
    if (tracker && tracker.multi) {
      if (tracker.pendingTarget !== "") lines.push(strings.t("switching").arg(labelFor(tracker.pendingTarget)))
      else if (!tracker.autoSwitch) lines.push(strings.t("tooltip.autoOff"))
      else lines.push(holding ? strings.t("tooltip.hold") : strings.t("tooltip.autoOn"))
    }
    if (lastSwitchText !== "") lines.push(lastSwitchText)
    if (!service) lines.push(strings.t("noService"))
    lines.push(strings.t("tooltip.hint"))
    return lines.join("\n")
  }

  // ----------------------------------------------------------- colors

  function levelColor(level, base) {
    if (level === "critical") return root.api ? root.api.urgent : Commons.Color.urgent
    if (level === "warning") return Commons.Color.warning
    if (level === "unknown") return Commons.Util.alpha(base, 0.5)
    return base
  }

  // ---------------------------------------------------------- actions

  function refreshNow() {
    if (root.tracker) root.tracker.refresh()
  }

  // Saved to this widget's entry in shell.json, so it outlives a restart.
  // Until the saved setting comes back (or if it can't be saved), the
  // tracker holds the choice itself.
  function setAutoSwitch(on) {
    if (!root.tracker) return
    root.tracker.autoOverride = on ? 1 : 0
    if (!root.api || !root.api.shell || typeof root.api.shell.updateEntryInline !== "function") return
    const next = ({})
    const current = root.settings || ({})
    for (const key in current) if (key !== "id") next[key] = current[key]
    next.autoSwitch = on
    root.api.shell.updateEntryInline(root.pluginId, next)
  }

  // Content stays put against the edge the bar grows the widget from.
  function alignedOffset(available, used, margin) {
    if (root.fixedEdge === "start") return margin
    if (root.fixedEdge === "end") return available - used - margin
    return (available - used) / 2
  }


  function pickAccount(id) {
    if (root.tracker) root.tracker.pick(id)
  }

  // Rows report clicks through a signal; wired here, where `root` is in
  // scope, so a row never reaches outside itself.
  function wireRow(item) {
    if (item && item.picked) item.picked.connect(root.pickAccount)
  }

  // Every account as the popup draws it, colors and all.
  readonly property var accountRows: {
    const list = tracker ? tracker.accounts : []
    const out = []
    for (let i = 0; i < list.length; i++) {
      const a = list[i]
      const sPct = Model.effectivePercent(a.short, now)
      const wPct = Model.effectivePercent(a.weekly, now)
      const sColor = levelColor(Model.level(sPct, cfg.warnAt, cfg.criticalAt), popupText)
      const wColor = levelColor(Model.level(wPct, cfg.warnAt, cfg.criticalAt), popupText)
      const current = !!active && a.id === active.id
      out.push({
        id: a.id,
        name: a.label + (a.plan !== "" ? "  " + a.plan : ""),
        current: current,
        pending: !!tracker && tracker.pendingTarget === a.id,
        pickable: !current && !a.signInNeeded && a.id !== "",
        signedOut: a.signInNeeded,
        signedOutText: strings.t("popup.signIn"),
        // Flat fields: a list nested in a model row doesn't come back out
        // of the model as a JavaScript array.
        shortText: percentText(sPct, true),
        weeklyText: percentText(wPct, true),
        shortLeft: timeText(Model.effectiveReset(a.short, now)),
        weeklyLeft: timeText(Model.effectiveReset(a.weekly, now)),
        shortColor: String(sColor),
        weeklyColor: String(wColor)
      })
    }
    return out
  }

  // --------------------------------------------------------- fallback

  Timer {
    interval: 3000
    running: !root.service && !root.fallbackAllowed
    onTriggered: root.fallbackAllowed = true
  }

  Component {
    id: fallbackComponent
    Tracker { canSwitch: false }
  }

  Loader {
    id: fallbackLoader
    active: !root.service && root.fallbackAllowed
    sourceComponent: fallbackComponent
  }

  Binding {
    target: fallbackLoader.item
    property: "settings"
    value: Model.settingsFrom(root.settings)
    when: fallbackLoader.item !== null
  }

  Binding {
    target: fallbackLoader.item
    property: "ticking"
    value: !root.underFullscreen
    when: fallbackLoader.item !== null
  }

  // -------------------------------------------------------------- bar

  component Segment: Text {
    readonly property var fonts: Style.font
    textFormat: Text.PlainText
    font.pixelSize: fonts.body
    font.features: ({ "tnum": 1 })
    renderType: Text.NativeRendering
    verticalAlignment: Text.AlignVCenter
  }

  component StackedSegment: Segment {
    horizontalAlignment: Text.AlignHCenter
    fontSizeMode: Text.HorizontalFit
    minimumPixelSize: fonts.caption
  }

  component Divider: Rectangle {
    readonly property var fonts: Style.font
    implicitWidth: Math.max(1, Style.space(1))
    implicitHeight: Math.round(fonts.body * 0.9)
  }

  Ui.WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    hasVisualContent: true
    fixedWidth: root.vertical ? -1 : Math.ceil(row.implicitWidth + root.padX * 2)
    fixedHeight: root.vertical ? Math.ceil(column.implicitHeight + root.padY * 2) : -1
    tooltipText: root.tooltip
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refreshNow()
      else if (mouseButton === Qt.LeftButton) root.popupOpen = !root.popupOpen
    }

    // Horizontal bar: [mzi] | [68% 20%] | [42 5D]
    Row {
      id: row
      visible: !root.vertical
      x: root.alignedOffset(button.width, implicitWidth, root.padX)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(7)
      scale: button.pressScale

      Segment {
        anchors.verticalCenter: parent.verticalCenter
        text: root.nameText
        font.family: root.fontFamily
        font.bold: true
        color: root.levelColor(root.nameLevel, root.foreground)
      }
      Divider { anchors.verticalCenter: parent.verticalCenter; color: root.dividerColor }
      Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)
        Segment { text: root.shortText; font.family: root.fontFamily; color: root.levelColor(root.shortLevel, root.foreground) }
        Segment { text: root.weeklyText; font.family: root.fontFamily; color: root.levelColor(root.weeklyLevel, root.foreground) }
      }
      Divider { anchors.verticalCenter: parent.verticalCenter; color: root.dividerColor }
      Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)
        Segment { text: root.shortTimeText; font.family: root.fontFamily; color: root.levelColor(root.shortLevel, root.foreground) }
        Segment { text: root.weeklyTimeText; font.family: root.fontFamily; color: root.levelColor(root.weeklyLevel, root.foreground) }
      }
    }

    // Vertical bar: the same three sections stacked, one value a line.
    Column {
      id: column
      visible: root.vertical
      width: parent.width
      y: root.alignedOffset(button.height, implicitHeight, root.padY)
      spacing: Style.space(2)
      scale: button.pressScale

      StackedSegment {
        width: column.width
        text: root.nameText
        font.family: root.fontFamily
        font.bold: true
        color: root.levelColor(root.nameLevel, root.foreground)
      }
      Item {
        width: column.width
        height: Style.space(5)
        Divider { anchors.centerIn: parent; rotation: 90; color: root.dividerColor }
      }
      StackedSegment { width: column.width; text: root.shortText; font.family: root.fontFamily; color: root.levelColor(root.shortLevel, root.foreground) }
      StackedSegment { width: column.width; text: root.weeklyText; font.family: root.fontFamily; color: root.levelColor(root.weeklyLevel, root.foreground) }
      Item {
        width: column.width
        height: Style.space(5)
        Divider { anchors.centerIn: parent; rotation: 90; color: root.dividerColor }
      }
      StackedSegment { width: column.width; text: root.shortTimeText; font.family: root.fontFamily; color: root.levelColor(root.shortLevel, root.foreground) }
      StackedSegment { width: column.width; text: root.weeklyTimeText; font.family: root.fontFamily; color: root.levelColor(root.weeklyLevel, root.foreground) }
    }
  }

  // ------------------------------------------------------------ popup

  readonly property color popupText: popupColors.text
  readonly property color popupMuted: Commons.Util.alpha(popupColors.text, 0.62)
  readonly property int numberColumn: Style.space(46)
  readonly property int markerColumn: Style.space(14)

  component Caption: Text {
    readonly property var fonts: Style.font
    textFormat: Text.PlainText
    font.family: fonts.family
    font.pixelSize: fonts.caption
    wrapMode: Text.Wrap
  }

  Ui.PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(440))
    contentHeight: popup.fittedContentHeight(popupColumn.implicitHeight)

    Column {
      id: popupColumn
      width: parent.width
      spacing: root.gaps.md

      // Title and refresh.
      Item {
        width: popupColumn.width
        height: Math.max(title.implicitHeight, refreshLabel.implicitHeight)

        Text {
          id: title
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("popup.title").arg(Model.providerName(root.cfg.provider))
          color: root.popupText
          font.family: root.fonts.family
          font.pixelSize: root.fonts.subtitle
          font.bold: true
        }

        Text {
          id: refreshLabel
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.tracker && root.tracker.refreshing ? strings.t("popup.refreshing") : strings.t("popup.refresh")
          color: refreshArea.containsMouse ? root.popupText : root.popupMuted
          font.family: root.fonts.family
          font.pixelSize: root.fonts.bodySmall

          MouseArea {
            id: refreshArea
            anchors.fill: parent
            anchors.margins: -Style.space(4)
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.refreshNow()
          }
        }
      }

      // Column heads: two groups, then what each column is.
      Row {
        width: popupColumn.width
        visible: root.accountRows.length > 0

        Item { width: popupColumn.width - root.numberColumn * 4; height: 1 }
        Caption { width: root.numberColumn * 2; horizontalAlignment: Text.AlignRight; wrapMode: Text.NoWrap; text: strings.t("popup.col.used"); color: root.popupMuted }
        Caption { width: root.numberColumn * 2; horizontalAlignment: Text.AlignRight; wrapMode: Text.NoWrap; text: strings.t("popup.col.resetsIn"); color: root.popupMuted }
      }

      Row {
        width: popupColumn.width
        visible: root.accountRows.length > 0

        Item { width: root.markerColumn; height: 1 }
        Caption {
          width: popupColumn.width - root.markerColumn - root.numberColumn * 4
          text: strings.t("popup.col.account")
          color: root.popupMuted
          elide: Text.ElideRight
          wrapMode: Text.NoWrap
        }
        Caption { width: root.numberColumn; horizontalAlignment: Text.AlignRight; text: strings.t("popup.col.short"); color: root.popupMuted }
        Caption { width: root.numberColumn; horizontalAlignment: Text.AlignRight; text: strings.t("popup.col.weekly"); color: root.popupMuted }
        Caption { width: root.numberColumn; horizontalAlignment: Text.AlignRight; text: strings.t("popup.col.shortReset"); color: root.popupMuted }
        Caption { width: root.numberColumn; horizontalAlignment: Text.AlignRight; text: strings.t("popup.col.weeklyReset"); color: root.popupMuted }
      }

      // One line per account; click one to move new sessions to it.
      Column {
        id: accountList
        width: popupColumn.width
        spacing: Style.space(2)

        Repeater {
          model: root.accountRows
          onItemAdded: function(index, item) { root.wireRow(item) }

          // Colors and column widths default to the popup's own, the same
          // ones the column heads above use.
          AccountRow {
            required property var modelData
            width: parent ? parent.width : 0
            row: modelData
          }
        }
      }

      Caption {
        width: popupColumn.width
        visible: !root.active
        text: strings.t("noData").arg(Model.providerName(root.cfg.provider)) + ". " + strings.t("noData.hint") + "."
        color: root.popupMuted
      }

      Caption {
        width: popupColumn.width
        visible: root.accountRows.length > 0
        text: root.tracker && root.tracker.multi ? strings.t("popup.pickHint") : strings.t("popup.single")
        color: root.popupMuted
      }

      Ui.PanelSeparator { width: popupColumn.width; visible: autoRow.visible }

      // Auto-switch toggle, saved to this widget's settings.
      Item {
        id: autoRow
        width: popupColumn.width
        height: Math.max(autoLabel.implicitHeight, autoToggle.implicitHeight)
        visible: !!root.tracker && root.tracker.multi && !!root.service

        Text {
          id: autoLabel
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("popup.auto")
          color: root.popupText
          font.family: root.fonts.family
          font.pixelSize: root.fonts.body
        }

        Ui.ToggleSwitch {
          id: autoToggle
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          checked: !!root.tracker && root.tracker.autoSwitch
          foreground: root.popupText
          accent: Commons.Color.accent
          onToggled: root.setAutoSwitch(!autoToggle.checked)
        }
      }

      Caption {
        width: popupColumn.width
        visible: autoRow.visible
        text: strings.t("popup.autoHint")
        color: root.popupMuted
      }

      Row {
        width: popupColumn.width
        spacing: Style.space(8)
        visible: root.holding

        Caption {
          width: popupColumn.width - resumeLabel.implicitWidth - Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          text: strings.t("popup.hold").arg(root.active ? root.active.label : "")
          color: root.popupMuted
        }
        Caption {
          id: resumeLabel
          anchors.verticalCenter: parent.verticalCenter
          wrapMode: Text.NoWrap
          text: strings.t("popup.resume")
          color: resumeArea.containsMouse ? root.popupText : Commons.Color.accent
          font.underline: resumeArea.containsMouse

          MouseArea {
            id: resumeArea
            anchors.fill: parent
            anchors.margins: -Style.space(4)
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.tracker) root.tracker.resumeAuto()
          }
        }
      }

      Caption {
        width: popupColumn.width
        visible: root.lastSwitchText !== ""
        text: root.lastSwitchText
        color: root.tracker && root.tracker.lastSwitch && !root.tracker.lastSwitch.ok ? Commons.Color.urgent : root.popupMuted
      }

      Caption {
        width: popupColumn.width
        visible: !root.service
        text: strings.t("noService")
        color: root.popupMuted
      }
    }
  }
}
