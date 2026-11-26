// Run with: deno run --allow-read tests/model.test.js
// Model.js has no exports, so it is evaluated here rather than imported. The
// status comes from the same fixture the gctl tests use, built into what
// `gctl status` prints by tests/fixtures/status.json.

const source = Deno.readTextFileSync(new URL("../Model.js", import.meta.url))
const Model = new Function(
  source + "; return { parseResult, batteryLabel, barText, tooltip, activeProfile, profileByIndex, profileLabel, profileOptions, useProfileCommands, rateOptions, dpiOptions, stageRows, summary, MOUSE_ICON }"
)()
const status = JSON.parse(Deno.readTextFileSync(new URL("./fixtures/status.json", import.meta.url)))

let failures = 0
function check(name, actual, expected) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    failures++
    console.log("FAIL " + name + "\n  expected " + JSON.stringify(expected) + "\n  got      " + JSON.stringify(actual))
  }
}

check("good result", Model.parseResult(JSON.stringify(status)).ok, true)
check("error result", Model.parseResult('{"ok": false, "error": "no G502"}'), { ok: false, error: "no G502" })
check("empty output", Model.parseResult("").ok, false)
check("garbage output", Model.parseResult("Traceback (most recent call last):").ok, false)

const battery = { percent: 43, status: "Discharging" }
check("bar with percent", Model.barText(battery, true), Model.MOUSE_ICON + " 43%")
check("bar without percent", Model.barText(battery, false), Model.MOUSE_ICON)
check("bar while disconnected", Model.barText(null, true), Model.MOUSE_ICON)
check("tooltip", Model.tooltip(battery), "G502 X: 43% (discharging)")
check("tooltip disconnected", Model.tooltip(null), "G502 X: not connected")

const active = Model.activeProfile(status)
check("active profile", active.index, 1)
check("profile label is 1-based", Model.profileLabel(active), "Profile 2")
check("named profile", Model.profileLabel({ index: 0, name: "Work" }), "Work")
check("profile options", Model.profileOptions(status).map(o => o.label), ["1", "2", "3 off", "4 off", "5 off"])

check("switch to enabled profile", Model.useProfileCommands(status, 0), [["profile", "use", "0"]])
check("switch to disabled profile enables it", Model.useProfileCommands(status, 3),
  [["profile", "enable", "3"], ["profile", "use", "3"]])
check("active profile is a no-op", Model.useProfileCommands(status, 1), [])
check("unknown profile is a no-op", Model.useProfileCommands(status, 9), [])

check("rates", Model.rateOptions(active).map(o => o.label), ["125", "250", "500", "1k"])
check("dpi options", Model.dpiOptions(active).length, 88)
check("dpi option shape", Model.dpiOptions(active)[0], { value: "100", label: "100 DPI" })
const withOffList = Model.dpiOptions(active, 1650).map(o => o.value)
check("off-list stage value is kept, in order", withOffList.slice(withOffList.indexOf("1600"), withOffList.indexOf("1600") + 3), ["1600", "1650", "1700"])
check("listed stage value isn't duplicated", Model.dpiOptions(active, 800).length, 88)

const stages = Model.stageRows(active)
check("stages", stages.map(s => s.dpi), [800, 1400, 1650, 3200, 3600])
check("active stage", stages.filter(s => s.active).map(s => s.label), ["Stage 3"])
check("default stage", stages.filter(s => s.isDefault).map(s => s.index), [2])
check("summary", Model.summary(status), "Profile 2 · 1000 Hz · 1650 DPI")
check("summary without status", Model.summary(null), "")

if (failures) {
  console.log(failures + " failure(s)")
  Deno.exit(1)
}
console.log("model.test.js: all checks passed")
