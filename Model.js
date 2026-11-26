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

function barText(battery, showPercent) {
  var label = showPercent ? batteryLabel(battery) : ""
  return label ? MOUSE_ICON + " " + label : MOUSE_ICON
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
