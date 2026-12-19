// No QML imports on purpose, so every function here runs in a plain JS harness.
// Input is the JSON that bin/gctl prints; see `gctl --help`.

var MOUSE_ICON = "󰍽"  // nf-md-mouse (U+F037D)

// gctl prints one JSON object per call. A crash or an empty pipe comes back
// as a failed result rather than an exception, so the panel keeps its last
// good state and shows the message.
function parseResult(text) {
  var data
  try {
    data = JSON.parse(String(text || "").trim())
  } catch (e) {
    return { ok: false, error: "gctl returned no usable output" }
  }
  if (!data || typeof data !== "object") return { ok: false, error: "gctl returned no usable output" }
  if (data.ok !== true) return { ok: false, error: String(data.error || "gctl failed") }
  return { ok: true, data: data }
}

function batteryLabel(battery) {
  if (!battery || typeof battery.percent !== "number") return ""
  return battery.percent + "%"
}

// The bar draws the icon and this label separately (BarIconButton's text
// and labelText), so this is only the percentage.
function barLabel(battery, showPercent) {
  return showPercent ? batteryLabel(battery) : ""
}

function tooltip(battery) {
  if (!battery) return "G502 X: not connected"
  var state = battery.status ? " (" + String(battery.status).toLowerCase() + ")" : ""
  return "G502 X: " + batteryLabel(battery) + state
}

function activeProfile(status) {
  if (!status || !Array.isArray(status.profiles)) return null
  for (var i = 0; i < status.profiles.length; i++)
    if (status.profiles[i].active) return status.profiles[i]
  return null
}

function profileByIndex(status, index) {
  if (!status || !Array.isArray(status.profiles)) return null
  for (var i = 0; i < status.profiles.length; i++)
    if (status.profiles[i].index === index) return status.profiles[i]
  return null
}

// Profiles are 0-based in ratbagd and 1-based on the panel, matching the
// mouse's own profile LED count.
function profileLabel(profile) {
  if (!profile) return ""
  return profile.name ? profile.name : "Profile " + (profile.index + 1)
}

function profileOptions(status) {
  if (!status || !Array.isArray(status.profiles)) return []
  return status.profiles.map(function(p) {
    return {
      value: String(p.index),
      label: String(p.index + 1) + (p.enabled ? "" : " off"),
      tooltip: p.enabled ? profileLabel(p) : "Disabled on the mouse; picking it enables it"
    }
  })
}

// Commands to switch to a profile slot, enabling it first when it is off.
function useProfileCommands(status, index) {
  var p = profileByIndex(status, index)
  if (!p || p.active) return []
  var cmds = []
  if (!p.enabled) cmds.push(["profile", "enable", String(index)])
  cmds.push(["profile", "use", String(index)])
  return cmds
}

function rateOptions(profile) {
  if (!profile || !Array.isArray(profile.report_rates)) return []
  return profile.report_rates.map(function(hz) {
    return { value: String(hz), label: hz >= 1000 ? (hz / 1000) + "k" : String(hz), tooltip: hz + " Hz" }
  })
}

// G Hub can leave a stage on a value libratbag doesn't list (1650 when the
// list steps 1600, 1700), so the stage's own value is merged in to keep the
// dropdown showing it instead of a bare number.
function dpiOptions(profile, current) {
  if (!profile || !Array.isArray(profile.dpi_values)) return []
  var values = profile.dpi_values.slice()
  if (typeof current === "number" && values.indexOf(current) === -1) {
    values.push(current)
    values.sort(function(a, b) { return a - b })
  }
  return values.map(function(v) { return { value: String(v), label: v + " DPI" } })
}

function stageRows(profile) {
  if (!profile || !Array.isArray(profile.resolutions)) return []
  return profile.resolutions.filter(function(r) { return !r.disabled }).map(function(r) {
    return { index: r.index, label: "Stage " + (r.index + 1), dpi: r.dpi, active: r.active, isDefault: r.default }
  })
}

function summary(status) {
  var p = activeProfile(status)
  if (!p) return ""
  var parts = [profileLabel(p), p.report_rate + " Hz"]
  for (var i = 0; i < p.resolutions.length; i++)
    if (p.resolutions[i].active) parts.push(p.resolutions[i].dpi + " DPI")
  return parts.join(" · ")
}

// ---------------------------------------------------------------- buttons

// Physical names by ratbagd index, read off the factory layout that the
// never-used profile 3 still holds (see the step 4 notes in the plan).
var BUTTON_NAMES = [
  "Left click", "Right click", "Middle click",
  "Back (G4)", "DPI shift (G6)", "Forward (G5)",
  "Wheel tilt left", "Wheel tilt right", "Top (G9)",
  "DPI up (G8)", "DPI down (G7)"
]

// Left click stays put from the panel; gctl needs --force to change it.
var LOCKED_BUTTON = 0

var MOUSE_BUTTON_LABELS = ["", "Left click", "Right click", "Middle click", "Back", "Forward"]

var SPECIAL_LABELS = {
  "doubleclick": "Double click",
  "wheel-left": "Scroll left",
  "wheel-right": "Scroll right",
  "wheel-up": "Scroll up",
  "wheel-down": "Scroll down",
  "resolution-cycle-up": "DPI cycle up",
  "resolution-cycle-down": "DPI cycle down",
  "resolution-up": "DPI up",
  "resolution-down": "DPI down",
  "resolution-alternate": "DPI shift (sniper)",
  "resolution-default": "Default DPI",
  "profile-cycle-up": "Profile cycle up",
  "profile-cycle-down": "Profile cycle down",
  "profile-up": "Next profile",
  "profile-down": "Previous profile",
  "second-mode": "G-Shift (hold)",
  "battery-level": "Show battery"
}

var MODIFIER_KEYS = {
  KEY_LEFTCTRL: "Ctrl", KEY_RIGHTCTRL: "Ctrl",
  KEY_LEFTSHIFT: "Shift", KEY_RIGHTSHIFT: "Shift",
  KEY_LEFTALT: "Alt", KEY_RIGHTALT: "AltGr",
  KEY_LEFTMETA: "Super", KEY_RIGHTMETA: "Super"
}

// Keys hypr/ghub.lua binds; matches SOFT_KEYS in bin/gctl. F20-F22 are left
// out because XKB maps them to mic mute and the touchpad toggles.
var SOFT_KEYS = ["f13", "f14", "f15", "f16", "f17", "f18", "f19", "f23", "f24"]

// Sentinel dropdown values: the button's current action when no preset
// matches it, and the free-form entry row.
var CURRENT = "current"
var CUSTOM = "custom"

function buttonName(index) {
  return BUTTON_NAMES[index] || "Button " + index
}

function keyLabel(name) {
  var n = String(name || "")
  if (MODIFIER_KEYS[n]) return MODIFIER_KEYS[n]
  n = n.replace(/^KEY_/, "")
  return n.length === 1 ? n : n.charAt(0) + n.slice(1).toLowerCase()
}

// "Ctrl+C" when a macro is exactly modifiers down, one key tapped,
// modifiers up in reverse; waits are ignored. Otherwise "".
function macroCombo(steps) {
  var keys = (steps || []).filter(function(s) { return s.wait === undefined })
  var mods = []
  var i = 0
  while (i < keys.length && keys[i].press && MODIFIER_KEYS[keys[i].press]) mods.push(keys[i++].press)
  if (i + 1 >= keys.length || !keys[i].press || keys[i + 1].release !== keys[i].press) return ""
  var key = keys[i].press
  i += 2
  for (var m = mods.length - 1; m >= 0; m--, i++)
    if (!keys[i] || keys[i].release !== mods[m]) return ""
  if (i !== keys.length) return ""
  return mods.map(keyLabel).concat([keyLabel(key)]).join("+")
}

function actionLabel(action) {
  if (!action) return ""
  switch (action.type) {
  case "none": return "Disabled"
  case "button": return MOUSE_BUTTON_LABELS[action.button] || "Mouse button " + action.button
  case "special": return SPECIAL_LABELS[action.special] || action.special
  case "key": return "Key: " + keyLabel(action.key)
  case "macro":
    if (!action.well_formed) return "G Hub macro (unreadable)"
    var combo = macroCombo(action.steps)
    return combo ? "Keys: " + combo : "Macro (" + action.steps.length + " steps)"
  }
  return action.type
}

// The gctl spec a preset would write for this action, so the dropdown can
// show it as selected. Macros have no preset and match CURRENT.
function actionSpec(action) {
  if (!action) return CURRENT
  switch (action.type) {
  case "none": return "none"
  case "button": return "button:" + action.button
  case "special": return "special:" + action.special
  case "key": return "key:" + String(action.key).replace(/^KEY_/, "").toLowerCase()
  }
  return CURRENT
}

function presetOptions() {
  var opts = []
  for (var b = 1; b < MOUSE_BUTTON_LABELS.length; b++)
    opts.push({ value: "button:" + b, label: MOUSE_BUTTON_LABELS[b], type: "button" })
  var specials = ["second-mode", "resolution-alternate", "resolution-up", "resolution-down",
                  "resolution-cycle-up", "resolution-default", "profile-cycle-up", "profile-cycle-down",
                  "wheel-left", "wheel-right", "doubleclick"]
  specials.forEach(function(s) { opts.push({ value: "special:" + s, label: SPECIAL_LABELS[s], type: "special" }) })
  SOFT_KEYS.forEach(function(k) {
    opts.push({ value: "key:" + k, label: "Key: " + k.toUpperCase() + " (software layer)", type: "key" })
  })
  opts.push({ value: "none", label: "Disabled", type: "none" })
  return opts
}

function actionOptions(button) {
  if (!button) return []
  var types = button.action_types || []
  var opts = presetOptions().filter(function(o) { return types.indexOf(o.type) !== -1 })
  var spec = actionSpec(button.action)
  var listed = opts.some(function(o) { return o.value === spec })
  if (!listed) opts.unshift({ value: spec === CURRENT ? CURRENT : spec, label: actionLabel(button.action) })
  if (types.indexOf("key") !== -1 || types.indexOf("macro") !== -1)
    opts.push({ value: CUSTOM, label: "Other key or combo…" })
  return opts.map(function(o) { return { value: o.value, label: o.label } })
}

// Free-form entry: "volumeup" -> key, "ctrl+shift+t" -> combo, and anything
// already prefixed (key:, combo:, macro:) passes through for gctl to check.
function customSpec(text) {
  var t = String(text || "").trim()
  if (!t) return ""
  if (/^(key|combo|macro):/i.test(t)) return t
  return t.indexOf("+") !== -1 ? "combo:" + t.toLowerCase() : "key:" + t.toLowerCase()
}

function buttonRows(profile) {
  if (!profile || !Array.isArray(profile.buttons)) return []
  return profile.buttons.map(function(b) {
    return {
      index: b.index,
      name: buttonName(b.index),
      label: actionLabel(b.action),
      spec: actionSpec(b.action),
      locked: b.index === LOCKED_BUTTON,
      unreadable: b.action.type === "macro" && !b.action.well_formed,
      options: actionOptions(b)
    }
  })
}

// ---------------------------------------------------------------- software layer

// Button names in the active profile that send this software key.
function buttonsOnKey(profile, key) {
  if (!profile || !Array.isArray(profile.buttons)) return []
  var keysym = "KEY_" + key.toUpperCase()
  return profile.buttons.filter(function(b) {
    return b.action.type === "key" && b.action.key === keysym
  }).map(function(b) { return buttonName(b.index) })
}

function keyCaption(profile, key) {
  var on = buttonsOnKey(profile, key)
  return key.toUpperCase() + (on.length ? " · " + on.join(", ") : " · not on a button")
}

// One row per software key that a button sends, minus the G-Shift key itself.
function softKeyRows(profile, layer) {
  if (!layer) return []
  return SOFT_KEYS.filter(function(k) {
    return k !== layer.gshift && buttonsOnKey(profile, k).length > 0
  }).map(function(k) {
    return {
      key: k,
      caption: keyCaption(profile, k),
      normal: (layer.keys || {})[k] || ""
    }
  })
}

function gshiftOptions(profile, layer) {
  var opts = [{ value: "none", label: "Off" }]
  SOFT_KEYS.forEach(function(k) {
    if (buttonsOnKey(profile, k).length > 0 || (layer && layer.gshift === k))
      opts.push({ value: k, label: keyCaption(profile, k) })
  })
  return opts
}

// ---------------------------------------------------------------- G-Shift

// "Same as normal" in the G-Shift dropdowns, i.e. no G-Shift action.
var SAME = "same"

// What gctl can do with G-Shift held; matches SHIFT_SPECIALS in bin/gctl.
var SHIFT_SPECIALS = ["doubleclick", "wheel-left", "wheel-right", "wheel-up", "wheel-down",
                      "resolution-up", "resolution-down", "resolution-cycle-up", "resolution-cycle-down",
                      "resolution-default", "profile-cycle-up", "profile-cycle-down"]

// Whether Hyprland sees the button press, which G-Shift needs to catch it.
// Matches button_event in bin/gctl.
function catchable(action) {
  if (!action) return false
  switch (action.type) {
  case "button": return true
  case "key": return true
  case "special": return ["wheel-left", "wheel-right", "wheel-up", "wheel-down"].indexOf(action.special) !== -1
  }
  return false
}

// A software key no button sends and with no macro, for a disabled button to
// send so G-Shift can catch it while it still does nothing normally.
function spareSoftKey(profile, layer) {
  var keys = layer.keys || {}
  for (var i = 0; i < SOFT_KEYS.length; i++) {
    var k = SOFT_KEYS[i]
    if (k !== layer.gshift && !keys[k] && buttonsOnKey(profile, k).length === 0) return k
  }
  return ""
}

function shiftLabel(spec) {
  var kind = String(spec).split(":")[0]
  if (spec === "none") return "Disabled"
  if (kind === "button") return actionLabel({ type: "button", button: Number(String(spec).slice(7)) })
  if (kind === "special") return SPECIAL_LABELS[String(spec).slice(8)] || spec
  return "Keys: " + spec
}

// The wheel isn't a ratbagd button; gctl takes these in place of a number.
var SHIFT_WHEEL = [{ value: "wheel-up", label: "Scroll up" }, { value: "wheel-down", label: "Scroll down" }]

// Keys common enough to pick from the list; anything else is "Other…".
var SHIFT_KEYS = [
  { value: "left", label: "Key: Left arrow" }, { value: "right", label: "Key: Right arrow" },
  { value: "up", label: "Key: Up arrow" }, { value: "down", label: "Key: Down arrow" },
  { value: "return", label: "Key: Enter" }, { value: "escape", label: "Key: Escape" },
  { value: "tab", label: "Key: Tab" }, { value: "backspace", label: "Key: Backspace" },
  { value: "delete", label: "Key: Delete" }
]

function shiftOptions(spec) {
  var opts = [{ value: SAME, label: "Same as normal" }]
  for (var b = 1; b < MOUSE_BUTTON_LABELS.length; b++)
    opts.push({ value: "button:" + b, label: MOUSE_BUTTON_LABELS[b] })
  SHIFT_SPECIALS.forEach(function(s) { opts.push({ value: "special:" + s, label: SPECIAL_LABELS[s] }) })
  opts = opts.concat(SHIFT_KEYS)
  opts.push({ value: "none", label: "Disabled" })
  if (spec !== SAME && !opts.some(function(o) { return o.value === spec }))
    opts.splice(1, 0, { value: spec, label: shiftLabel(spec) })
  opts.push({ value: CUSTOM, label: "Other key, combo or macro…" })
  return opts
}

// One row per button, then the scroll wheel's two directions: the G-Shift
// action, or a note when the button can't have one. Left click is included;
// it's only caught while G-Shift is held. A disabled button gets `setup`, the key it's moved to
// before its first G-Shift action.
function shiftRows(profile, layer) {
  if (!profile || !Array.isArray(profile.buttons) || !layer || !layer.gshift) return []
  var actions = (layer.shift_buttons || {})[String(profile.index)] || {}
  var gshiftKey = "KEY_" + layer.gshift.toUpperCase()
  var spare = spareSoftKey(profile, layer)
  return profile.buttons.map(function(b) {
    var spec = actions[String(b.index)] !== undefined ? actions[String(b.index)] : SAME
    var row = { index: b.index, name: buttonName(b.index), spec: spec, setup: "", note: "", options: [] }
    if (b.action.type === "key" && b.action.key === gshiftKey)
      row.note = "Holds G-Shift"
    else if (b.action.type === "none" && spare)
      row.setup = "key:" + spare
    else if (b.action.type === "none")
      row.note = "Disabled, and every software key is taken"
    else if (!catchable(b.action))
      row.note = actionLabel(b.action) + " · stays on the mouse"
    if (!row.note) row.options = shiftOptions(spec)
    return row
  }).concat(SHIFT_WHEEL.map(function(w) {
    var spec = actions[w.value] !== undefined ? actions[w.value] : SAME
    return { index: w.value, name: w.label, spec: spec, setup: "", note: "", options: shiftOptions(spec) }
  }))
}

// A queued gctl command whose last argument goes over stdin as "-".
// Macro steps can hold private text, and argv is readable by any local
// process (ps, /proc/<pid>/cmdline); stdin isn't.
function withStdin(args, input, rest) {
  return { args: args.concat(["-"], rest || []), input: input }
}

// gctl commands for picking `value` in a G-Shift row.
function shiftCommands(profile, row, value) {
  var p = ["--profile", String(profile.index)]
  if (value === SAME) return [["shift", "clear", String(row.index)].concat(p)]
  var cmds = []
  if (row.setup) cmds.push(["button", "set", String(row.index), row.setup].concat(p))
  cmds.push(withStdin(["shift", "set", String(row.index)], value, p))
  return cmds
}

// The Profiles tab's default-profile dropdown. "none" keeps whatever
// ratbagd last had active.
function defaultProfileValue(layer) {
  return layer && layer.default_profile !== null && layer.default_profile !== undefined
    ? String(layer.default_profile) : "none"
}

function defaultProfileOptions(status) {
  return [{ value: "none", label: "Last used" }].concat(enabledProfileOptions(status).map(function(o) {
    return { value: o.value, label: "Profile " + o.label + (o.tooltip !== "Profile " + o.label ? " · " + o.tooltip : "") }
  }))
}

function enabledProfileOptions(status) {
  if (!status || !Array.isArray(status.profiles)) return []
  return status.profiles.filter(function(p) { return p.enabled }).map(function(p) {
    return { value: String(p.index), label: String(p.index + 1), tooltip: profileLabel(p) }
  })
}

function fallbackOptions(status) {
  return [{ value: "none", label: "Off", tooltip: "Leave the profile alone" }].concat(enabledProfileOptions(status))
}

function appRows(layer) {
  if (!layer || !layer.apps) return []
  return Object.keys(layer.apps).sort().map(function(cls) {
    return { cls: cls, profile: String(layer.apps[cls]) }
  })
}

// Open windows' classes (from `hyprctl clients -j`) that don't have a rule yet.
var ADD_APP = ""

function clientOptions(clientsJson, layer) {
  var clients = []
  try { clients = JSON.parse(String(clientsJson || "[]")) } catch (e) { clients = [] }
  var taken = (layer && layer.apps) || {}
  var seen = {}
  var classes = []
  clients.forEach(function(c) {
    var cls = String((c && c.class) || "").toLowerCase()
    if (cls && !seen[cls] && !Object.prototype.hasOwnProperty.call(taken, cls)) { seen[cls] = true; classes.push(cls) }
  })
  classes.sort()
  return [{ value: ADD_APP, label: classes.length ? "Add an open app…" : "No other open apps" }]
    .concat(classes.map(function(c) { return { value: c, label: c } }))
}

// ---------------------------------------------------------------- low battery

// The kernel reports Charging/Full while plugged in; anything else counts as
// draining (including Unknown, which the receiver reports between updates).
function isLow(battery, threshold) {
  if (!battery || typeof battery.percent !== "number" || !(threshold > 0)) return false
  if (battery.status === "Charging" || battery.status === "Full") return false
  return battery.percent <= threshold
}

// Once per discharge, like Omarchy's laptop warning: the flag clears when the
// battery is back above the threshold or charging. A missing reading (mouse
// off, receiver unplugged) leaves the flag alone.
function lowBatteryCheck(battery, threshold, notified) {
  if (!battery || typeof battery.percent !== "number") return { notify: false, notified: notified }
  if (!isLow(battery, threshold)) return { notify: false, notified: false }
  return { notify: !notified, notified: true }
}

function lowBatteryMessage(battery) {
  return "G502 X is down to " + batteryLabel(battery)
}
