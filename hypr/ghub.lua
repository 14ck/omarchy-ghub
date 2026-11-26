-- G502 X software layer. Loaded from ~/.config/hypr/bindings.lua; the same
-- file for every config, since gctl reads ~/.config/omarchy/ghub/config.json
-- on each call to decide what to do.
--
-- Buttons set to F13-F19/F23/F24 in the panel's Buttons tab arrive here. They
-- are bound by key code because XKB names most of them something else
-- (XF86Tools, XF86Launch5...). F20-F22 are left alone: XKB maps them to mic
-- mute and the touchpad toggles, which Omarchy binds.

local plugin = (os.getenv("HOME") or "") .. "/.config/omarchy/plugins/io.github.simplj.ghub"
local gctl = plugin .. "/bin/gctl"

-- Software key -> XKB keycode (evdev code + 8).
local keys = {
  f13 = 191, f14 = 192, f15 = 193, f16 = 194, f17 = 195,
  f18 = 196, f19 = 197, f23 = 201, f24 = 202,
}

local function quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Which software keys are down right now. gctl gets the others with every
-- press, so a held G-Shift key can switch the press to its shifted macro.
local held = {}

for name, code in pairs(keys) do
  o.bind("code:" .. code, "G502 " .. name:upper(), function()
    local others = {}
    for k in pairs(held) do
      if k ~= name then others[#others + 1] = k end
    end
    held[name] = true
    local cmd = quote(gctl) .. " macro run " .. name
    if #others > 0 then cmd = cmd .. " --held " .. table.concat(others, ",") end
    hl.exec_cmd(cmd)
  end)
  o.bind("code:" .. code, "G502 " .. name:upper() .. " released", function()
    held[name] = nil
  end, { release = true })
end

-- Per-app profiles. Focus changes are debounced so alt-tabbing through
-- windows doesn't write each one's profile to the mouse, and a class is only
-- sent once until another one takes over. gctl exits without touching
-- ratbagd when no rule or fallback applies.
local last_class = nil
local generation = 0

hl.on("window.active", function()
  generation = generation + 1
  local mine = generation
  hl.timer(function()
    if mine ~= generation then return end
    local win = hl.get_active_window()
    local class = win and win.class or ""
    if class == "" or class == last_class then return end
    last_class = class
    hl.exec_cmd(quote(gctl) .. " app focus " .. quote(class))
  end, { timeout = 400, type = "oneshot" })
end)
