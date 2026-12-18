import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// The engine behind Agent Hopper. It reads the usage record Omarchy's own
// collectors keep for one provider, ticks the clock the countdowns read,
// refreshes the record every few minutes, and, when canSwitch is set, moves
// new sessions to the account Model.chooseTarget picks.
//
// Service.qml runs the one instance that switches. A widget only builds its
// own, with canSwitch off, when its bar can't reach the service; a bar
// surface exists per monitor, and two switchers would race each other.
Item {
  id: root
  visible: false

  property var settings: Model.settingsFrom(null)
  property bool canSwitch: false
  property bool ticking: true
  // -1 follows settings.autoSwitch; 0 or 1 overrides it until the shell
  // restarts, for when the choice can't be written back to shell.json.
  property int autoOverride: -1

  readonly property string provider: settings.provider
  readonly property bool autoSwitch: autoOverride === -1 ? settings.autoSwitch : autoOverride === 1
  readonly property string recordPath: Model.recordPath(Quickshell.env("XDG_STATE_HOME"), Quickshell.env("HOME"), provider)

  property var record: null
  property string recordKey: ""
  property real now: Date.now()

  readonly property var parsed: Model.normalizeRecord(record)
  readonly property var accounts: parsed.accounts
  readonly property string activeId: parsed.activeId
  readonly property var active: parsed.accounts.length > 0 ? Model.findAccount(parsed.accounts, parsed.activeId) : null
  readonly property bool multi: parsed.multi
  readonly property bool refreshing: refreshProcess.running
  readonly property bool switching: switchProcess.running || pendingTarget !== ""

  // A hand-picked account, kept until it runs out (see Model.chooseTarget).
  property string holdId: ""
  property string lastSeenActiveId: ""
  property string pendingTarget: ""
  property real pendingSince: 0
  property real lastSwitchAt: 0
  // { at, from, to, reason, ok } of the last switch this instance made.
  property var lastSwitch: null
  property var blocked: ({})

  readonly property bool nearLimit: {
    if (!active) return false
    const limit = settings.exhaustedAt
    return Model.effectivePercent(active.short, now) >= limit - 10
      || Model.effectivePercent(active.weekly, now) >= limit - 5
  }

  readonly property int pendingTimeoutMs: 120000
  readonly property int switchCooldownMs: 60000
  readonly property int retryAfterFailureMs: 300000
  readonly property int maxRecordBytes: 2 * 1024 * 1024

  onRecordPathChanged: {
    root.record = null
    root.recordKey = ""
    root.lastSeenActiveId = ""
    root.holdId = ""
  }
  onAutoSwitchChanged: if (autoSwitch) Qt.callLater(root.evaluate)
  // Once the saved setting catches up with an override, the setting rules.
  onSettingsChanged: {
    if (autoOverride !== -1 && settings.autoSwitch === (autoOverride === 1)) autoOverride = -1
  }

  // ------------------------------------------------------------ record

  FileView {
    id: recordFile
    path: root.recordPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.parse(text())
    onLoadFailed: root.parse("")
  }

  function parse(content) {
    const text = String(content || "")
    if (text.length > root.maxRecordBytes) {
      console.warn("agent-hopper: ignoring oversized usage record", root.recordPath)
      text = ""
    }
    // Every collector run stamps updatedAt even when nothing changed.
    const key = text.replace(/"updatedAt"\s*:\s*"[^"]*"/, "")
    if (key === root.recordKey) return
    let next = null
    if (text !== "") {
      try {
        next = JSON.parse(text)
      } catch (e) {
        console.warn("agent-hopper: ignoring unreadable usage record", root.recordPath)
        next = null
      }
    }
    root.recordKey = next ? key : ""
    root.record = next && typeof next === "object" ? next : null
    Qt.callLater(root.evaluate)
  }

  // ------------------------------------------------------------- clock

  Timer {
    interval: 15000
    repeat: true
    running: root.ticking
    triggeredOnStart: true
    onTriggered: {
      root.now = Date.now()
      // The collectors replace the record with an atomic mv; reread it in
      // case the file watch lost track of the new inode.
      recordFile.reload()
      root.evaluate()
    }
  }

  // ----------------------------------------------------------- refresh

  Timer {
    interval: Math.max(1, root.nearLimit ? Math.min(2, root.settings.refreshMinutes) : root.settings.refreshMinutes) * 60000
    repeat: true
    running: root.settings.refreshMinutes > 0
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  function refresh() {
    if (refreshProcess.running) return
    refreshProcess.command = ["omarchy-agent-usage-update", "--limits-only", root.provider]
    refreshProcess.running = true
  }

  Process {
    id: refreshProcess
    running: false
    onExited: recordFile.reload()
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        const message = String(text || "").trim()
        if (message !== "") console.warn("agent-hopper: usage update:", message.slice(0, 400))
      }
    }
  }

  // --------------------------------------------------------- switching

  function evaluate() {
    const id = root.activeId
    if (id !== "" && id !== root.lastSeenActiveId) {
      // A change this instance didn't make came from the Agents panel or
      // `omarchy agent account use`: keep that choice while it has room.
      if (root.lastSeenActiveId !== "" && id !== root.pendingTarget) root.holdId = id
      root.lastSeenActiveId = id
    }

    if (root.pendingTarget !== "") {
      if (id === root.pendingTarget) {
        root.pendingTarget = ""
      } else if (Date.now() - root.pendingSince < root.pendingTimeoutMs) {
        return
      } else {
        console.warn("agent-hopper: switch to", root.pendingTarget, "never showed up in the usage record")
        root.block(root.pendingTarget)
        root.pendingTarget = ""
      }
    }

    if (!root.canSwitch || !root.autoSwitch || !root.multi || switchProcess.running) return
    if (Date.now() - root.lastSwitchAt < root.switchCooldownMs) return

    const choice = Model.chooseTarget(root.accounts, id, root.now, {
      exhaustedAt: root.settings.exhaustedAt,
      holdId: root.holdId,
      blocked: root.blocked
    })
    if (choice.id === "" || choice.id === id) return
    // Running out ends a hand-picked hold; the rule takes over from here.
    root.holdId = ""
    root.switchTo(choice.id, choice.reason)
  }

  // A switch the person asked for from the popup. It holds until that
  // account runs out.
  function pick(id) {
    if (!Model.validId(id)) return
    root.holdId = id
    if (id === root.activeId) return
    root.switchTo(id, "manual")
  }

  function resumeAuto() {
    root.holdId = ""
    Qt.callLater(root.evaluate)
  }

  function block(id) {
    const next = ({})
    for (const key in root.blocked) next[key] = root.blocked[key]
    next[id] = Date.now() + root.retryAfterFailureMs
    root.blocked = next
  }

  function switchTo(id, reason) {
    if (!Model.validId(id) || switchProcess.running) return false
    const now = Date.now()
    root.pendingTarget = id
    root.pendingSince = now
    root.lastSwitchAt = now
    root.lastSwitch = { at: now, from: root.activeId, to: id, reason: String(reason || ""), ok: true }
    console.info("agent-hopper: switching", root.provider, "from", root.activeId || "?", "to", id, "(" + reason + ")")
    // argv, never a shell string: the id is validated, and stays literal.
    switchProcess.command = ["omarchy-agent-account-use", root.provider, id]
    switchProcess.running = true
    return true
  }

  Process {
    id: switchProcess
    running: false
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        console.warn("agent-hopper: omarchy-agent-account-use exited with", exitCode)
        const failed = root.lastSwitch
        if (failed) {
          root.lastSwitch = { at: failed.at, from: failed.from, to: failed.to, reason: failed.reason, ok: false }
          root.block(failed.to)
        }
        root.pendingTarget = ""
      }
      recordFile.reload()
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        const message = String(text || "").trim()
        if (message !== "") console.warn("agent-hopper: account use:", message.slice(0, 400))
      }
    }
  }
}
