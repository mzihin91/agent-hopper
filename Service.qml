import QtQuick
import "Model.js" as Model

// The one instance that watches and switches accounts. The shell creates it
// once, before the bar widgets that read it, however many monitors there
// are; every bar's widget reads the same state from here.
Tracker {
  id: root

  // Injected by the shell: the capability-scoped facade for this plugin.
  property var shell: null

  readonly property string pluginId: "io.github.mzihin91.agent-hopper"

  // Widgets hand over the settings the bar gave them; before any widget has,
  // the plugin's own entry in the bar layout stands in.
  property var widgetSettings: null

  canSwitch: true
  settings: Model.settingsFrom(widgetSettings !== null
    ? widgetSettings
    : Model.findEntry(shell ? shell.barConfig : null, pluginId))

  function adoptSettings(next) {
    if (next && typeof next === "object") root.widgetSettings = next
  }
}
