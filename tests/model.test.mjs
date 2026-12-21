// Unit tests for Model.js, run with: node --test tests/
// Model.js is a QML JavaScript library; drop its `.pragma library` line and
// evaluate it in a fresh context to get at its functions.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, symlinkSync, rmSync } from "node:fs"
import { spawnSync } from "node:child_process"
import { tmpdir } from "node:os"
import { join } from "node:path"
import vm from "node:vm"

const source = readFileSync(new URL("../Model.js", import.meta.url), "utf8").replace(/^\.pragma library\s*$/m, "")
const M = vm.createContext({})
vm.runInContext(source, M)

const NOW = Date.parse("2026-12-17T11:00:00Z")
const at = (minutes) => new Date(NOW + minutes * 60000).toISOString()

function rawAccount(id, { email = id + "@example.com", short = 0.1, shortIn = 120, weekly = 0.1, weeklyIn = 3 * 1440, active = false, status = "" } = {}) {
  return {
    id, label: email, email, plan: "Pro", active, stale: false, usageStatusText: status,
    limits: [
      { label: "Session (5-hour)", percent: short, resetsAt: at(shortIn) },
      { label: "Weekly (7-day)", percent: weekly, resetsAt: at(weeklyIn) }
    ]
  }
}

const choose = (raw, opts = {}) => {
  const parsed = M.normalizeRecord({ accounts: raw })
  return M.chooseTarget(parsed.accounts, parsed.activeId, opts.now ?? NOW, { exhaustedAt: 100, ...opts })
}

test("remaining: minutes under an hour, H under a day, D beyond", () => {
  assert.equal(JSON.stringify(M.remaining(NOW + 42 * 60000, NOW)), JSON.stringify({ value: 42, unit: "" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 30000, NOW)), JSON.stringify({ value: 1, unit: "" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 59 * 60000 + 30000, NOW)), JSON.stringify({ value: 1, unit: "H" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 3 * 3600000 + 59 * 60000, NOW)), JSON.stringify({ value: 3, unit: "H" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 23 * 3600000, NOW)), JSON.stringify({ value: 23, unit: "H" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 24 * 3600000, NOW)), JSON.stringify({ value: 1, unit: "D" }))
  assert.equal(JSON.stringify(M.remaining(NOW + 5.5 * 86400000, NOW)), JSON.stringify({ value: 5, unit: "D" }))
  assert.equal(M.remaining(NOW, NOW), null)
  assert.equal(M.remaining(0, NOW), null)
})

test("windows are found by label or minutes, model-scoped ones are skipped", () => {
  const w = M.windowsOf([
    { label: "Fable weekly", title: "Fable weekly", percent: 0.9, resetsAt: at(60) },
    { label: "Session (5-hour)", percent: 0.68, resetsAt: at(90) },
    { label: "Weekly (7-day)", percent: 0.2, resetsAt: at(5 * 1440) }
  ])
  assert.equal(Math.round(w.short.percent), 68)
  assert.equal(Math.round(w.weekly.percent), 20)
  const codex = M.windowsOf([
    { label: "5h window", percent: 0.5, resetsAt: at(60), minutes: 300 },
    { label: "Weekly (7-day)", percent: 0.3, resetsAt: at(600), minutes: 10080 }
  ])
  assert.equal(codex.short.percent, 50)
  assert.equal(codex.weekly.percent, 30)
})

test("a window whose reset time has passed reads as reset", () => {
  const win = { percent: 100, resetMs: NOW - 1000 }
  assert.equal(M.effectivePercent(win, NOW), 0)
  assert.equal(M.effectiveReset(win, NOW), 0)
  assert.equal(M.effectivePercent(null, NOW), -1)
})

test("levels follow the thresholds", () => {
  assert.equal(M.level(10, 60, 85), "normal")
  assert.equal(M.level(60, 60, 85), "warning")
  assert.equal(M.level(85, 60, 85), "critical")
  assert.equal(M.level(-1, 60, 85), "unknown")
  assert.equal(M.worseLevel("normal", "critical"), "critical")
  assert.equal(M.worseLevel("unknown", "normal"), "normal")
})

test("short name is the first three characters", () => {
  assert.equal(M.shortName("alice@example.com"), "ali")
  assert.equal(M.shortName("Main"), "Mai")
  assert.equal(M.shortName("A"), "A")
  assert.equal(M.shortName(""), "?")
  assert.equal(M.shortName("🚀🚀🚀🚀"), "🚀🚀🚀")
})

test("prefers the account whose weekly limit resets soonest", () => {
  const raw = [
    rawAccount("late", { active: true, weeklyIn: 5 * 1440 }),
    rawAccount("soon", { weeklyIn: 1 * 1440 })
  ]
  assert.equal(JSON.stringify(choose(raw)), JSON.stringify({ id: "soon", reason: "nearer-weekly" }))
})

test("stays put when the active account already resets soonest", () => {
  const raw = [
    rawAccount("soon", { active: true, weeklyIn: 1 * 1440, short: 0.9 }),
    rawAccount("late", { weeklyIn: 5 * 1440 })
  ]
  assert.equal(choose(raw).id, "soon")
})

test("leaves an account whose 5-hour window is spent, then comes back after it resets", () => {
  const raw = [
    rawAccount("soon", { active: true, weeklyIn: 1 * 1440, short: 1.0, shortIn: 45 }),
    rawAccount("late", { weeklyIn: 5 * 1440 })
  ]
  assert.equal(JSON.stringify(choose(raw)), JSON.stringify({ id: "late", reason: "short-exhausted" }))

  // Now "late" is active and "soon"'s window resets at +45 min.
  const after = [
    rawAccount("soon", { weeklyIn: 1 * 1440, short: 1.0, shortIn: 45 }),
    rawAccount("late", { active: true, weeklyIn: 5 * 1440 })
  ]
  assert.equal(choose(after, { now: NOW + 30 * 60000 }).id, "late", "still spent before its reset")
  assert.equal(JSON.stringify(choose(after, { now: NOW + 46 * 60000 })), JSON.stringify({ id: "soon", reason: "nearer-weekly" }))
})

test("a spent weekly limit also hands over", () => {
  const raw = [
    rawAccount("a", { active: true, weekly: 1.0, weeklyIn: 600 }),
    rawAccount("b", { weeklyIn: 3000 })
  ]
  assert.equal(JSON.stringify(choose(raw)), JSON.stringify({ id: "b", reason: "weekly-exhausted" }))
})

test("never moves to a signed-out account, a blocked one, or the same subscription", () => {
  const raw = [
    rawAccount("a", { active: true, short: 1.0, email: "me@x.com" }),
    rawAccount("dupe", { email: "me@x.com", weeklyIn: 10 }),
    rawAccount("out", { weeklyIn: 20, status: "Sign-in expired" }),
    rawAccount("blocked", { weeklyIn: 30 }),
    rawAccount("ok", { weeklyIn: 4000 })
  ]
  assert.equal(choose(raw, { blocked: { blocked: NOW + 60000 } }).id, "ok")
  assert.equal(choose(raw, { blocked: { blocked: NOW - 1 } }).id, "blocked", "an expired block is lifted")
})

test("stays when every other account is spent too", () => {
  const raw = [
    rawAccount("a", { active: true, short: 1.0 }),
    rawAccount("b", { short: 1.0 })
  ]
  assert.equal(JSON.stringify(choose(raw)), JSON.stringify({ id: "a", reason: "none-left" }))
})

test("a hand-picked account is kept until it runs out", () => {
  const raw = [
    rawAccount("picked", { active: true, weeklyIn: 5000 }),
    rawAccount("soon", { weeklyIn: 100 })
  ]
  assert.equal(choose(raw, { holdId: "picked" }).id, "picked")
  raw[0].limits[0].percent = 1.0
  assert.equal(choose(raw, { holdId: "picked" }).id, "soon")
})

test("custom used-up threshold", () => {
  const raw = [
    rawAccount("a", { active: true, short: 0.96, weeklyIn: 100 }),
    rawAccount("b", { weeklyIn: 5000 })
  ]
  assert.equal(choose(raw).id, "a")
  assert.equal(choose(raw, { exhaustedAt: 95 }).id, "b")
})

test("a single-account record reads from its top-level limits", () => {
  const parsed = M.normalizeRecord({
    accountName: "solo@example.com",
    limits: [{ label: "Session (5-hour)", percent: 0.4, resetsAt: at(30) }]
  })
  assert.equal(parsed.accounts.length, 1)
  assert.equal(parsed.multi, false)
  assert.equal(M.findAccount(parsed.accounts, parsed.activeId).label, "solo@example.com")
})

test("untrusted record content is bounded and cleaned", () => {
  const evil = "<img src=\"https://example.invalid/t\">\u0000\n" + "x".repeat(500)
  const parsed = M.normalizeRecord({
    accounts: [
      { id: "$(rm -rf ~)", label: "bad id", active: true, limits: [] },
      { id: "ok-1", label: evil, email: evil, active: true, limits: [{ label: "Weekly", percent: "0.5" }] },
      ...Array.from({ length: 40 }, (_, i) => ({ id: "n" + i, limits: [] }))
    ]
  })
  assert.equal(parsed.accounts.some(a => a.id === "$(rm -rf ~)"), false, "ids that aren't plain are dropped")
  assert.ok(parsed.accounts.length <= 16)
  const ok = M.findAccount(parsed.accounts, "ok-1")
  assert.ok(ok.label.length <= 80)
  assert.equal(/[\u0000-\u001f]/.test(ok.label), false)
  assert.equal(ok.weekly, null, "a percent that isn't a number is ignored")
  assert.equal(M.normalizeRecord("nope").accounts.length, 0)
  assert.equal(M.normalizeRecord([1, 2]).accounts.length, 0)
})

test("reading the record: an oversized one clears the copy held and is never parsed", () => {
  const MAX = 1000
  const good = JSON.stringify({ updatedAt: "2026-12-17T11:00:00Z", accounts: [rawAccount("a", { active: true }), rawAccount("b")] })
  const first = M.readRecord(good, good.length, MAX, "")
  assert.equal(first.changed, true)
  assert.equal(first.problem, "")
  assert.equal(M.normalizeRecord(first.record).multi, true)

  // The read stops at MAX + 1 bytes, so what arrives is a cut-off prefix.
  const big = M.readRecord(good.slice(0, 50), MAX + 1, MAX, first.key)
  assert.equal(big.problem, "oversized")
  assert.equal(big.changed, true, "the record held before is dropped")
  assert.equal(big.record, null)
  assert.equal(big.key, "")
  assert.equal(M.normalizeRecord(big.record).multi, false, "nothing is left to switch between")

  // Valid JSON over the limit is refused too, without being parsed.
  const padded = JSON.stringify({ accounts: [rawAccount("a", { active: true }), rawAccount("b")], pad: "x".repeat(MAX) })
  assert.equal(M.readRecord(padded, padded.length, MAX, "").problem, "oversized")
  assert.equal(M.readRecord(padded, 0, MAX, "").problem, "oversized", "the text's length is a floor when no byte count is given")

  const again = M.readRecord(good.slice(0, 50), MAX + 1, MAX, "")
  assert.equal(again.changed, false, "already cleared: nothing new to do")
  assert.equal(again.problem, "oversized")

  const back = M.readRecord(good, good.length, MAX, "")
  assert.equal(back.changed, true, "a record back under the limit is read again")
  assert.equal(back.key, first.key)
})

test("reading the record: unchanged apart from updatedAt, unreadable, or missing", () => {
  const MAX = 4096
  const record = (stamp) => JSON.stringify({ updatedAt: stamp, accounts: [rawAccount("a", { active: true }), rawAccount("b")] })
  const first = M.readRecord(record("2026-12-17T11:00:00Z"), 0, MAX, "")
  const restamped = M.readRecord(record("2026-12-17T11:05:00Z"), 0, MAX, first.key)
  assert.equal(restamped.changed, false)
  assert.equal(restamped.key, first.key)

  const broken = M.readRecord("{\"accounts\": [", 0, MAX, first.key)
  assert.equal(broken.problem, "unreadable")
  assert.equal(broken.changed, true)
  assert.equal(broken.record, null)
  assert.equal(M.readRecord("null", 0, MAX, "").problem, "unreadable")
  assert.equal(M.readRecord("42", 0, MAX, "").problem, "unreadable")

  const gone = M.readRecord("", 0, MAX, first.key)
  assert.equal(gone.changed, true)
  assert.equal(gone.problem, "", "a missing record isn't a fault: the collector may not have run yet")
  assert.equal(M.readRecord("", 0, MAX, "").changed, false)
})

test("settings are validated", () => {
  const s = M.settingsFrom({ provider: "evil; rm", exhaustedAt: 5, warnAt: 90, criticalAt: 50, refreshMinutes: "abc", autoSwitch: "yes" })
  assert.equal(s.provider, "claude")
  assert.equal(s.exhaustedAt, 50)
  assert.equal(s.warnAt, 90)
  assert.equal(s.criticalAt, 91)
  assert.equal(s.refreshMinutes, 5)
  assert.equal(s.autoSwitch, false)
  assert.equal(M.settingsFrom({}).autoSwitch, false, "auto-switching is off until turned on")
  assert.equal(M.settingsFrom({ autoSwitch: true }).autoSwitch, true)
  assert.equal(M.settingsFrom({ provider: "Codex" }).provider, "codex")
  assert.equal(M.recordPath("", "/home/u", "grok"), "/home/u/.local/state/omarchy/agents/usage/grok.json")
  assert.equal(M.recordPath("/x/state/", "/home/u", "../../etc"), "/x/state/omarchy/agents/usage/claude.json")
})

test("finds its own entry in the bar layout", () => {
  const entry = M.findEntry({ layout: { right: [{ id: "other" }, { id: "me", warnAt: 70 }] } }, "me")
  assert.equal(entry.warnAt, 70)
  assert.equal(M.findEntry(null, "me"), null)
})

test("the reader reads only a regular file, and stops one byte past the cap", () => {
  const dir = mkdtempSync(join(tmpdir(), "agent-hopper-"))
  try {
    // A time limit on every run: a reader that blocks fails instead of hanging.
    const run = (path, max = 1000) => {
      const argv = M.readCommand(path, max)
      const r = spawnSync(argv[0], argv.slice(1), { timeout: 3000 })
      assert.equal(r.error, undefined, "the reader ended on its own")
      return { failure: M.readFailure(r.status), bytes: r.stdout.length, text: r.stdout.toString() }
    }
    const good = join(dir, "claude.json")
    writeFileSync(good, '{"accounts":[]}')
    assert.deepEqual(run(good), { failure: "", bytes: 15, text: '{"accounts":[]}' })

    const big = join(dir, "big.json")
    writeFileSync(big, "x".repeat(5000))
    assert.equal(run(big).bytes, 1001, "head stops one byte past the cap")

    const fifo = join(dir, "fifo.json")
    assert.equal(spawnSync("mkfifo", [fifo]).status, 0)
    assert.equal(run(fifo).failure, "notfile", "a FIFO is never opened, so it can't block")
    const toFifo = join(dir, "link.json")
    symlinkSync(fifo, toFifo)
    assert.equal(run(toFifo).failure, "notfile", "nor through a symlink")
    mkdirSync(join(dir, "dir.json"))
    assert.equal(run(join(dir, "dir.json")).failure, "notfile")
    assert.equal(run("/dev/zero").failure, "notfile", "a device is never read")

    assert.equal(run(join(dir, "missing.json")).failure, "missing")
    const odd = join(dir, "it's $(touch pwned) a \"record\".json")
    writeFileSync(odd, "{}")
    assert.equal(run(odd).text, "{}", "the path is an argument, never part of the script")
    assert.equal(spawnSync("test", ["-e", join(dir, "pwned")]).status, 1)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test("reader exits: only a clean exit is a usable read", () => {
  assert.equal(M.readFailure(0), "")
  assert.equal(M.readFailure(3), "notfile")
  assert.equal(M.readFailure(4), "missing")
  assert.equal(M.readFailure(1), "failed")
  assert.equal(M.readFailure(-1), "failed", "killed or crashed")
})
