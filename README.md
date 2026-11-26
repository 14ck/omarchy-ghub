# G502 X for Omarchy

An Omarchy bar widget for the Logitech G502 X Lightspeed (`046d:409f`, through
the `046d:c547` receiver). It puts the mouse battery in the bar, and its popup
edits the active onboard profile: DPI stages, default stage, button
actions, report rate, profile slot and name. Everything is written to the mouse's own memory
through libratbag, so it applies on any computer.

On top of that there is a software layer for things the mouse can't store:
macros that type text or run commands, a held G-Shift layer, and switching
the onboard profile per app.

The plan this follows lives in the dotfiles repo
(`omarchy-simplj/plans/ghub-plugin.md`).

## Install

```
sudo pacman -S libratbag
sudo systemctl enable --now ratbagd
ln -s ~/Projects/omarchy-ghub ~/.config/omarchy/plugins/io.github.simplj.ghub
```

Then add `{ "id": "io.github.simplj.ghub" }` to a section of `bar.layout`
in `~/.config/omarchy/shell.json`. The shell picks it up without a restart.

For the software layer, load the Hyprland module at the end of
`~/.config/hypr/bindings.lua` (Hyprland 0.56 Lua config). The software
layer also needs `wtype`, which Omarchy ships.

```lua
do
  local path = os.getenv("HOME") .. "/.config/omarchy/plugins/io.github.simplj.ghub/hypr/ghub.lua"
  local file = io.open(path, "r")
  if file then
    file:close()
    local ok, err = pcall(dofile, path)
    if not ok then print("ghub.lua: " .. tostring(err)) end
  end
end
```

**The libratbag device file needs a patch.** libratbag 0.18 only matches this
mouse's wired id, so ratbagd can't see it through the receiver. Edit
`/usr/share/libratbag/logitech-g502-x-wireless.device` as root to:

```ini
[Device]
Name=Logitech G502 X Wireless
DeviceMatch=usb:046d:c098;usb:046d:409f
DeviceType=mouse
Driver=hidpp20

[Driver/hidpp20]
DeviceIndex=1
```

then `sudo systemctl restart ratbagd`. A libratbag upgrade overwrites this
file without a `.pacnew`, so check `bin/gctl status` after upgrades.

## gctl

`bin/gctl` is the CLI behind the panel, and it works on its own. Every
command prints one JSON object. Write commands commit to the mouse and
print the new status. `bin/gctl --help` lists the commands and the
button-action syntax.

```
bin/gctl status
bin/gctl battery
bin/gctl dpi set 0 800
bin/gctl profile use 1
bin/gctl button set 9 combo:ctrl+c --profile 1
```

## Low battery

When the mouse drops to the **Low battery warning at (%)** setting
(default 15, 0 turns it off), you get one critical notification per
discharge and the bar icon turns the theme's urgent color. The warning
resets once the mouse is charging or back above the threshold, and the
mouse being off doesn't count as either. Only the first bar sends the
notification, so you don't get one per monitor. Your `battery-low.d`
hooks aren't run; those are for the laptop battery.

The battery is read from sysfs once a minute, which is about as often as
the kernel updates it.

## Opening the panel

Click the icon, or use `omarchy-shell ghub toggle`. To open a given tab,
for example from a keybind, run
`omarchy-shell ghub tab dpi|buttons|macros|apps|profiles`.

## Buttons

| Index | Button |
|---|---|
| 0–2 | Left, right, middle click |
| 3 / 5 | Back (G4) / Forward (G5), on the thumb |
| 4 | DPI shift / sniper (G6), on the thumb |
| 6 / 7 | Wheel tilt left / right |
| 8 | Top (G9), behind the wheel |
| 9 / 10 | DPI up (G8) / DPI down (G7) |

The names come from the factory layout an unused profile still holds.
Left click can't be changed from the panel, and `gctl` needs `--force`
for it.

## Software layer

**Macros.** Set a button to one of F13–F19, F23 or F24 on the Buttons
tab, then give that key a macro on the Macros tab. Steps are written on
one line and typed with `wtype`:

| Step | Example |
|---|---|
| Key or combo | `ctrl+c`, `super+shift+s`, `return`, `volumeup`, or any XKB keysym (`XF86AudioPlay`) |
| Type text | `text:"hello world"` |
| Wait | `250ms` (up to 10 s) |
| Run a command | `exec:"notify-send hi"` |

F20–F22 are left out because XKB maps them to mic mute and the touchpad
toggles, which Omarchy binds.

**G-Shift.** Pick one of those keys as the G-Shift key. While its button
is held, the other keys run their "With G-Shift held" macro instead. The
mouse also has its own hardware G-Shift (`second-mode`), which G Hub put
on the sniper button. libratbag can't edit that shifted layer, which is
why this one exists.

**Per-app profiles.** On the Apps tab, add a rule from the list of open
apps and pick an onboard profile. Focusing that app switches the mouse to
it. The optional fallback profile covers every other app. Focus changes
are debounced by 400 ms, and a switch only happens when the profile
actually differs. Without any rules or a fallback, ratbagd isn't touched.

**How it fits together.** `hypr/ghub.lua` binds the nine keys by key code
(XKB gives most of them other names, like XF86Tools). On a press it runs
`gctl macro run <key> --held <other keys>`. It also hooks `window.active`
to run `gctl app focus <class>`. Everything else is in
`~/.config/omarchy/ghub/config.json`, which the panel and `gctl macro`,
`gctl gshift` and `gctl app` edit. Errors from button presses and focus
changes show up as notifications, since nothing reads their output.

## Developing

The shell watches `~/.config/omarchy/plugins` with `inotifywait -r`,
which doesn't follow the symlink into this repo. Even a forced reload
keeps the old compiled QML. After editing QML or JS, run
`bin/dev-reload`. It clears Quickshell's QML cache and restarts the
shell, so the bar blinks once.

## Tests

```
python3 -m unittest discover -s tests
deno run --allow-read tests/model.test.js
```

Both run against `tests/fixtures/`, a real snapshot of the mouse, so no
hardware is needed. If `build_status` changes, regenerate `status.json` from
`snapshot.json` (a test fails until you do).

## Feature matrix

| Feature | Status |
|---|---|
| Battery in the bar | done |
| DPI stages, active and default stage | done |
| Report rate | done |
| Switch, enable and rename onboard profiles | done |
| Button remapping: mouse buttons, specials, keys, combos | done |
| Software macros (keys, text, waits, commands) | done |
| Software G-Shift layer | done |
| Per-app onboard profiles | done |
| Low-battery notification and urgent icon | done |
| RGB | not possible (the LS model has no LEDs) |
| Firmware updates, G Hub cloud profiles | not possible |
