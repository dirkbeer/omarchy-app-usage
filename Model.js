// Pure data and logic for the io.github.dirkbeer.app-usage Omarchy shell plugin.
// Kept free of QML/Qt dependencies so Node unit tests exercise every path.

var STATE_VERSION = 1
var DAY_MS = 86400000
var WEEK_MS = 7 * DAY_MS
var MAX_APPS = 2000
var MAX_TEXT_LEN = 240
var MAX_ID_LEN = 180
var MIN_EPOCH_MS = 946684800000 // 2000-01-01T00:00:00Z
var MAX_FUTURE_SKEW_MS = 86400000 * 365 * 20

function clampInt(value, minVal, maxVal, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  n = Math.floor(n)
  if (n < minVal) return minVal
  if (n > maxVal) return maxVal
  return n
}

function clampEpoch(value, nowMs) {
  var n = Number(value)
  if (!isFinite(n) || n <= 0) return 0
  n = Math.floor(n)
  var upper = (nowMs || Date.now()) + MAX_FUTURE_SKEW_MS
  if (n < MIN_EPOCH_MS || n > upper) return 0
  return n
}

function normalizeId(value) {
  var raw = String(value || "").trim()
  if (raw.slice(-8) === ".desktop") raw = raw.slice(0, -8)
  raw = raw.replace(/[\x00-\x1f\x7f]/g, "")
  if (raw.length > MAX_ID_LEN) raw = raw.slice(0, MAX_ID_LEN)
  return raw
}

function isSafeDesktopId(value) {
  var id = normalizeId(value)
  if (!id || id === "." || id === "..") return false
  if (id.indexOf("/") !== -1 || id.indexOf("\\") !== -1) return false
  if (id.charAt(0) === "-") return false
  return true
}

// Neutralizes markup-shaped text before passing dynamic strings into shared
// Omarchy components (such as tooltips or notifications) whose internal Text
// element format the plugin cannot force to Text.PlainText.
function sanitizePlainText(value, maxLen) {
  var limit = maxLen > 0 ? maxLen : MAX_TEXT_LEN
  var text = String(value === undefined || value === null ? "" : value)
  text = text.replace(/[\x00-\x1f\x7f]/g, " ")
  text = text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  text = text.replace(/\s+/g, " ").trim()
  if (text.length > limit) text = text.slice(0, limit - 1) + "…"
  return text
}

// Plain single-line text for QML elements that already set Text.PlainText.
function cleanDisplayText(value, maxLen) {
  var limit = maxLen > 0 ? maxLen : MAX_TEXT_LEN
  var text = String(value === undefined || value === null ? "" : value)
  text = text.replace(/[\x00-\x1f\x7f]/g, " ").replace(/\s+/g, " ").trim()
  if (text.length > limit) text = text.slice(0, limit - 1) + "…"
  return text
}

function parseHiddenIds(text) {
  var out = {}
  var lines = String(text || "").split(/\r?\n/)
  for (var i = 0; i < lines.length && i < MAX_APPS; i++) {
    var line = lines[i].trim()
    if (!line || line.charAt(0) === "#") continue
    var id = normalizeId(line)
    if (id) out[id] = true
  }
  return out
}

function emptyState(nowMs) {
  var now = clampEpoch(nowMs, nowMs) || Date.now()
  return {
    version: STATE_VERSION,
    startedAt: now,
    lastNotifiedAt: 0,
    ignoredIds: [],
    apps: {}
  }
}

function parseState(rawText, nowMs) {
  var now = clampEpoch(nowMs, nowMs) || Date.now()
  var base = emptyState(now)
  var raw = String(rawText || "").trim()
  if (!raw) return base

  var parsed
  try {
    parsed = JSON.parse(raw)
  } catch (e) {
    return base
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return base

  var startedAt = clampEpoch(parsed.startedAt, now)
  base.startedAt = startedAt || now
  base.lastNotifiedAt = clampEpoch(parsed.lastNotifiedAt, now)

  if (Array.isArray(parsed.ignoredIds)) {
    var seenIgnored = {}
    for (var i = 0; i < parsed.ignoredIds.length && base.ignoredIds.length < MAX_APPS; i++) {
      var igId = normalizeId(parsed.ignoredIds[i])
      if (igId && !seenIgnored[igId]) {
        seenIgnored[igId] = true
        base.ignoredIds.push(igId)
      }
    }
  }

  if (parsed.apps && typeof parsed.apps === "object" && !Array.isArray(parsed.apps)) {
    var keys = Object.keys(parsed.apps)
    var count = 0
    for (var j = 0; j < keys.length && count < MAX_APPS; j++) {
      var id = normalizeId(keys[j])
      if (!id || !isSafeDesktopId(id)) continue
      var item = parsed.apps[keys[j]]
      if (!item || typeof item !== "object" || Array.isArray(item)) continue
      var lastUsed = clampEpoch(item.lastUsed, now)
      var firstSeen = clampEpoch(item.firstSeen, now) || base.startedAt
      var launches = clampInt(item.launches, 0, 10000000, 0)
      base.apps[id] = {
        lastUsed: lastUsed,
        firstSeen: firstSeen,
        launches: launches
      }
      count++
    }
  }

  return base
}

function serializeState(state) {
  return JSON.stringify({
    version: STATE_VERSION,
    startedAt: state.startedAt || Date.now(),
    lastNotifiedAt: state.lastNotifiedAt || 0,
    ignoredIds: Array.isArray(state.ignoredIds) ? state.ignoredIds.slice(0, MAX_APPS) : [],
    apps: state.apps || {}
  }, null, 2) + "\n"
}

function cloneState(state) {
  var appsCopy = {}
  var src = (state && state.apps) || {}
  var keys = Object.keys(src)
  for (var i = 0; i < keys.length; i++) {
    var rec = src[keys[i]]
    appsCopy[keys[i]] = {
      lastUsed: rec.lastUsed || 0,
      firstSeen: rec.firstSeen || 0,
      launches: rec.launches || 0
    }
  }
  return {
    version: STATE_VERSION,
    startedAt: state ? state.startedAt : Date.now(),
    lastNotifiedAt: state ? state.lastNotifiedAt : 0,
    ignoredIds: state && Array.isArray(state.ignoredIds) ? state.ignoredIds.slice() : [],
    apps: appsCopy
  }
}

// Matches a Wayland appId to an Omarchy TUI desktop entry.
function claimingEntryId(appId, entries) {
  var id = String(appId || "").trim()
  if (!id) return ""
  var list = entries || []
  var flag = "--app-id=" + id
  for (var i = 0; i < list.length; i++) {
    var words = String(list[i].execString || "").split(/\s+/)
    if (words.indexOf(flag) >= 0) return normalizeId(list[i].id)
  }
  if (id.indexOf("org.omarchy.") !== 0) return ""
  var command = id.slice("org.omarchy.".length)
  for (var j = 0; j < list.length; j++) {
    var program = String((list[j].command || [])[0] || "")
    var base = program.slice(program.lastIndexOf("/") + 1)
    if (list[j].runInTerminal && base === command) return normalizeId(list[j].id)
  }
  return ""
}

// Matches Chrome/Chromium web-app windows ("chrome-<host>__...") to their entry.
function webAppEntryId(appId, entries) {
  var id = String(appId || "").trim()
  var end = id.indexOf("__")
  if (id.indexOf("chrome-") !== 0 || end <= "chrome-".length) return ""
  var host = id.slice(0, end + 2)
  var list = entries || []
  for (var i = 0; i < list.length; i++) {
    if (String(list[i].startupClass || "").indexOf(host) === 0) return normalizeId(list[i].id)
  }
  return ""
}

// Fallback lookup when Quickshell's DesktopEntries.heuristicLookup misses.
function fallbackEntryId(appId, entries) {
  var raw = String(appId || "").trim()
  if (!raw) return ""
  var needle = raw.toLowerCase()
  var list = entries || []
  for (var i = 0; i < list.length; i++) {
    var e = list[i]
    var eid = normalizeId(e.id)
    if (!eid) continue
    if (eid.toLowerCase() === needle) return eid
    if (String(e.startupClass || "").toLowerCase() === needle) return eid
  }
  for (var j = 0; j < list.length; j++) {
    var e2 = list[j]
    var eid2 = normalizeId(e2.id)
    if (!eid2) continue
    var prog = String((e2.command || [])[0] || "")
    var base = prog.slice(prog.lastIndexOf("/") + 1).toLowerCase()
    if (base && base === needle) return eid2
  }
  return ""
}

function syncInstalledApps(state, desktopIds, nowMs) {
  var now = clampEpoch(nowMs, nowMs) || Date.now()
  var next = cloneState(state)
  var changed = false
  var list = desktopIds || []
  for (var i = 0; i < list.length && Object.keys(next.apps).length < MAX_APPS; i++) {
    var id = normalizeId(list[i])
    if (!id || !isSafeDesktopId(id)) continue
    if (!next.apps[id]) {
      next.apps[id] = { lastUsed: 0, firstSeen: now, launches: 0 }
      changed = true
    }
  }
  return { state: next, changed: changed }
}

function recordFocus(state, desktopId, nowMs, previousDesktopId) {
  var id = normalizeId(desktopId)
  if (!id || !isSafeDesktopId(id)) return { state: state, changed: false }
  var now = clampEpoch(nowMs, nowMs) || Date.now()
  var prev = normalizeId(previousDesktopId)
  var existing = state && state.apps ? state.apps[id] : null
  // Avoid redundant writes if the same app stays focused within 30 seconds.
  if (existing && prev === id && now - existing.lastUsed < 30000) {
    return { state: state, changed: false }
  }
  var next = cloneState(state)
  var rec = next.apps[id] || { lastUsed: 0, firstSeen: now, launches: 0 }
  var isNewVisit = prev !== id || rec.lastUsed === 0
  rec.lastUsed = now
  if (!rec.firstSeen) rec.firstSeen = now
  if (isNewVisit) rec.launches = clampInt((rec.launches || 0) + 1, 1, 10000000, 1)
  next.apps[id] = rec
  return { state: next, changed: true }
}

function toggleIgnored(state, desktopId) {
  var id = normalizeId(desktopId)
  if (!id || !isSafeDesktopId(id)) return { state: state, changed: false }
  var next = cloneState(state)
  var idx = next.ignoredIds.indexOf(id)
  if (idx >= 0) next.ignoredIds.splice(idx, 1)
  else if (next.ignoredIds.length < MAX_APPS) next.ignoredIds.push(id)
  return { state: next, changed: true }
}

function markNotified(state, nowMs) {
  var now = clampEpoch(nowMs, nowMs) || Date.now()
  var next = cloneState(state)
  next.lastNotifiedAt = now
  return next
}

function parseMetaJson(rawText, nowMs) {
  var out = {}
  var raw = String(rawText || "").trim()
  if (!raw) return out
  var parsed
  try {
    parsed = JSON.parse(raw)
  } catch (e) {
    return out
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return out
  var keys = Object.keys(parsed)
  var count = 0
  var allowedSources = { pacman: true, webapp: true, tui: true, flatpak: true, user: true, system: true }
  for (var i = 0; i < keys.length && count < MAX_APPS; i++) {
    var id = normalizeId(keys[i])
    if (!id || !isSafeDesktopId(id)) continue
    var item = parsed[keys[i]]
    if (!item || typeof item !== "object" || Array.isArray(item)) continue
    var src = String(item.source || "system")
    out[id] = {
      pkg: cleanDisplayText(item.pkg || "", 120),
      installedAt: clampEpoch(item.installedAt, nowMs),
      sizeBytes: clampInt(item.sizeBytes, 0, 1099511627776, 0),
      source: allowedSources[src] ? src : "system",
      userInstalled: item.userInstalled === true
    }
    count++
  }
  return out
}

function classifyApp(entry, record, meta, startedAt, thresholdDays, nowMs, ignoredSet) {
  var id = normalizeId(entry.id)
  var name = cleanDisplayText(entry.name || id, 120)
  var icon = cleanDisplayText(entry.icon || "", 180)
  var lastUsed = record ? (record.lastUsed || 0) : 0
  var launches = record ? (record.launches || 0) : 0
  var firstSeen = record && record.firstSeen ? record.firstSeen : (startedAt || nowMs)
  var installedAt = meta && meta.installedAt ? meta.installedAt : 0
  var sizeBytes = meta && meta.sizeBytes ? meta.sizeBytes : 0
  var pkg = meta && meta.pkg ? meta.pkg : ""
  var source = meta && meta.source ? meta.source : "system"
  var userInstalled = meta ? meta.userInstalled === true : false
  var ignored = !!(ignoredSet && ignoredSet[id])

  var neverUsed = lastUsed <= 0
  var daysSinceUsed = neverUsed ? -1 : Math.max(0, Math.floor((nowMs - lastUsed) / DAY_MS))
  var trackStart = Math.max(startedAt || 0, firstSeen || 0)
  var daysTracked = trackStart > 0 ? Math.max(0, Math.floor((nowMs - trackStart) / DAY_MS)) : 0
  var limit = clampInt(thresholdDays, 1, 365, 30)
  var isUnused = !ignored && (neverUsed ? daysTracked >= limit : daysSinceUsed >= limit)

  return {
    id: id,
    name: name,
    icon: icon,
    pkg: pkg,
    source: source,
    userInstalled: userInstalled,
    sizeBytes: sizeBytes,
    installedAt: installedAt,
    firstSeen: firstSeen,
    lastUsed: lastUsed,
    launches: launches,
    neverUsed: neverUsed,
    daysSinceUsed: daysSinceUsed,
    daysTracked: daysTracked,
    isUnused: isUnused,
    ignored: ignored
  }
}

function buildModel(entries, state, metaMap, options) {
  var opts = options || {}
  var nowMs = opts.nowMs || Date.now()
  var thresholdDays = clampInt(opts.thresholdDays, 1, 365, 30)
  var filter = String(opts.filter || "unused")
  var query = String(opts.query || "").trim().toLowerCase()
  var hiddenSet = opts.hiddenSet || {}
  var userOnly = opts.userOnly === true
  var sortBy = String(opts.sortBy || "lastUsed") === "name" ? "name" : "lastUsed"
  var sortDir = String(opts.sortDir || "asc") === "desc" ? "desc" : "asc"

  var ignoredSet = {}
  var igList = state && Array.isArray(state.ignoredIds) ? state.ignoredIds : []
  for (var i = 0; i < igList.length; i++) ignoredSet[igList[i]] = true

  var appsState = (state && state.apps) || {}
  var startedAt = (state && state.startedAt) || nowMs
  var all = []
  var seen = {}

  for (var j = 0; j < (entries || []).length; j++) {
    var entry = entries[j]
    if (!entry) continue
    var id = normalizeId(entry.id)
    if (!id || !isSafeDesktopId(id) || seen[id] || hiddenSet[id]) continue
    if (entry.noDisplay === true) continue
    seen[id] = true
    var classified = classifyApp(entry, appsState[id], metaMap ? metaMap[id] : null, startedAt, thresholdDays, nowMs, ignoredSet)
    if (userOnly && !classified.userInstalled) continue
    all.push(classified)
  }

  var dir = sortDir === "desc" ? -1 : 1
  all.sort(function(a, b) {
    var nameCmp = a.name.toLowerCase().localeCompare(b.name.toLowerCase())
    if (sortBy === "name") {
      if (nameCmp !== 0) return nameCmp * dir
      return a.id.localeCompare(b.id) * dir
    }
    // sortBy === "lastUsed"
    // asc:  never-used first (oldest install first), then oldest lastUsed first.
    // desc: most recently used first, then never-used last (newest install first).
    if (a.neverUsed !== b.neverUsed) return (a.neverUsed ? -1 : 1) * dir
    if (a.neverUsed && b.neverUsed) {
      var ia = a.installedAt || (dir > 0 ? Number.MAX_SAFE_INTEGER : 0)
      var ib = b.installedAt || (dir > 0 ? Number.MAX_SAFE_INTEGER : 0)
      if (ia !== ib) return (ia - ib) * dir
      return nameCmp
    }
    if (a.lastUsed !== b.lastUsed) return (a.lastUsed - b.lastUsed) * dir
    return nameCmp
  })

  var counts = { unused: 0, never: 0, all: 0, ignored: 0 }
  for (var k = 0; k < all.length; k++) {
    var item = all[k]
    if (item.ignored) {
      counts.ignored++
    } else {
      counts.all++
      if (item.isUnused) counts.unused++
      if (item.neverUsed) counts.never++
    }
  }

  var filtered = []
  for (var m = 0; m < all.length; m++) {
    var row = all[m]
    var matchesTab = false
    if (filter === "ignored") matchesTab = row.ignored
    else if (row.ignored) matchesTab = false
    else if (filter === "unused") matchesTab = row.isUnused
    else if (filter === "never") matchesTab = row.neverUsed
    else matchesTab = true

    if (!matchesTab) continue
    if (query) {
      var hay = (row.name + " " + row.id + " " + row.pkg).toLowerCase()
      if (hay.indexOf(query) === -1) continue
    }
    filtered.push(row)
  }

  return {
    rows: filtered,
    counts: counts,
    daysTracking: Math.max(0, Math.floor((nowMs - startedAt) / DAY_MS))
  }
}

function shouldSendWeeklyNotification(state, unusedCount, notifyWeekly, nowMs) {
  if (!notifyWeekly) return false
  if (!(unusedCount > 0)) return false
  var now = nowMs || Date.now()
  var last = (state && state.lastNotifiedAt) || 0
  return (now - last) >= WEEK_MS
}

function formatSize(bytes, fmtNumber) {
  var b = Number(bytes) || 0
  if (b <= 0) return ""
  var fmt = typeof fmtNumber === "function" ? fmtNumber : function(v, d) { return d > 0 ? v.toFixed(d) : String(Math.round(v)) }
  if (b >= 1073741824) return fmt(b / 1073741824, 1) + " GB"
  if (b >= 1048576) return fmt(b / 1048576, 0) + " MB"
  if (b >= 1024) return fmt(b / 1024, 0) + " KB"
  return fmt(b, 0) + " B"
}

if (typeof module !== "undefined") {
  module.exports = {
    STATE_VERSION: STATE_VERSION,
    DAY_MS: DAY_MS,
    WEEK_MS: WEEK_MS,
    MAX_APPS: MAX_APPS,
    normalizeId: normalizeId,
    isSafeDesktopId: isSafeDesktopId,
    sanitizePlainText: sanitizePlainText,
    cleanDisplayText: cleanDisplayText,
    parseHiddenIds: parseHiddenIds,
    emptyState: emptyState,
    parseState: parseState,
    serializeState: serializeState,
    claimingEntryId: claimingEntryId,
    webAppEntryId: webAppEntryId,
    fallbackEntryId: fallbackEntryId,
    syncInstalledApps: syncInstalledApps,
    recordFocus: recordFocus,
    toggleIgnored: toggleIgnored,
    markNotified: markNotified,
    parseMetaJson: parseMetaJson,
    classifyApp: classifyApp,
    buildModel: buildModel,
    shouldSendWeeklyNotification: shouldSendWeeklyNotification,
    formatSize: formatSize
  }
}
