const test = require("node:test")
const assert = require("node:assert/strict")
const Model = require("../Model.js")

const NOW = Date.UTC(2026, 11, 6, 12, 0, 0) // 2026-12-06T12:00:00Z
const DAY = Model.DAY_MS

test("normalizeId strips .desktop, control characters, and caps length", () => {
  assert.equal(Model.normalizeId("firefox.desktop"), "firefox")
  assert.equal(Model.normalizeId("  gimp\n.desktop "), "gimp")
  assert.equal(Model.normalizeId("a".repeat(300)).length, 180)
  assert.equal(Model.isSafeDesktopId("../evil"), false)
  assert.equal(Model.isSafeDesktopId("-flag"), false)
  assert.equal(Model.isSafeDesktopId("org.gnome.Papers"), true)
})

test("sanitizePlainText neutralizes markup-shaped inputs for tooltip/notification sinks", () => {
  const malicious = '<img src="https://example.invalid/tracker"> <b>App</b> & "test"\nline2'
  const safe = Model.sanitizePlainText(malicious)
  assert.equal(safe.includes("<"), false)
  assert.equal(safe.includes(">"), false)
  assert.equal(safe.includes("&lt;img"), true)
  assert.equal(safe.includes("&amp;"), true)
  assert.equal(safe.includes("\n"), false)
})

test("parseState validates malformed JSON, future timestamps, and unsafe IDs", () => {
  assert.equal(Model.parseState("{not json", NOW).startedAt, NOW)
  const raw = JSON.stringify({
    version: 1,
    startedAt: NOW - 40 * DAY,
    lastNotifiedAt: NOW - 8 * DAY,
    ignoredIds: ["keep.desktop", "keep", ""],
    apps: {
      "firefox.desktop": { lastUsed: NOW - 2 * DAY, firstSeen: NOW - 40 * DAY, launches: 5 },
      "../escape": { lastUsed: NOW, firstSeen: NOW, launches: 1 },
      "bad-time": { lastUsed: 99999999999999999, firstSeen: 123, launches: -5 }
    }
  })
  const state = Model.parseState(raw, NOW)
  assert.deepEqual(state.ignoredIds, ["keep"])
  assert.equal(state.apps.firefox.launches, 5)
  assert.equal(state.apps["../escape"], undefined)
  assert.equal(state.apps["bad-time"].lastUsed, 0)
  assert.equal(state.apps["bad-time"].launches, 0)
})

test("claimingEntryId, webAppEntryId, and fallbackEntryId match TUIs, web apps, and regular apps", () => {
  const entries = [
    { id: "omarchy-btop", execString: "xdg-terminal-exec --app-id=org.omarchy.btop -e btop", command: ["btop"], runInTerminal: true },
    { id: "YouTube", startupClass: "chrome-youtube.com__-Default", command: ["omarchy-launch-webapp"] },
    { id: "org.gimp.GIMP", startupClass: "gimp-3.0", command: ["/usr/bin/gimp"] }
  ]
  assert.equal(Model.claimingEntryId("org.omarchy.btop", entries), "omarchy-btop")
  assert.equal(Model.webAppEntryId("chrome-youtube.com__watch-Default", entries), "YouTube")
  assert.equal(Model.fallbackEntryId("gimp-3.0", entries), "org.gimp.GIMP")
  assert.equal(Model.fallbackEntryId("gimp", entries), "org.gimp.GIMP")
})

test("recordFocus increments launches on app switch and debounces repeat focus", () => {
  let state = Model.emptyState(NOW - 5 * DAY)
  let r1 = Model.recordFocus(state, "firefox", NOW - 60000, "")
  assert.equal(r1.changed, true)
  assert.equal(r1.state.apps.firefox.launches, 1)

  // Same app focused again within 30s does not churn disk
  let r2 = Model.recordFocus(r1.state, "firefox", NOW - 50000, "firefox")
  assert.equal(r2.changed, false)

  // Switching to another app and back increments launches
  let r3 = Model.recordFocus(r2.state, "gimp", NOW - 40000, "firefox")
  let r4 = Model.recordFocus(r3.state, "firefox", NOW, "gimp")
  assert.equal(r4.state.apps.firefox.launches, 2)
  assert.equal(r4.state.apps.firefox.lastUsed, NOW)
})

test("buildModel classifies unused vs never-used apps accurately and sorts oldest first", () => {
  const startedAt = NOW - 45 * DAY
  const state = {
    version: 1,
    startedAt: startedAt,
    lastNotifiedAt: 0,
    ignoredIds: ["kept-app"],
    apps: {
      "old-used": { lastUsed: NOW - 35 * DAY, firstSeen: startedAt, launches: 2 },
      "recent-used": { lastUsed: NOW - 2 * DAY, firstSeen: startedAt, launches: 10 },
      "never-old": { lastUsed: 0, firstSeen: startedAt, launches: 0 },
      "never-fresh": { lastUsed: 0, firstSeen: NOW - 3 * DAY, launches: 0 },
      "kept-app": { lastUsed: NOW - 40 * DAY, firstSeen: startedAt, launches: 1 }
    }
  }
  const entries = [
    { id: "old-used", name: "Old Used" },
    { id: "recent-used", name: "Recent Used" },
    { id: "never-old", name: "Never Old" },
    { id: "never-fresh", name: "Never Fresh" },
    { id: "kept-app", name: "Kept App" },
    { id: "hidden-app", name: "Hidden App" }
  ]
  const meta = {
    "never-old": { installedAt: NOW - 120 * DAY, sizeBytes: 50 * 1048576, pkg: "never-old", source: "pacman" },
    "never-fresh": { installedAt: NOW - 3 * DAY, sizeBytes: 10 * 1048576, pkg: "never-fresh", source: "pacman" }
  }

  const unused = Model.buildModel(entries, state, meta, {
    nowMs: NOW,
    thresholdDays: 30,
    filter: "unused",
    hiddenSet: { "hidden-app": true }
  })

  // never-old (tracked 45d, never used) + old-used (last used 35d ago).
  // never-fresh was only installed/seen 3 days ago, so NOT unused yet!
  // kept-app is ignored. hidden-app is in launcher.hides.
  assert.deepEqual(unused.rows.map(r => r.id), ["never-old", "old-used"])
  assert.equal(unused.counts.unused, 2)
  assert.equal(unused.counts.never, 2)
  assert.equal(unused.counts.all, 4)
  assert.equal(unused.counts.ignored, 1)

  const never = Model.buildModel(entries, state, meta, {
    nowMs: NOW,
    thresholdDays: 30,
    filter: "never",
    hiddenSet: { "hidden-app": true }
  })
  assert.deepEqual(never.rows.map(r => r.id), ["never-old", "never-fresh"])

  const searched = Model.buildModel(entries, state, meta, {
    nowMs: NOW,
    thresholdDays: 30,
    filter: "all",
    query: "recent",
    hiddenSet: { "hidden-app": true }
  })
  assert.deepEqual(searched.rows.map(r => r.id), ["recent-used"])
})

test("buildModel filters to user-installed apps only when userOnly is enabled", () => {
  const startedAt = NOW - 45 * DAY
  const state = {
    version: 1,
    startedAt: startedAt,
    lastNotifiedAt: 0,
    ignoredIds: [],
    apps: {
      "stock-app": { lastUsed: 0, firstSeen: startedAt, launches: 0 },
      "user-app": { lastUsed: 0, firstSeen: startedAt, launches: 0 },
      "user-recent": { lastUsed: NOW - DAY, firstSeen: startedAt, launches: 3 }
    }
  }
  const entries = [
    { id: "stock-app", name: "Stock App" },
    { id: "user-app", name: "User App" },
    { id: "user-recent", name: "User Recent" }
  ]
  const meta = Model.parseMetaJson(JSON.stringify({
    "stock-app": { pkg: "folio", installedAt: NOW - 100 * DAY, sizeBytes: 1000, source: "pacman", userInstalled: false },
    "user-app": { pkg: "gimp", installedAt: NOW - 80 * DAY, sizeBytes: 2000, source: "pacman", userInstalled: true },
    "user-recent": { pkg: "firefox", installedAt: NOW - 60 * DAY, sizeBytes: 3000, source: "pacman", userInstalled: true }
  }), NOW)

  const allScope = Model.buildModel(entries, state, meta, {
    nowMs: NOW,
    thresholdDays: 30,
    filter: "all",
    userOnly: false
  })
  assert.equal(allScope.counts.all, 3)
  assert.equal(allScope.counts.unused, 2)

  const userScope = Model.buildModel(entries, state, meta, {
    nowMs: NOW,
    thresholdDays: 30,
    filter: "all",
    userOnly: true
  })
  assert.deepEqual(userScope.rows.map(r => r.id), ["user-app", "user-recent"])
  assert.equal(userScope.counts.all, 2)
  assert.equal(userScope.counts.unused, 1)
  assert.equal(userScope.counts.never, 1)
})

test("buildModel sorts by name and by lastUsed in both ascending and descending order", () => {
  const startedAt = NOW - 45 * DAY
  const state = {
    version: 1,
    startedAt: startedAt,
    lastNotifiedAt: 0,
    ignoredIds: [],
    apps: {
      "zebra": { lastUsed: NOW - 1 * DAY, firstSeen: startedAt, launches: 5 },
      "alpha": { lastUsed: NOW - 10 * DAY, firstSeen: startedAt, launches: 2 },
      "middle": { lastUsed: 0, firstSeen: startedAt, launches: 0 }
    }
  }
  const entries = [
    { id: "zebra", name: "Zebra" },
    { id: "alpha", name: "Alpha" },
    { id: "middle", name: "Middle" }
  ]

  const nameAsc = Model.buildModel(entries, state, {}, { nowMs: NOW, filter: "all", sortBy: "name", sortDir: "asc" })
  assert.deepEqual(nameAsc.rows.map(r => r.id), ["alpha", "middle", "zebra"])

  const nameDesc = Model.buildModel(entries, state, {}, { nowMs: NOW, filter: "all", sortBy: "name", sortDir: "desc" })
  assert.deepEqual(nameDesc.rows.map(r => r.id), ["zebra", "middle", "alpha"])

  const usedAsc = Model.buildModel(entries, state, {}, { nowMs: NOW, filter: "all", sortBy: "lastUsed", sortDir: "asc" })
  assert.deepEqual(usedAsc.rows.map(r => r.id), ["middle", "alpha", "zebra"])

  const usedDesc = Model.buildModel(entries, state, {}, { nowMs: NOW, filter: "all", sortBy: "lastUsed", sortDir: "desc" })
  assert.deepEqual(usedDesc.rows.map(r => r.id), ["zebra", "alpha", "middle"])
})

test("shouldSendWeeklyNotification respects toggle, count, and 7-day cooldown", () => {
  const fresh = Model.emptyState(NOW - 40 * DAY)
  assert.equal(Model.shouldSendWeeklyNotification(fresh, 0, true, NOW), false)
  assert.equal(Model.shouldSendWeeklyNotification(fresh, 3, false, NOW), false)
  assert.equal(Model.shouldSendWeeklyNotification(fresh, 3, true, NOW), true)

  const notifiedYesterday = Model.markNotified(fresh, NOW - DAY)
  assert.equal(Model.shouldSendWeeklyNotification(notifiedYesterday, 3, true, NOW), false)

  const notifiedLastWeek = Model.markNotified(fresh, NOW - 7 * DAY)
  assert.equal(Model.shouldSendWeeklyNotification(notifiedLastWeek, 3, true, NOW), true)
})
