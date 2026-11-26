# G502 X for Omarchy

An Omarchy bar widget for the Logitech G502 X Lightspeed (`046d:409f`, through
the `046d:c547` receiver). It puts the mouse battery in the bar, and its popup
edits the active onboard profile: DPI stages, default stage, button
actions, report rate, profile slot and name. Everything is written to the mouse's own memory
through libratbag, so it applies on any computer.

The plan this follows lives in the dotfiles repo
(`omarchy-simplj/plans/g502-plugin.md`).

## Install

```
sudo pacman -S libratbag
sudo systemctl enable --now ratbagd
ln -s ~/Projects/omarchy-g502 ~/.config/omarchy/plugins/io.github.simplj.g502
```

Then add `{ "id": "io.github.simplj.g502" }` to a section of `bar.layout`
in `~/.config/omarchy/shell.json`. The shell picks it up without a restart.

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

## Opening the panel

Click the icon, or use `omarchy-shell g502 toggle`. To open a given tab,
for example from a keybind, run `omarchy-shell g502 tab dpi|buttons|profiles`.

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

F13–F24 are offered for every button. Nothing uses them yet; the
software layer (macros, G-Shift, per-app profiles) will.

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
| Software macros, G-Shift layer, per-app profiles | planned |
| Low-battery notification | planned |
| RGB | not possible (the LS model has no LEDs) |
| Firmware updates, G Hub cloud profiles | not possible |
