// Run with: deno run --allow-read tests/model.test.js
// Model.js has no exports, so it is evaluated here rather than imported. The
// status comes from the same fixture the gctl tests use, built into what
// `gctl status` prints by tests/fixtures/status.json.

const source = Deno.readTextFileSync(new URL("../Model.js", import.meta.url))
const Model = new Function(
  source + "; return { parseResult, batteryLabel, barLabel, tooltip, activeProfile, profileByIndex, profileLabel, profileOptions, useProfileCommands, rateOptions, dpiOptions, stageRows, summary, MOUSE_ICON, buttonName, keyLabel, macroCombo, actionLabel, actionSpec, actionOptions, customSpec, buttonRows, CURRENT, CUSTOM, SOFT_KEYS, buttonsOnKey, keyCaption, softKeyRows, gshiftOptions, SAME, catchable, shiftOptions, shiftRows, shiftCommands, withStdin, enabledProfileOptions, fallbackOptions, defaultProfileOptions, defaultProfileValue, appRows, clientOptions, ADD_APP, isLow, lowBatteryCheck, lowBatteryMessage }"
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
check("bar with percent", Model.barLabel(battery, true), "43%")
check("bar without percent", Model.barLabel(battery, false), "")
check("bar while disconnected", Model.barLabel(null, true), "")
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

// ---------- buttons ----------
const p0 = Model.profileByIndex(status, 0)
const p1 = Model.profileByIndex(status, 1)
check("button names", [3, 4, 9, 10].map(Model.buttonName), ["Back (G4)", "DPI shift (G6)", "DPI up (G8)", "DPI down (G7)"])
check("key labels", ["KEY_F13", "KEY_C", "KEY_LEFTCTRL", "KEY_VOLUMEUP"].map(Model.keyLabel), ["F13", "C", "Ctrl", "Volumeup"])

check("ctrl+c macro reads as a combo", Model.actionLabel(p0.buttons[9].action), "Keys: Ctrl+C")
check("ctrl+v macro reads as a combo", Model.actionLabel(p0.buttons[10].action), "Keys: Ctrl+V")
check("broken G Hub macro", Model.actionLabel(p0.buttons[3].action), "G Hub macro (unreadable)")
check("special label", Model.actionLabel(p1.buttons[4].action), "G-Shift (hold)")
check("mouse button label", Model.actionLabel(p1.buttons[0].action), "Left click")
check("none label", Model.actionLabel(p1.buttons[3].action), "Disabled")
check("key label", Model.actionLabel({ type: "key", key: "KEY_F13" }), "Key: F13")
check("combo with waits", Model.macroCombo([{ press: "KEY_LEFTCTRL" }, { wait: 50 }, { press: "KEY_C" }, { release: "KEY_C" }, { release: "KEY_LEFTCTRL" }]), "Ctrl+C")
check("plain key tap", Model.macroCombo([{ press: "KEY_A" }, { release: "KEY_A" }]), "A")
check("two taps aren't a combo", Model.macroCombo([{ press: "KEY_A" }, { release: "KEY_A" }, { press: "KEY_B" }, { release: "KEY_B" }]), "")
check("long macro label", Model.actionLabel({ type: "macro", well_formed: true, steps: [{ press: "KEY_A" }, { release: "KEY_A" }, { press: "KEY_B" }, { release: "KEY_B" }] }), "Macro (4 steps)")

check("specs", [p1.buttons[0], p1.buttons[3], p1.buttons[4]].map(b => Model.actionSpec(b.action)), ["button:1", "none", "special:second-mode"])
check("key spec", Model.actionSpec({ type: "key", key: "KEY_F13" }), "key:f13")
check("macro spec", Model.actionSpec(p0.buttons[9].action), Model.CURRENT)

const opts9 = Model.actionOptions(p0.buttons[9])
check("macro button lists its current action first", opts9[0], { value: Model.CURRENT, label: "Keys: Ctrl+C" })
check("custom entry last", opts9[opts9.length - 1].value, Model.CUSTOM)
check("software keys offered, F20-F22 left out", opts9.filter(o => /^key:f(1[3-9]|2[0-4])$/.test(o.value)).map(o => o.value),
  ["key:f13", "key:f14", "key:f15", "key:f16", "key:f17", "key:f18", "key:f19", "key:f23", "key:f24"])
const opts4 = Model.actionOptions(p1.buttons[4])
check("preset current isn't duplicated", opts4.filter(o => o.value === "special:second-mode").length, 1)
check("no CURRENT row when a preset matches", opts4.some(o => o.value === Model.CURRENT), false)
check("action types filter presets", Model.actionOptions({ action: { type: "none" }, action_types: ["none", "button"] }).map(o => o.value),
  ["button:1", "button:2", "button:3", "button:4", "button:5", "none"])

check("custom key", Model.customSpec(" VolumeUp "), "key:volumeup")
check("custom combo", Model.customSpec("Ctrl+Shift+T"), "combo:ctrl+shift+t")
check("custom passthrough", Model.customSpec("macro:+ctrl c -ctrl"), "macro:+ctrl c -ctrl")
check("custom empty", Model.customSpec("  "), "")

const rows = Model.buttonRows(p0)
check("11 rows", rows.length, 11)
check("left click locked", rows.filter(r => r.locked).map(r => r.index), [0])
check("unreadable rows", rows.filter(r => r.unreadable).map(r => r.index), [3, 5])

// ---------- software layer ----------
// Profile 2 with Back on F13, DPI shift on F24 and DPI up also on F13.
const soft = JSON.parse(JSON.stringify(p1))
soft.buttons[3].action = { type: "key", key: "KEY_F13" }
soft.buttons[4].action = { type: "key", key: "KEY_F24" }
soft.buttons[9].action = { type: "key", key: "KEY_F13" }
const layer = { gshift: "f24", keys: { f13: "ctrl+c" }, shift_buttons: { "1": { "1": "button:3", "3": "ctrl+v", "wheel-up": "volumeup" } }, apps: { steam: 0, code: 1 }, fallback_profile: null }

check("buttons on a key", Model.buttonsOnKey(soft, "f13"), ["Back (G4)", "DPI up (G8)"])
check("key caption", Model.keyCaption(soft, "f13"), "F13 · Back (G4), DPI up (G8)")
check("caption for an unused key", Model.keyCaption(soft, "f14"), "F14 · not on a button")
check("soft rows skip the G-Shift key and unused keys", Model.softKeyRows(soft, layer),
  [{ key: "f13", caption: "F13 · Back (G4), DPI up (G8)", normal: "ctrl+c" }])
check("no layer, no rows", Model.softKeyRows(soft, null), [])
check("gshift options", Model.gshiftOptions(soft, layer).map(o => o.value), ["none", "f13", "f24"])
check("gshift keeps a key no button sends", Model.gshiftOptions(p1, layer).map(o => o.value), ["none", "f24"])

// ---------- G-Shift ----------
check("catchable", [{ type: "button", button: 1 }, { type: "button", button: 4 }, { type: "key", key: "KEY_A" },
  { type: "special", special: "wheel-left" }, { type: "special", special: "resolution-up" }, { type: "none" }].map(Model.catchable),
  [true, true, true, true, false, false])
const shiftRows = Model.shiftRows(soft, layer)
check("shift rows include left click and the wheel", shiftRows.map(r => r.index), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, "wheel-up", "wheel-down"])
check("shift specs", shiftRows.map(r => r.spec), ["same", "button:3", "same", "ctrl+v", "same", "same", "same", "same", "same", "same", "same", "volumeup", "same"])
check("wheel rows", shiftRows.slice(-2).map(r => [r.name, r.note, r.setup]), [["Scroll up", "", ""], ["Scroll down", "", ""]])
check("wheel commands", Model.shiftCommands(soft, shiftRows[12], "volumedown"), [{ args: ["shift", "set", "wheel-down", "-", "--profile", "1"], input: "volumedown" }])
check("shift notes", shiftRows.filter(r => r.note).map(r => [r.index, r.note]),
  [[4, "Holds G-Shift"], [8, "Profile cycle up · stays on the mouse"], [10, "G Hub macro (unreadable) · stays on the mouse"]])
check("disabled button gets a spare key", shiftRows.filter(r => r.setup).map(r => [r.index, r.setup]), [[5, "key:f14"]])
check("no G-Shift key, no rows", Model.shiftRows(soft, { keys: {} }), [])
check("custom steps listed", shiftRows[3].options.slice(0, 2).map(o => o.label), ["Same as normal", "Keys: ctrl+v"])
check("preset not listed twice", shiftRows[1].options.filter(o => o.value === "button:3").length, 1)
check("key presets aren't listed twice", Model.shiftOptions("left").filter(o => o.value === "left").map(o => o.label), ["Key: Left arrow"])
check("options end with custom", Model.shiftOptions("same").slice(-2).map(o => o.value), ["none", Model.CUSTOM])
check("shift commands set", Model.shiftCommands(soft, shiftRows[2], "special:wheel-up"),
  [{ args: ["shift", "set", "2", "-", "--profile", "1"], input: "special:wheel-up" }])
check("shift commands move a disabled button first", Model.shiftCommands(soft, shiftRows[5], "ctrl+c"),
  [["button", "set", "5", "key:f14", "--profile", "1"], { args: ["shift", "set", "5", "-", "--profile", "1"], input: "ctrl+c" }])
check("macro steps go over stdin", Model.withStdin(["macro", "set", "f13"], 'text:"secret"'),
  { args: ["macro", "set", "f13", "-"], input: 'text:"secret"' })
check("shift commands clear", Model.shiftCommands(soft, shiftRows[1], Model.SAME), [["shift", "clear", "1", "--profile", "1"]])

check("fallback options", Model.fallbackOptions(status).map(o => o.label), ["Off", "1", "2"])
check("default profile options", Model.defaultProfileOptions(status).map(o => o.value), ["none", "0", "1"])
check("default profile unset", Model.defaultProfileValue({ default_profile: null }), "none")
check("default profile set", Model.defaultProfileValue({ default_profile: 0 }), "0")
check("app rows sorted", Model.appRows(layer), [{ cls: "code", profile: "1" }, { cls: "steam", profile: "0" }])

const clients = JSON.stringify([{ class: "Steam" }, { class: "kitty" }, { class: "kitty" }, { class: "Discord" }, { class: "" }])
check("client options drop ruled and duplicate classes", Model.clientOptions(clients, layer).map(o => o.value), ["", "discord", "kitty"])
check("client options with bad json", Model.clientOptions("nope", layer), [{ value: "", label: "No other open apps" }])

// ---------- low battery ----------
const draining = (p) => ({ percent: p, status: "Discharging" })
check("low at the threshold", Model.isLow(draining(15), 15), true)
check("not low above it", Model.isLow(draining(16), 15), false)
check("charging isn't low", Model.isLow({ percent: 5, status: "Charging" }, 15), false)
check("unknown status counts as draining", Model.isLow({ percent: 5, status: "Unknown" }, 15), true)
check("threshold 0 turns it off", Model.isLow(draining(1), 0), false)
check("no reading isn't low", Model.isLow(null, 15), false)

let flag = false
const step = (battery) => { const r = Model.lowBatteryCheck(battery, 15, flag); flag = r.notified; return r.notify }
check("above threshold: quiet", step(draining(40)), false)
check("crossing: warns", step(draining(15)), true)
check("still low: quiet", step(draining(14)), false)
check("mouse off: quiet", step(null), false)
check("mouse back on, still low: quiet", step(draining(13)), false)
check("charging resets", step({ percent: 13, status: "Charging" }), false)
check("unplugged again while low: warns again", step(draining(13)), true)
check("recharged above: resets", step(draining(80)), false)
check("next discharge warns", step(draining(10)), true)
check("message", Model.lowBatteryMessage(draining(9)), "G502 X is down to 9%")

if (failures) {
  console.log(failures + " failure(s)")
  Deno.exit(1)
}
console.log("model.test.js: all checks passed")
