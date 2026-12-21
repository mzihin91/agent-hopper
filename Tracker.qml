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
  // The last fault reported for the record, so a bad record warns only once.
  property string recordProblem: ""
  // A read was asked for while one ran; read once more when it ends.
  property bool rereadRecord: false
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
  // A real record is a few KB, even with several accounts; this is ample.
  readonly property int maxRecordBytes: 256 * 1024
  readonly property int readDeadlineMs: 3000

  onRecordPathChanged: {
    root.record = null
    root.recordKey = ""
    root.recordProblem = ""
    root.lastSeenActiveId = ""
    root.holdId = ""
    Qt.callLater(root.readRecord)
  }
  Component.onCompleted: root.readRecord()
  // Turning switching on weighs it after a fresh read, not on the copy held.
  onAutoSwitchChanged: if (autoSwitch) Qt.callLater(root.readRecord)
  // Once the saved setting catches up with an override, the setting rules.
  onSettingsChanged: {
    if (autoOverride !== -1 && settings.autoSwitch === (autoOverride === 1)) autoOverride = -1
  }

  // ------------------------------------------------------------ record

  // Only watches. A FileView reads a file by allocating all of it at once,
  // so this one never reads: with preload off, reload() just rearms the
  // watch. The record itself is read by recordRead, which stops at the cap.
  FileView {
    id: recordWatch
    path: root.recordPath
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: root.readRecord()
  }

  function readRecord() {
    if (recordRead.running) {
      root.rereadRecord = true
      return
    }
    root.rereadRecord = false
    recordRead.readPath = root.recordPath
    recordRead.timedOut = false
    // Reads only a regular file, and stops one byte past the cap: no more
    // of the record ever reaches the shell (see Model.readCommand).
    recordRead.command = Model.readCommand(root.recordPath, root.maxRecordBytes)
    recordRead.running = true
    readDeadline.restart()
  }

  Process {
    id: recordRead
    property string readPath: ""
    property bool timedOut: false
    running: false
    stdout: StdioCollector {
      id: recordOut
      waitForEnd: true
    }
    // The output is complete by now: Quickshell ends the streams first.
    // A read that ran past its deadline was already dealt with.
    onExited: function(exitCode, exitStatus) {
      readDeadline.stop()
      const current = recordRead.readPath === root.recordPath
      if (current && !recordRead.timedOut)
        root.finishRead(exitStatus === 0 ? exitCode : -1, recordOut.text, recordOut.data.byteLength)
      if (root.rereadRecord || !current) root.readRecord()
    }
  }

  // A read takes milliseconds. One still running at the deadline has stalled
  // (a FIFO swapped in after the regular-file check, a hung filesystem):
  // drop the record at once, so nothing acts on it, and kill the read.
  Timer {
    id: readDeadline
    interval: root.readDeadlineMs
    onTriggered: {
      if (!recordRead.running) return
      recordRead.timedOut = true
      root.dropRecord("stalled")
      recordRead.signal(9)
    }
  }

  // Every read that ends on its own lands here. Only a read that succeeded,
  // of the current record, goes on to automatic switching.
  function finishRead(exitCode, content, bytes) {
    const failure = Model.readFailure(exitCode)
    if (failure !== "") {
      root.dropRecord(failure)
      return
    }
    const read = Model.readRecord(content, bytes, root.maxRecordBytes, root.recordKey)
    root.report(read.problem)
    if (read.changed) {
      root.recordKey = read.key
      root.record = read.record
    }
    if (root.record === null) return
    root.now = Date.now()
    root.evaluate()
  }

  // A record that can't be read leaves nothing behind: no accounts, so no
  // switching until a read succeeds again.
  function dropRecord(problem) {
    root.report(problem === "missing" ? "" : problem)
    root.recordKey = ""
    root.record = null
  }

  // Warns once per kind of fault, not on every read.
  function report(problem) {
    if (problem === root.recordProblem) return
    root.recordProblem = problem
    const why = {
      oversized: "larger than " + root.maxRecordBytes + " bytes",
      unreadable: "not valid JSON",
      notfile: "not a regular file",
      stalled: "read stalled past " + root.readDeadlineMs + " ms",
      failed: "read failed"
    }
    if (problem !== "") console.warn("agent-hopper: ignoring usage record (" + (why[problem] || problem) + "):", root.recordPath)
  }

  // ------------------------------------------------------------- clock

  Timer {
    interval: 15000
    repeat: true
    running: root.ticking
    triggeredOnStart: true
    onTriggered: {
      root.now = Date.now()
      // The collectors replace the record with an atomic mv; rearm the watch
      // and reread in case it lost track of the new inode. Switching is
      // weighed once that read succeeds, never on the copy held now.
      recordWatch.reload()
      root.readRecord()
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
    onExited: root.readRecord()
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        const message = String(text || "").trim()
        if (message !== "") console.warn("agent-hopper: usage update:", message.slice(0, 400))
      }
    }
  }

  // --------------------------------------------------------- switching

  // Called only by finishRead, right after a successful read of the record.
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
    Qt.callLater(root.readRecord)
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
      root.readRecord()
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
