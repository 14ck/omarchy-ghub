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

local function run(args)
  hl.exec_cmd(quote(gctl) .. " " .. args)
end

-- G-Shift. While its key is down Hyprland sits in a submap holding a bind for
-- each button with a G-Shift action in the active profile (plus the other
-- software keys, so their macros still run). Buttons without one aren't bound
-- and work as usual. gctl works the binds out from ratbagd and pushes them
-- with `hyprctl eval 'ghub_shift{...}'` whenever the config, a button or the
-- profile changes.
--
-- Each distinct set of binds gets its own submap, made once and reused when
-- the same set comes back. Binds are never removed: hl.unbind and
-- Keybind:remove drop the key from every submap (taking the G-Shift key's own
-- bind with it), and Keybind:set_enabled crashed Hyprland 0.56.2.
local SUBMAP = "ghub-shift"
-- gctl's clicks come from this uinput device; skipping it stops a shifted
-- click from setting off another button's shifted action.
local not_virtual = { inclusive = false, list = { "ghub-virtual" } }
local shift = { gshift = nil, submap = nil, made = {}, count = 0, scroll = nil }

-- The wheel doesn't scroll while G-Shift is held. Binding it isn't enough:
-- after a scroll bind fires, Hyprland passes the rest of the notch's
-- hi-res events (binds.scroll_event_delay) to the window, and unbound
-- directions always go through. So the mouse scroll factor drops to 0 for
-- the duration; Hyprland matches scroll binds before scaling, so they still
-- fire. The touchpad has its own factor.
local function enter_shift(submap)
  if shift.scroll == nil then shift.scroll = hl.get_config("input.scroll_factor") end
  hl.config({ input = { scroll_factor = 0 } })
  hl.dispatch(hl.dsp.submap(submap))
end

local function leave_shift()
  hl.dispatch(hl.dsp.submap("reset"))
  if shift.scroll ~= nil then
    hl.config({ input = { scroll_factor = shift.scroll } })
    shift.scroll = nil
  end
end

function ghub_shift(state)
  local name = nil
  if state.gshift then
    local sig = state.gshift
    for _, bind in ipairs(state.binds) do sig = sig .. "|" .. bind[1] .. "=" .. bind[2] end
    name = shift.made[sig]
    if not name then
      shift.count = shift.count + 1
      name = SUBMAP .. "-" .. shift.count
      hl.define_submap(name, function()
        for _, bind in ipairs(state.binds) do
          local args = bind[2]
          hl.bind(bind[1], function() run(args) end, { device = not_virtual })
        end
      end)
      shift.made[sig] = name
    end
  end
  shift.gshift, shift.submap = state.gshift, name
  -- Held right now (the push on each G-Shift press lands here): move to the new set.
  local current = hl.get_current_submap()
  if current:sub(1, #SUBMAP) == SUBMAP and current ~= name then
    if name then hl.dispatch(hl.dsp.submap(name)) else leave_shift() end
  end
end

for name, code in pairs(keys) do
  o.bind("code:" .. code, "G502 " .. name:upper(), function()
    if shift.gshift == "code:" .. code then
      enter_shift(shift.submap)
      -- Catches a profile changed on the mouse itself since the last push.
      run("gshift sync")
      return
    end
    run("macro run " .. name)
  end)
end

-- Leaving G-Shift. Not a release bind: Hyprland forgets a held key when any
-- input device goes away, and every shifted action removes one (wtype's
-- virtual keyboard, gctl's uinput mouse), so the release bind never fired
-- and G-Shift stuck on until the next tap. The raw key event still arrives.
hl.on("input.keyboard.key", function(keycode, _, state)
  if state == 0 and shift.gshift == "code:" .. keycode
      and hl.get_current_submap():sub(1, #SUBMAP) == SUBMAP then
    leave_shift()
  end
end)

-- At login, put the mouse back on the profile ratbagd reports: after a cold
-- boot it can wake up on another one. That also pushes the G-Shift binds. A
-- reload only drops the pushed binds, so it just asks for them again.
hl.on("hyprland.start", function() run("profile resync") end)
hl.on("config.reloaded", function() run("gshift sync") end)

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
    run("app focus " .. quote(class))
  end, { timeout = 400, type = "oneshot" })
end)
