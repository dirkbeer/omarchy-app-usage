import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Background service for io.github.dirkbeer.app-usage.
// Listens to Wayland active-window events, persists per-app last-used times to
// ~/.local/state/omarchy/app-usage.json, collects read-only package metadata,
// and triggers optional weekly unused-app notifications.
Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string statePath: {
    var base = Quickshell.env("XDG_STATE_HOME")
    if (!base) base = home + "/.local/state"
    return base + "/omarchy/app-usage.json"
  }
  property string omarchyPath: Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"
  readonly property string metaScriptPath: String(Qt.resolvedUrl("scripts/app-meta.py")).replace(/^file:\/\//, "")

  property var usageState: Model.emptyState(Date.now())
  property var appMeta: ({})
  property var hiddenSet: ({})
  property string lastFocusedId: ""
  property int revision: 0
  property bool stateLoaded: false
  property bool dirty: false

  // Synced from Panel.qml bar-widget settings.
  property int unusedDays: 30
  property bool notifyWeekly: true
  property bool userOnly: false

  property string _metaBuffer: ""

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  FileView {
    id: stateFile
    path: root.statePath
    blockLoading: true
    atomicWrites: true
    printErrors: false
  }

  FileView {
    id: stockHidesFile
    path: root.omarchyPath + "/default/omarchy/launcher.hides"
    blockLoading: true
    printErrors: false
  }

  FileView {
    id: userHidesFile
    path: root.home + "/.config/omarchy/launcher.hides"
    blockLoading: true
    printErrors: false
  }

  Process {
    id: metaProcess
    running: false
    command: ["python3", root.metaScriptPath]
    stdout: SplitParser {
      onRead: function(line) {
        if (!root) return
        root._metaBuffer += line + "\n"
      }
    }
    onExited: function(code) {
      if (!root) return
      var payload = root._metaBuffer
      root._metaBuffer = ""
      if (code === 0 && payload.trim().length > 0) {
        root.appMeta = Model.parseMetaJson(payload, Date.now())
        root.revision++
      }
    }
  }

  Timer {
    id: saveTimer
    interval: 4000
    repeat: false
    onTriggered: root.flushState()
  }

  Timer {
    id: metaDebounce
    interval: 2000
    repeat: false
    onTriggered: root.refreshMeta()
  }

  Timer {
    id: notifyStartupTimer
    interval: 60000
    repeat: false
    onTriggered: root.maybeNotifyWeekly()
  }

  Timer {
    id: notifyPeriodicTimer
    interval: 21600000 // 6 hours
    repeat: true
    running: true
    onTriggered: root.maybeNotifyWeekly()
  }

  Connections {
    target: ToplevelManager
    function onActiveToplevelChanged() {
      root.recordToplevel(ToplevelManager.activeToplevel)
    }
  }

  Connections {
    target: ToplevelManager.activeToplevel
    ignoreUnknownSignals: true
    function onAppIdChanged() {
      root.recordToplevel(ToplevelManager.activeToplevel)
    }
  }

  Connections {
    target: ToplevelManager.toplevels
    ignoreUnknownSignals: true
    function onValuesChanged() {
      root.recordOpenToplevels()
    }
  }

  Connections {
    target: DesktopEntries.applications
    ignoreUnknownSignals: true
    function onValuesChanged() {
      root.syncInstalled()
      metaDebounce.restart()
    }
  }

  function loadHiddenIds() {
    var combined = String(stockHidesFile.text() || "") + "\n" + String(userHidesFile.text() || "")
    hiddenSet = Model.parseHiddenIds(combined)
  }

  function desktopDescriptors() {
    var raw = []
    try {
      raw = DesktopEntries.applications.values || []
    } catch (e) {
      raw = []
    }
    var list = []
    for (var i = 0; i < raw.length; i++) {
      var e = raw[i]
      if (!e || !e.id) continue
      list.push({
        id: String(e.id || ""),
        name: String(e.name || e.id || ""),
        icon: String(e.icon || ""),
        execString: String(e.execString || ""),
        command: e.command || [],
        runInTerminal: e.runInTerminal === true,
        startupClass: String(e.startupClass || ""),
        noDisplay: e.noDisplay === true
      })
    }
    return list
  }

  function resolveAppId(appId) {
    var raw = String(appId || "").trim()
    if (!raw) return ""
    var entry = null
    try {
      entry = DesktopEntries.heuristicLookup(raw)
    } catch (e) {
      entry = null
    }
    if (entry && entry.id) return Model.normalizeId(entry.id)

    var list = desktopDescriptors()
    var id = Model.claimingEntryId(raw, list)
      || Model.webAppEntryId(raw, list)
      || Model.fallbackEntryId(raw, list)
    return id
  }

  function scheduleSave() {
    dirty = true
    saveTimer.restart()
  }

  function flushState() {
    if (!stateLoaded) return
    dirty = false
    saveTimer.stop()
    stateFile.setText(Model.serializeState(usageState))
  }

  function recordToplevel(toplevel) {
    if (!stateLoaded || !toplevel || !toplevel.appId) return
    var desktopId = resolveAppId(toplevel.appId)
    if (!desktopId) return
    var res = Model.recordFocus(usageState, desktopId, Date.now(), lastFocusedId)
    lastFocusedId = desktopId
    if (res.changed) {
      usageState = res.state
      revision++
      scheduleSave()
    }
  }

  function recordOpenToplevels() {
    if (!stateLoaded) return
    var list = []
    try {
      list = ToplevelManager.toplevels.values || []
    } catch (e) {
      list = []
    }
    var now = Date.now()
    var anyChanged = false
    var nextState = usageState
    for (var i = 0; i < list.length; i++) {
      var t = list[i]
      if (!t || !t.appId) continue
      var id = resolveAppId(t.appId)
      if (!id) continue
      var prev = nextState.apps && nextState.apps[id] && nextState.apps[id].lastUsed > 0 ? id : ""
      var res = Model.recordFocus(nextState, id, now, prev)
      if (res.changed) {
        nextState = res.state
        anyChanged = true
      }
    }
    if (anyChanged) {
      usageState = nextState
      revision++
      scheduleSave()
    }
  }

  function syncInstalled() {
    var list = desktopDescriptors()
    var ids = []
    for (var i = 0; i < list.length; i++) ids.push(list[i].id)
    var res = Model.syncInstalledApps(usageState, ids, Date.now())
    if (res.changed) {
      usageState = res.state
      revision++
      scheduleSave()
    } else {
      revision++
    }
  }

  function refreshMeta() {
    if (metaProcess.running) return
    _metaBuffer = ""
    metaProcess.running = true
  }

  function applySettings(days, notify, onlyUser) {
    var clamped = Math.max(1, Math.min(365, Math.floor(Number(days) || 30)))
    var flag = notify !== false
    var userFlag = onlyUser === true
    if (unusedDays === clamped && notifyWeekly === flag && userOnly === userFlag) return
    unusedDays = clamped
    notifyWeekly = flag
    userOnly = userFlag
    revision++
  }

  function buildViewModel(filter, query, thresholdDays, nowMs, onlyUser, sortBy, sortDir) {
    var _dep = revision
    var entries = desktopDescriptors()
    return Model.buildModel(entries, usageState, appMeta, {
      nowMs: nowMs || Date.now(),
      thresholdDays: thresholdDays || unusedDays,
      filter: filter || "unused",
      query: query || "",
      hiddenSet: hiddenSet,
      userOnly: onlyUser === undefined ? userOnly : (onlyUser === true),
      sortBy: sortBy || "lastUsed",
      sortDir: sortDir || "asc"
    })
  }

  function toggleIgnore(desktopId) {
    var res = Model.toggleIgnored(usageState, desktopId)
    if (!res.changed) return
    usageState = res.state
    revision++
    flushState()
  }

  function launchApp(desktopId) {
    var id = Model.normalizeId(desktopId)
    if (!Model.isSafeDesktopId(id)) return
    var entry = null
    try {
      entry = DesktopEntries.byId(id)
    } catch (e) {
      entry = null
    }
    if (entry && entry.runInTerminal && entry.command && entry.command.length > 0) {
      Util.execArgv(["omarchy-launch-tui"].concat(entry.command))
    } else {
      Util.execArgv(["uwsm-app", "--", "gtk-launch", "--", id + ".desktop"])
    }
    var res = Model.recordFocus(usageState, id, Date.now(), lastFocusedId)
    lastFocusedId = id
    if (res.changed) {
      usageState = res.state
      revision++
      scheduleSave()
    }
  }

  function resolveIcon(iconName) {
    var name = String(iconName || "").trim()
    if (name.indexOf("file://") === 0) return name
    if (name.charAt(0) === "/") return Util.fileUrl(name)
    if (name.length > 0) {
      var found = Quickshell.iconPath(name, true)
      if (found) return found
    }
    return Quickshell.iconPath("application-x-executable", true) || ""
  }

  function maybeNotifyWeekly() {
    if (!stateLoaded || !notifyWeekly) return
    var now = Date.now()
    var vm = buildViewModel("unused", "", unusedDays, now, userOnly)
    var count = vm.counts.unused
    if (!Model.shouldSendWeeklyNotification(usageState, count, notifyWeekly, now)) return

    var title = Model.sanitizePlainText(strings.t("notify.title"))
    var body = Model.sanitizePlainText(
      strings.tn("notify.body", count)
        .arg(Commons.I18n.formatNumber(count))
        .arg(Commons.I18n.formatNumber(unusedDays))
    )
    Util.execArgv(["omarchy-notification-send", title, body])
    usageState = Model.markNotified(usageState, now)
    flushState()
  }

  Component.onCompleted: {
    loadHiddenIds()
    var existingRaw = String(stateFile.text() || "")
    var hadFile = existingRaw.trim().length > 0
    usageState = Model.parseState(existingRaw, Date.now())
    stateLoaded = true
    syncInstalled()
    recordOpenToplevels()
    recordToplevel(ToplevelManager.activeToplevel)
    if (!hadFile || dirty) flushState()
    refreshMeta()
    notifyStartupTimer.start()
  }

  Component.onDestruction: {
    if (dirty) flushState()
  }
}
