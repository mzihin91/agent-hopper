.pragma library

// Pure helpers for Agent Hopper. Nothing here touches QML, files or processes:
// Tracker.qml feeds in the usage record and the clock, and tests/model.test.mjs
// runs the same functions under node.
//
// The usage record is the one Omarchy's own collectors write to
// ~/.local/state/omarchy/agents/usage/<provider>.json. With more than one
// account registered it carries
//   accounts: [{ id, label, email, plan, active, stale, usageStatusText, limits }]
// and each limit is { label, percent (0..1), resetsAt (ISO 8601), minutes? }.
// Everything read from it is treated as untrusted: bounded, type-checked and
// stripped of control characters before anything is shown or acted on.

var PROVIDERS = ["claude", "codex", "grok"]
var PROVIDER_NAMES = { claude: "Claude", codex: "Codex", grok: "Grok" }

var DEFAULTS = {
  provider: "claude",
  autoSwitch: false,
  exhaustedAt: 100,
  warnAt: 60,
  criticalAt: 85,
  refreshMinutes: 5
}

var MAX_ACCOUNTS = 16
var MAX_LIMITS = 32
var MAX_TEXT = 80
var ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/
var SECTIONS = ["left", "centerBegin", "center", "centerEnd", "tray", "right"]

// ----------------------------------------------------------------- input

function cleanText(value, max) {
  if (value === undefined || value === null) return ""
  var limit = max || MAX_TEXT
  var text = String(value).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g, " ").trim()
  return text.length > limit ? text.slice(0, limit) : text
}

function validId(id) {
  return typeof id === "string" && ID_PATTERN.test(id)
}

function timeMs(value) {
  if (typeof value !== "string" || value === "" || value.length > 40) return 0
  var ms = Date.parse(value)
  return isFinite(ms) && ms > 0 ? ms : 0
}

// A collector percent is a fraction, 0.68 for 68%. Anything that isn't a
// finite number says nothing, and comes back as -1.
function fraction(value) {
  if (typeof value !== "number" || !isFinite(value)) return -1
  return Math.max(0, Math.min(1, value))
}

function clampInt(value, lo, hi, fallback) {
  var n = Number(value)
  if (typeof value === "boolean" || value === null || value === "" || !isFinite(n)) return fallback
  return Math.max(lo, Math.min(hi, Math.round(n)))
}

// ---------------------------------------------------------------- settings

function settingsFrom(source) {
  var s = source && typeof source === "object" ? source : {}
  var provider = typeof s.provider === "string" ? s.provider.toLowerCase() : ""
  var warnAt = clampInt(s.warnAt, 1, 98, DEFAULTS.warnAt)
  var criticalAt = clampInt(s.criticalAt, 2, 100, DEFAULTS.criticalAt)
  if (criticalAt <= warnAt) criticalAt = Math.min(100, warnAt + 1)
  return {
    provider: PROVIDERS.indexOf(provider) !== -1 ? provider : DEFAULTS.provider,
    autoSwitch: typeof s.autoSwitch === "boolean" ? s.autoSwitch : DEFAULTS.autoSwitch,
    exhaustedAt: clampInt(s.exhaustedAt, 50, 100, DEFAULTS.exhaustedAt),
    warnAt: warnAt,
    criticalAt: criticalAt,
    refreshMinutes: clampInt(s.refreshMinutes, 0, 60, DEFAULTS.refreshMinutes)
  }
}

// This plugin's own entry in the bar layout, where its settings live.
function findEntry(barConfig, pluginId) {
  var layout = barConfig && typeof barConfig === "object" ? barConfig.layout : null
  if (!layout || typeof layout !== "object") return null
  for (var s = 0; s < SECTIONS.length; s++) {
    var list = layout[SECTIONS[s]]
    if (!Array.isArray(list)) continue
    for (var i = 0; i < list.length; i++) {
      var entry = list[i]
      if (entry && typeof entry === "object" && entry.id === pluginId) return entry
    }
  }
  return null
}

function providerName(provider) {
  return PROVIDER_NAMES[provider] || PROVIDER_NAMES[DEFAULTS.provider]
}

function recordPath(xdgStateHome, home, provider) {
  var base = typeof xdgStateHome === "string" && xdgStateHome.charAt(0) === "/"
    ? xdgStateHome : String(home || "") + "/.local/state"
  var id = PROVIDERS.indexOf(provider) !== -1 ? provider : DEFAULTS.provider
  return base.replace(/\/+$/, "") + "/omarchy/agents/usage/" + id + ".json"
}

// ----------------------------------------------------------------- windows

// "short" for the 5-hour session window, "weekly" for the 7-day one, "" for
// anything else (model-scoped allowances, spend caps, monthly quotas).
function windowKind(limit) {
  if (!limit || typeof limit !== "object") return ""
  // Claude marks a model's own allowance with a title; it is not the account's.
  if (typeof limit.title === "string" && limit.title !== "") return ""
  var minutes = Number(limit.minutes)
  if (minutes === 300) return "short"
  if (minutes === 10080) return "weekly"
  var label = typeof limit.label === "string" ? limit.label : ""
  if (/\b5[- ]?h(ou)?r?\b|\bsession\b/i.test(label)) return "short"
  if (/\bweekly\b|\b7[- ]?day\b/i.test(label)) return "weekly"
  return ""
}

function windowsOf(limits) {
  var out = { short: null, weekly: null }
  if (!Array.isArray(limits)) return out
  for (var i = 0; i < limits.length && i < MAX_LIMITS; i++) {
    var kind = windowKind(limits[i])
    if (kind === "" || out[kind]) continue
    var f = fraction(limits[i].percent)
    if (f < 0) continue
    out[kind] = { percent: f * 100, resetMs: timeMs(limits[i].resetsAt) }
  }
  return out
}

// A window whose reset time has passed has reset, whatever the last check said.
function effectivePercent(win, nowMs) {
  if (!win) return -1
  if (win.resetMs > 0 && win.resetMs <= nowMs) return 0
  return win.percent
}

function effectiveReset(win, nowMs) {
  return win && win.resetMs > nowMs ? win.resetMs : 0
}

// ----------------------------------------------------------------- records

function needsSignIn(statusText) {
  return /sign-in expired|waiting for auth|sign-in required/i.test(String(statusText || ""))
}

function account(raw, fallbackId) {
  var w = windowsOf(raw.limits)
  var email = cleanText(raw.email)
  var id = cleanText(raw.id, 64)
  if (!validId(id)) id = fallbackId
  var status = cleanText(raw.usageStatusText)
  return {
    id: id,
    label: cleanText(raw.label) || email || id,
    email: email,
    plan: cleanText(raw.plan, 32),
    active: raw.active === true,
    stale: raw.stale === true,
    status: status,
    signInNeeded: needsSignIn(status),
    // Two registry entries signed in to the same subscription share one quota.
    quotaKey: (email || id).toLowerCase(),
    short: w.short,
    weekly: w.weekly
  }
}

// The reader Tracker.qml runs: argv for a fixed script, with the path and the
// cap as its arguments, never spliced into it. Only a regular file is read,
// since a FIFO or a device can block or never end, and head stops one byte
// past the cap, enough to tell the record is too large. The check and the
// open are apart, so Tracker.qml also kills a read that runs past its
// deadline. Exit 3: not a regular file; 4: missing.
var READ_SCRIPT = 'if [ -f "$1" ]; then exec head -c "$2" -- "$1"; elif [ -e "$1" ]; then exit 3; else exit 4; fi'

function readCommand(path, maxBytes) {
  return ["sh", "-c", READ_SCRIPT, "agent-hopper-read", String(path), String(maxBytes + 1)]
}

// What the reader's exit says: "" for a read that ran to the end, else why
// the record can't be used. exitCode is -1 for a reader that was killed or
// crashed.
function readFailure(exitCode) {
  if (exitCode === 0) return ""
  if (exitCode === 3) return "notfile"
  if (exitCode === 4) return "missing"
  return "failed"
}

// Decides what one read of the usage record means. Tracker.qml reads at most
// maxBytes + 1 bytes, so `bytes` above maxBytes is a record too large to
// trust, and none of it is parsed. A record that is too large, not JSON or
// gone clears the one held (record null, key ""), so switching never goes on
// acting on an older copy. `key` is the text without its updatedAt stamp;
// `changed` is false when that matches lastKey, the record already held.
// `problem` is "", "oversized" or "unreadable".
function readRecord(text, bytes, maxBytes, lastKey) {
  var content = String(text || "")
  var held = String(lastKey || "")
  // A string has no more UTF-16 units than its UTF-8 bytes, so its length is
  // a floor for the size should the caller's byte count be missing.
  var size = Math.max(content.length, Number(bytes) || 0)
  if (size > maxBytes) return { changed: held !== "", record: null, key: "", problem: "oversized" }
  if (content === "") return { changed: held !== "", record: null, key: "", problem: "" }
  // Every collector run stamps updatedAt even when nothing changed.
  var key = content.replace(/"updatedAt"\s*:\s*"[^"]*"/, "")
  if (key === held) return { changed: false, record: null, key: held, problem: "" }
  var record = null
  try {
    record = JSON.parse(content)
  } catch (e) {
    record = null
  }
  if (!record || typeof record !== "object") {
    return { changed: held !== "", record: null, key: "", problem: "unreadable" }
  }
  return { changed: true, record: record, key: key, problem: "" }
}

function normalizeRecord(record) {
  var empty = { accounts: [], activeId: "", multi: false }
  if (!record || typeof record !== "object" || Array.isArray(record)) return empty
  var accounts = []
  var seen = {}
  var raw = Array.isArray(record.accounts) ? record.accounts : []
  for (var i = 0; i < raw.length && accounts.length < MAX_ACCOUNTS; i++) {
    var entry = raw[i]
    if (!entry || typeof entry !== "object") continue
    var id = cleanText(entry.id, 64)
    if (!validId(id) || seen[id]) continue
    seen[id] = true
    accounts.push(account(entry, id))
  }
  // One account: the collector keeps its limits at the record's top level.
  if (accounts.length === 0) {
    var single = account({
      label: record.accountName,
      email: record.accountName,
      plan: record.tierLabel,
      active: true,
      usageStatusText: record.usageStatusText,
      limits: record.limits
    }, "")
    if (single.short || single.weekly) accounts.push(single)
  }
  var activeId = ""
  var activeFound = false
  for (var j = 0; j < accounts.length; j++) {
    if (accounts[j].active) { activeId = accounts[j].id; activeFound = true; break }
  }
  return { accounts: accounts, activeId: activeId, multi: accounts.length > 1 && activeFound }
}

function findAccount(accounts, id) {
  if (!Array.isArray(accounts)) return null
  for (var i = 0; i < accounts.length; i++) {
    if (accounts[i].id === id) return accounts[i]
  }
  return null
}

// ----------------------------------------------------------------- display

// The first three characters, counted as characters a person sees rather
// than UTF-16 units, so an emoji or accented letter isn't cut in half.
function shortName(label) {
  var chars = Array.from(cleanText(label))
  return chars.length ? chars.slice(0, 3).join("") : "?"
}

// "unknown" with no number, else how close a percentage is to its limit.
function level(percent, warnAt, criticalAt) {
  if (typeof percent !== "number" || percent < 0) return "unknown"
  if (percent >= criticalAt) return "critical"
  if (percent >= warnAt) return "warning"
  return "normal"
}

function worseLevel(a, b) {
  var order = ["unknown", "normal", "warning", "critical"]
  return order.indexOf(a) >= order.indexOf(b) ? a : b
}

// Time left as the bar shows it: minutes under an hour ({value: 42, unit: ""}),
// whole hours under a day ({3, "H"}), whole days beyond ({5, "D"}). Minutes
// round up, so the countdown never reads 0 while the window is still open;
// hours and days round down. null when no reset is ahead.
function remaining(resetMs, nowMs) {
  if (!(resetMs > nowMs)) return null
  var minutes = Math.ceil((resetMs - nowMs) / 60000)
  if (minutes < 60) return { value: minutes, unit: "" }
  var hours = Math.floor(minutes / 60)
  if (hours < 24) return { value: hours, unit: "H" }
  return { value: Math.floor(hours / 24), unit: "D" }
}

// The same span in two parts for the tooltip: { days, hours, minutes }.
function spanParts(resetMs, nowMs) {
  if (!(resetMs > nowMs)) return null
  var minutes = Math.ceil((resetMs - nowMs) / 60000)
  return {
    days: Math.floor(minutes / 1440),
    hours: Math.floor((minutes % 1440) / 60),
    minutes: minutes % 60
  }
}

// ---------------------------------------------------------------- switching

function exhaustedBy(acct, nowMs, exhaustedAt) {
  if (!acct) return ""
  if (effectivePercent(acct.short, nowMs) >= exhaustedAt) return "short"
  if (effectivePercent(acct.weekly, nowMs) >= exhaustedAt) return "weekly"
  return ""
}

// An account new sessions can move to: signed in, something known about its
// limits, and neither window used up.
function usable(acct, nowMs, exhaustedAt) {
  if (!acct || acct.signInNeeded) return false
  if (!acct.short && !acct.weekly) return false
  return exhaustedBy(acct, nowMs, exhaustedAt) === ""
}

function blockedNow(blocked, id, nowMs) {
  return !!blocked && typeof blocked === "object" && Number(blocked[id]) > nowMs
}

// Which account new sessions should use.
//
// The rule: of the accounts that still have room, the one whose weekly limit
// resets soonest, since its unused allowance is the first to be lost. When
// the active account's 5-hour window runs out it stops being a candidate, so
// the next one takes over; when that window resets it is a candidate again,
// and still the soonest weekly reset, so it is switched back to.
//
// opts.holdId keeps a hand-picked account for as long as it has room.
// opts.blocked maps an id to a time before which it is not tried again.
//
// Returns { id, reason }: id is the account to use ("" when none is known)
// and reason why it differs from the active one.
function chooseTarget(accounts, activeId, nowMs, opts) {
  var o = opts || {}
  var exhaustedAt = typeof o.exhaustedAt === "number" ? o.exhaustedAt : DEFAULTS.exhaustedAt
  var list = Array.isArray(accounts) ? accounts : []
  var active = findAccount(list, activeId)
  if (!active) return { id: "", reason: "" }

  var activeUsable = usable(active, nowMs, exhaustedAt)
  if (o.holdId && o.holdId === active.id && activeUsable) return { id: active.id, reason: "hold" }

  var candidates = []
  for (var i = 0; i < list.length; i++) {
    var a = list[i]
    if (!usable(a, nowMs, exhaustedAt)) continue
    if (a.id !== active.id && blockedNow(o.blocked, a.id, nowMs)) continue
    // Moving to another sign-in of the same subscription gains nothing.
    if (a.id !== active.id && a.quotaKey === active.quotaKey) continue
    candidates.push(a)
  }
  if (candidates.length === 0) return { id: active.id, reason: activeUsable ? "" : "none-left" }

  candidates.sort(function(a, b) {
    var ra = effectiveReset(a.weekly, nowMs) || Infinity
    var rb = effectiveReset(b.weekly, nowMs) || Infinity
    if (ra !== rb) return ra < rb ? -1 : 1
    if (a.id === active.id) return -1
    if (b.id === active.id) return 1
    var sa = Math.max(0, effectivePercent(a.short, nowMs))
    var sb = Math.max(0, effectivePercent(b.short, nowMs))
    if (sa !== sb) return sa - sb
    return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0)
  })

  var best = candidates[0]
  if (best.id === active.id) return { id: active.id, reason: "" }
  if (!activeUsable) {
    var spent = exhaustedBy(active, nowMs, exhaustedAt)
    return { id: best.id, reason: spent !== "" ? spent + "-exhausted" : "sign-in" }
  }
  return { id: best.id, reason: "nearer-weekly" }
}
