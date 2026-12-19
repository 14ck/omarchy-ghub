# Run with: python3 -m unittest discover -s tests
# gctl has no .py extension, so it is loaded from its path. The fixture is a
# real `gctl debug-snapshot` of the G502 X LS taken on 2026-11-25 (profile 1
# active, the G Hub macros on profile 0 included as-is).

import copy
import importlib.machinery
import importlib.util
import json
import pathlib
import io
import tempfile
import sys
import unittest
import unittest.mock

sys.dont_write_bytecode = True

HERE = pathlib.Path(__file__).resolve().parent
loader = importlib.machinery.SourceFileLoader("gctl", str(HERE.parent / "bin" / "gctl"))
spec = importlib.util.spec_from_loader("gctl", loader)
gctl = importlib.util.module_from_spec(spec)
loader.exec_module(gctl)

SNAPSHOT = json.loads((HERE / "fixtures" / "snapshot.json").read_text())


class FakeRatbagd:
    """Serves the fixture over the same interface as gctl.Ratbagd and records writes."""

    def __init__(self, snap=SNAPSHOT):
        self.snap = copy.deepcopy(snap)
        self.objects = {self.snap["device"]["_path"]: self.snap["device"]}
        for p in self.snap["profiles"]:
            self.objects[p["_path"]] = p
            for item in p["resolutions"] + p["buttons"]:
                self.objects[item["_path"]] = item
        self.writes = []

    def props(self, path, iface):
        if iface == "Manager":
            return {"Devices": [self.snap["device"]["_path"]]}
        obj = self.objects[path]
        return {k: v for k, v in obj.items() if k not in ("_path", "resolutions", "buttons")}

    def set(self, path, iface, prop, signature, value):
        self.writes.append(("set", path, prop, value))
        self.objects[path][prop] = value

    def set_mapping(self, path, kind, value):
        self.writes.append(("mapping", path, kind, value))
        self.objects[path]["Mapping"] = [kind, value]

    def set_resolution(self, path, dpi, separate_axes):
        self.writes.append(("resolution", path, dpi))
        self.objects[path]["Resolution"] = [dpi, dpi] if separate_axes else dpi

    def method(self, path, iface, name):
        self.writes.append(("call", path, name))
        if name == "SetActive" and iface == "Profile":
            for p in self.snap["profiles"]:
                p["IsActive"] = p["_path"] == path
        if name == "SetActive" and iface == "Resolution":
            for p in self.snap["profiles"]:
                for r in p["resolutions"]:
                    if r["_path"].rsplit("/", 1)[0] == path.rsplit("/", 1)[0]:
                        r["IsActive"] = r["_path"] == path
        return 0


# Hyprland-started commands report errors with notify-send; keep tests quiet.
gctl.notify = lambda message: None


def run(argv, rb=None):
    rb = rb or FakeRatbagd()
    with tempfile.TemporaryDirectory() as empty:
        config = pathlib.Path(empty, "config.json")
        return gctl.run(argv, lambda: rb, battery_root=empty, config_path=str(config)), rb


def committed(rb):
    return rb.writes and rb.writes[-1][2] == "Commit"


class Status(unittest.TestCase):
    def setUp(self):
        self.s, _ = run(["status"])

    def test_device(self):
        self.assertTrue(self.s["ok"])
        self.assertEqual(self.s["device"]["model"], "usb:046d:409f:0")
        self.assertEqual(self.s["active_profile"], 1)
        self.assertIsNone(self.s["battery"])

    def test_profiles(self):
        self.assertEqual(len(self.s["profiles"]), 5)
        self.assertEqual([p["enabled"] for p in self.s["profiles"]], [True, True, False, False, False])
        p1 = self.s["profiles"][1]
        self.assertEqual(p1["report_rates"], [125, 250, 500, 1000])
        self.assertEqual([r["dpi"] for r in p1["resolutions"]], [800, 1400, 1650, 3200, 3600])
        self.assertEqual([r["index"] for r in p1["resolutions"] if r["active"]], [2])
        self.assertEqual(p1["dpi_values"][0], 100)
        self.assertEqual(p1["dpi_values"][-1], 25500)

    def test_buttons(self):
        b = self.s["profiles"][0]["buttons"]
        self.assertEqual(len(b), 11)
        self.assertEqual(b[0]["action"], {"type": "button", "button": 1})
        self.assertEqual(b[4]["action"], {"type": "special", "special": "second-mode"})
        self.assertEqual(b[8]["action"], {"type": "special", "special": "profile-cycle-up"})
        self.assertEqual(b[0]["action_types"], ["none", "button", "special", "key", "macro"])

    def test_macros(self):
        b = self.s["profiles"][0]["buttons"]
        self.assertTrue(b[9]["action"]["well_formed"])
        self.assertEqual(b[9]["action"]["steps"], [
            {"press": "KEY_LEFTCTRL"}, {"press": "KEY_C"}, {"release": "KEY_C"}, {"release": "KEY_LEFTCTRL"}])
        # Imported from G Hub: releases C and LEFTMETA without pressing them.
        self.assertFalse(b[3]["action"]["well_formed"])
        # Never releases H or LEFTMETA.
        self.assertFalse(self.s["profiles"][1]["buttons"][10]["action"]["well_formed"])


class Battery(unittest.TestCase):
    def test_prefers_the_g502(self):
        with tempfile.TemporaryDirectory() as root:
            for name, model, cap in [("hidpp_battery_0", "MX Keys", "90"), ("hidpp_battery_1", "G502 X LIGHTSPEED", "43")]:
                d = pathlib.Path(root, name)
                d.mkdir()
                (d / "model_name").write_text(model + "\n")
                (d / "capacity").write_text(cap + "\n")
                (d / "status").write_text("Discharging\n")
            self.assertEqual(gctl.read_battery(root), {"percent": 43, "status": "Discharging"})
            # Off but still registered through the receiver.
            pathlib.Path(root, "hidpp_battery_1", "online").write_text("0\n")
            self.assertEqual(gctl.read_battery(root)["percent"], 90)

    def test_battery_command_skips_ratbagd(self):
        def no_ratbagd():
            raise AssertionError("battery must not touch ratbagd")
        with tempfile.TemporaryDirectory() as empty:
            self.assertEqual(gctl.run(["battery"], no_ratbagd, battery_root=empty), {"ok": True, "battery": None})


class Actions(unittest.TestCase):
    P, R, W = gctl.MACRO_PRESS, gctl.MACRO_RELEASE, gctl.MACRO_WAIT

    def test_simple(self):
        self.assertEqual(gctl.parse_action("none"), (gctl.ACTION_NONE, 0))
        self.assertEqual(gctl.parse_action("button:4"), (gctl.ACTION_BUTTON, 4))
        self.assertEqual(gctl.parse_action("special:second-mode"), (gctl.ACTION_SPECIAL, (1 << 30) + 17))
        self.assertEqual(gctl.parse_action("key:f13"), (gctl.ACTION_KEY, 183))
        self.assertEqual(gctl.parse_action("key:KEY_VOLUMEUP"), (gctl.ACTION_KEY, 115))

    def test_combo(self):
        kind, steps = gctl.parse_action("combo:ctrl+shift+t")
        self.assertEqual(kind, gctl.ACTION_MACRO)
        self.assertEqual(steps, [(self.P, 29), (self.P, 42), (self.P, 20), (self.R, 20), (self.R, 42), (self.R, 29)])
        self.assertTrue(gctl.decode_macro(steps)["well_formed"])

    def test_macro(self):
        _, steps = gctl.parse_action("macro:+ctrl c 50ms -ctrl")
        self.assertEqual(steps, [(self.P, 29), (self.P, 46), (self.R, 46), (self.W, 50), (self.R, 29)])

    def test_round_trip(self):
        for spec in ["special:profile-cycle-up", "key:f24", "button:2"]:
            decoded = gctl.decode_mapping(gctl.parse_action(spec))
            self.assertEqual(decoded["type"], spec.split(":")[0])

    def test_errors(self):
        for bad in ["key:notakey", "special:warp-drive", "button:0", "button:x", "teleport:1", "key", "macro:"]:
            with self.assertRaises(gctl.GctlError, msg=bad):
                gctl.parse_action(bad)


class Writes(unittest.TestCase):
    def test_profile_use(self):
        s, rb = run(["profile", "use", "0"])
        self.assertEqual(s["active_profile"], 0)
        self.assertTrue(committed(rb))

    def test_disabled_profile_refused(self):
        with self.assertRaises(gctl.GctlError):
            run(["profile", "use", "3"])

    def test_active_profile_cant_be_disabled(self):
        with self.assertRaises(gctl.GctlError):
            run(["profile", "disable", "1"])

    def test_profile_enable_and_rename(self):
        s, _ = run(["profile", "enable", "2"])
        self.assertTrue(s["profiles"][2]["enabled"])
        s, _ = run(["profile", "rename", "0", "Work"])
        self.assertEqual(s["profiles"][0]["name"], "Work")

    def test_dpi_set_defaults_to_active_profile(self):
        s, rb = run(["dpi", "set", "0", "900"])
        self.assertEqual(s["profiles"][1]["resolutions"][0]["dpi"], 900)
        self.assertEqual(s["profiles"][0]["resolutions"][0]["dpi"], 800)
        self.assertTrue(committed(rb))

    def test_dpi_set_other_profile(self):
        s, _ = run(["dpi", "set", "4", "25500", "--profile", "0"])
        self.assertEqual(s["profiles"][0]["resolutions"][4]["dpi"], 25500)

    def test_dpi_unsupported_value_suggests_nearest(self):
        with self.assertRaisesRegex(gctl.GctlError, "nearest: 2600"):
            run(["dpi", "set", "0", "2650"])

    def test_dpi_use(self):
        s, _ = run(["dpi", "use", "4"])
        self.assertEqual([r["index"] for r in s["profiles"][1]["resolutions"] if r["active"]], [4])

    def test_bad_indexes(self):
        for argv in (["dpi", "set", "5", "800"], ["button", "set", "11", "none"], ["profile", "use", "9"]):
            with self.assertRaises(gctl.GctlError, msg=argv):
                run(argv)

    def test_rate(self):
        s, _ = run(["rate", "set", "500"])
        self.assertEqual(s["profiles"][1]["report_rate"], 500)
        with self.assertRaises(gctl.GctlError):
            run(["rate", "set", "2000"])

    def test_button_set(self):
        s, rb = run(["button", "set", "9", "key:f13", "--profile", "1"])
        self.assertEqual(s["profiles"][1]["buttons"][9]["action"], {"type": "key", "key": "KEY_F13"})
        self.assertEqual(rb.writes[0][0], "mapping")
        self.assertTrue(committed(rb))

    def test_button_combo(self):
        s, _ = run(["button", "set", "3", "combo:ctrl+c"])
        action = s["profiles"][1]["buttons"][3]["action"]
        self.assertEqual(action["type"], "macro")
        self.assertTrue(action["well_formed"])

    def test_left_click_needs_force(self):
        with self.assertRaisesRegex(gctl.GctlError, "--force"):
            run(["button", "set", "0", "key:f13"])
        run(["button", "set", "0", "button:1"])
        s, _ = run(["button", "set", "0", "button:2", "--force"])
        self.assertEqual(s["profiles"][1]["buttons"][0]["action"], {"type": "button", "button": 2})

    def test_failed_validation_writes_nothing(self):
        rb = FakeRatbagd()
        with self.assertRaises(gctl.GctlError):
            run(["button", "set", "3", "key:nope"], rb)
        self.assertEqual(rb.writes, [])


class Fixtures(unittest.TestCase):
    def test_status_fixture_matches_snapshot(self):
        # tests/model.test.js reads status.json; regenerate it from
        # snapshot.json whenever build_status changes.
        expected = json.loads((HERE / "fixtures" / "status.json").read_text())
        self.assertEqual(gctl.build_status(copy.deepcopy(SNAPSHOT), None), expected)


class Steps(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(gctl.parse_steps('ctrl+c text:"hi there" 50ms exec:"notify-send x" return'), [
            {"mods": ["ctrl"], "key": "c"}, {"text": "hi there"}, {"wait": 50},
            {"exec": "notify-send x"}, {"mods": [], "key": "return"}])
        self.assertEqual(gctl.parse_steps("super+shift+S")[0], {"mods": ["logo", "shift"], "key": "S"})

    def test_parse_errors(self):
        for bad in ["", "hyper+c", "ctrl+", 'text:"unclosed', "text:", "exec:", "99999ms", "ctrl+c!x"]:
            with self.assertRaises(gctl.GctlError, msg=bad):
                gctl.parse_steps(bad)

    def test_plan_groups_keys_and_waits(self):
        e = gctl.ecodes
        plan = gctl.step_plan(gctl.parse_steps("ctrl+shift+t 50ms super+Return volumeup 20ms a"))
        self.assertEqual(plan, [
            ("keys", [("combo", [e.KEY_LEFTCTRL, e.KEY_LEFTSHIFT, e.KEY_T]), ("wait", 50),
                      ("combo", [e.KEY_LEFTMETA, e.KEY_ENTER])]),
            ("wtype", ["wtype", "-k", "XF86AudioRaiseVolume", "-s", "20", "a"], None)])

    def test_combos_use_real_keycodes(self):
        # Omarchy binds SUPER+1..0 by keycode, which wtype's keymap doesn't match.
        e = gctl.ecodes
        self.assertEqual(gctl.step_plan(gctl.parse_steps("super+2")),
                         [("keys", [("combo", [e.KEY_LEFTMETA, e.KEY_2])])])
        self.assertEqual(gctl.step_plan(gctl.parse_steps("super+shift+S")),
                         [("keys", [("combo", [e.KEY_LEFTMETA, e.KEY_LEFTSHIFT, e.KEY_S])])])
        # No uinput key for a raw keysym, so it stays on wtype.
        self.assertEqual(gctl.step_plan(gctl.parse_steps("ctrl+XF86AudioPlay")),
                         [("wtype", ["wtype", "-M", "ctrl", "-k", "XF86AudioPlay", "-m", "ctrl"], None)])

    def test_leading_wait_sleeps(self):
        self.assertEqual(gctl.step_plan(gctl.parse_steps("100ms a")),
                         [("wait", 100), ("wtype", ["wtype", "a"], None)])

    def test_plan_text_and_exec_break_the_group(self):
        plan = gctl.step_plan(gctl.parse_steps('a text:"-x" exec:"true" KP_Enter'))
        self.assertEqual(plan, [
            ("wtype", ["wtype", "a"], None),
            ("wtype", ["wtype", "-"], "-x"),
            ("exec", "true"),
            ("wtype", ["wtype", "-k", "KP_Enter"], None)])


class Layer(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.config = str(pathlib.Path(self.dir.name, "ghub", "config.json"))
        self.ran = []
        self.pushed = []
        self.rb = FakeRatbagd()
        self.ratbagd_used = False

    def tearDown(self):
        self.dir.cleanup()

    def factory(self):
        self.ratbagd_used = True
        return self.rb

    def gctl(self, *argv, stdin=None):
        return gctl.run(list(argv), self.factory, battery_root=self.dir.name,
                        config_path=self.config, runner=self.ran.append, hypr=self.pushed.append,
                        stdin=io.StringIO(stdin) if stdin is not None else None)

    def test_empty_layer(self):
        layer = self.gctl("layer")["layer"]
        self.assertEqual((layer["gshift"], layer["keys"], layer["apps"]), (None, {}, {}))
        self.assertEqual(layer["software_keys"], ["f13", "f14", "f15", "f16", "f17", "f18", "f19", "f23", "f24"])
        self.assertFalse(self.ratbagd_used)

    def test_macro_set_persists_and_clears(self):
        self.gctl("macro", "set", "F13", "ctrl+c")
        self.gctl("macro", "set", "f14", "ctrl+v")
        saved = json.loads(pathlib.Path(self.config).read_text())
        self.assertEqual(saved["keys"], {"f13": "ctrl+c", "f14": "ctrl+v"})
        layer = self.gctl("macro", "clear", "f13")["layer"]
        self.assertEqual(layer["keys"], {"f14": "ctrl+v"})

    def test_macro_steps_from_stdin(self):
        # The panel pipes steps in, so private text stays out of argv.
        layer = self.gctl("macro", "set", "f13", "-", stdin='text:"hunter 2" return\n')["layer"]
        self.assertEqual(layer["keys"], {"f13": 'text:"hunter 2" return'})
        with self.assertRaisesRegex(gctl.GctlError, "needs steps"):
            self.gctl("macro", "set", "f14", "-", stdin="  \n")

    def test_shift_action_from_stdin(self):
        layer = self.gctl("shift", "set", "3", "-", "--profile", "0", stdin='text:"secret"')["layer"]
        self.assertEqual(layer["shift_buttons"]["0"]["3"], 'text:"secret"')

    def test_bad_macro_isnt_saved(self):
        for argv in (["macro", "set", "f13", "hyper+x"], ["macro", "set", "f20", "ctrl+c"], ["macro", "set", "f13"]):
            with self.assertRaises(gctl.GctlError, msg=argv):
                self.gctl(*argv)
        self.assertFalse(pathlib.Path(self.config).exists())

    def test_macro_run(self):
        self.gctl("macro", "set", "f13", "ctrl+c")
        self.gctl("macro", "set", "f24", "ctrl+v")
        self.gctl("gshift", "set", "f24")
        self.ratbagd_used = False
        self.assertEqual(self.gctl("macro", "run", "f13")["ran"], "ctrl+c")
        self.assertEqual(self.ran, [[("keys", [("combo", [gctl.ecodes.KEY_LEFTCTRL, gctl.ecodes.KEY_C])])]])
        # The shift key itself does nothing; an unbound key does nothing.
        self.assertIsNone(self.gctl("macro", "run", "f24")["ran"])
        self.assertIsNone(self.gctl("macro", "run", "f14")["ran"])
        self.assertEqual(len(self.ran), 1)
        self.assertFalse(self.ratbagd_used)

    def test_gshift_validation(self):
        with self.assertRaises(gctl.GctlError):
            self.gctl("gshift", "set", "f21")
        self.gctl("gshift", "set", "f24")
        self.assertIsNone(self.gctl("gshift", "set", "none")["layer"]["gshift"])

    def test_app_rules(self):
        self.gctl("app", "set", "Steam", "0")
        layer = self.gctl("app", "fallback", "1")["layer"]
        self.assertEqual((layer["apps"], layer["fallback_profile"]), ({"steam": 0}, 1))
        self.assertEqual(self.gctl("app", "clear", "STEAM")["layer"]["apps"], {})
        self.assertIsNone(self.gctl("app", "fallback", "none")["layer"]["fallback_profile"])
        for argv in (["app", "set", "steam"], ["app", "set", "steam", "x"], ["app", "set", "steam", "none"]):
            with self.assertRaises(gctl.GctlError, msg=argv):
                self.gctl(*argv)

    def test_focus_without_rules_skips_ratbagd(self):
        self.assertEqual(self.gctl("app", "focus", "kitty"), {"ok": True, "profile": None})
        self.assertFalse(self.ratbagd_used)

    def test_focus_switches_only_when_needed(self):
        self.gctl("app", "set", "steam", "0")
        self.gctl("app", "fallback", "1")
        self.assertEqual(self.gctl("app", "focus", "Steam")["changed"], True)
        self.assertEqual([w[2] for w in self.rb.writes], ["SetActive", "Commit"])
        self.assertEqual(self.gctl("app", "focus", "steam")["changed"], False)
        self.assertEqual(self.gctl("app", "focus", "kitty"), {"ok": True, "profile": 1, "changed": True})
        self.assertEqual(len(self.rb.writes), 4)

    def test_focus_on_disabled_profile_errors(self):
        self.gctl("app", "set", "steam", "3")
        with self.assertRaisesRegex(gctl.GctlError, "disabled"):
            self.gctl("app", "focus", "steam")

    def soft_profile(self):
        """Profile 1 (active) with Back on F13, DPI shift on F19 and Forward on F14."""
        for index, key in ((3, "KEY_F13"), (4, "KEY_F19"), (5, "KEY_F14")):
            self.rb.objects[self.rb.snap["profiles"][1]["buttons"][index]["_path"]]["Mapping"] = \
                [gctl.ACTION_KEY, gctl.ecodes.ecodes[key]]

    def test_shift_set_defaults_to_the_active_profile(self):
        self.soft_profile()
        self.gctl("gshift", "set", "f19")
        self.gctl("shift", "set", "3", "button:3")
        layer = self.gctl("shift", "set", "2", "special:wheel-left", "--profile", "0")["layer"]
        self.assertEqual(layer["shift_buttons"], {"1": {"3": "button:3"}, "0": {"2": "special:wheel-left"}})
        layer = self.gctl("shift", "clear", "2", "--profile", "0")["layer"]
        self.assertEqual(layer["shift_buttons"], {"1": {"3": "button:3"}})

    def test_wheel_shift_actions(self):
        self.soft_profile()
        self.gctl("gshift", "set", "f19")
        self.gctl("shift", "set", "wheel-up", "volumeup")
        self.gctl("shift", "set", "wheel-down", "special:wheel-right", "--profile", "1")
        self.gctl("shift", "set", "6", "left")
        self.assertEqual(self.pushed[-1], 'ghub_shift({gshift = "code:197", binds = {'
                         '{"mouse_up", "shift run wheel-up --profile 1"}, {"mouse_down", "shift run wheel-down --profile 1"}, '
                         '{"mouse_left", "shift run 6 --profile 1"}, {"code:191", "macro run f13"}, {"code:192", "macro run f14"}}})')
        self.ratbagd_used = False
        self.assertEqual(self.gctl("shift", "run", "wheel-up", "--profile", "1")["ran"], "volumeup")
        self.assertFalse(self.ratbagd_used)
        self.assertEqual(self.gctl("shift", "clear", "wheel-up", "--profile", "1")["layer"]["shift_buttons"]["1"],
                         {"wheel-down": "special:wheel-right", "6": "left"})
        for argv in (["shift", "set", "wheel-left", "volumeup"], ["shift", "set", "x", "volumeup"]):
            with self.assertRaisesRegex(gctl.GctlError, "bad button", msg=argv):
                self.gctl(*argv)

    def test_shift_validation(self):
        for argv in (["shift", "set", "6", "left arrow"], ["shift", "set", "3", "special:second-mode"],
                     ["shift", "set", "3", "button:x"], ["shift", "set", "3", "hyper+x"], ["shift", "set", "3"],
                     ["shift", "run", "3"], ["gshift", "set"]):
            with self.assertRaises(gctl.GctlError, msg=argv):
                self.gctl(*argv)
        self.assertFalse(pathlib.Path(self.config).exists())

    def test_binds_pushed_for_the_active_profile(self):
        self.soft_profile()
        self.gctl("macro", "set", "f14", "ctrl+v")
        self.gctl("gshift", "set", "f19")
        self.gctl("shift", "set", "3", "ctrl+c")
        self.gctl("shift", "set", "1", "button:3")
        self.gctl("shift", "set", "6", "none")
        self.gctl("shift", "set", "8", "special:doubleclick")
        self.gctl("shift", "set", "0", "return")
        # Right click and Back have actions, Forward keeps its macro, wheel
        # left is caught, and the profile-cycle button (8) stays on the mouse.
        self.assertEqual(self.pushed[-1], 'ghub_shift({gshift = "code:197", binds = {'
                         '{"mouse:272", "shift run 0 --profile 1"}, {"mouse:273", "shift run 1 --profile 1"}, '
                         '{"code:191", "shift run 3 --profile 1"}, '
                         '{"mouse_left", "shift run 6 --profile 1"}, {"code:192", "macro run f14"}}})')
        self.pushed.clear()
        self.gctl("status")
        self.assertEqual(len(self.pushed), 1)
        self.gctl("gshift", "set", "none")
        self.assertEqual(self.pushed[-1], "ghub_shift({gshift = nil, binds = {}})")

    def test_shift_run(self):
        self.gctl("shift", "set", "3", "ctrl+c", "--profile", "1")
        self.gctl("shift", "set", "4", "button:4", "--profile", "1")
        self.gctl("shift", "set", "5", "special:wheel-right", "--profile", "1")
        self.ratbagd_used = False
        self.assertEqual(self.gctl("shift", "run", "3", "--profile", "1")["ran"], "ctrl+c")
        self.gctl("shift", "run", "4", "--profile", "1")
        self.gctl("shift", "run", "5", "--profile", "1")
        self.assertIsNone(self.gctl("shift", "run", "7", "--profile", "1")["ran"])
        self.assertIsNone(self.gctl("shift", "run", "3", "--profile", "0")["ran"])
        e = gctl.ecodes
        self.assertEqual(self.ran[1:], [
            [("pointer", [[(e.EV_KEY, e.BTN_SIDE, 1)], [(e.EV_KEY, e.BTN_SIDE, 0)]])],
            [("pointer", [[(e.EV_REL, e.REL_HWHEEL, 1), (e.EV_REL, e.REL_HWHEEL_HI_RES, 120)]])]])
        self.assertFalse(self.ratbagd_used)

    def test_shift_run_device_specials(self):
        active = lambda items: next(i["Index"] for i in items if i["IsActive"])
        p1 = self.rb.snap["profiles"][1]
        start = active(p1["resolutions"])
        self.gctl("shift", "set", "3", "special:resolution-cycle-up", "--profile", "1")
        self.gctl("shift", "set", "4", "special:profile-cycle-up", "--profile", "1")
        self.gctl("shift", "run", "3", "--profile", "1")
        self.assertNotEqual(active(p1["resolutions"]), start)
        self.pushed.clear()
        self.assertTrue(self.gctl("shift", "run", "4", "--profile", "1")["changed"])
        self.assertNotEqual(active(self.rb.snap["profiles"]), 1)
        self.assertEqual(len(self.pushed), 1)

    def test_profile_resync_reapplies_the_active_profile(self):
        self.gctl("gshift", "set", "f19")
        self.pushed.clear()
        self.assertEqual(self.gctl("profile", "resync")["active_profile"], 1)
        self.assertEqual([w[1:] for w in self.rb.writes[-2:]],
                         [(self.rb.snap["profiles"][1]["_path"], "SetActive"), (self.rb.snap["device"]["_path"], "Commit")])
        self.assertEqual(len(self.pushed), 1)
        with self.assertRaisesRegex(gctl.GctlError, "needs a profile number"):
            self.gctl("profile", "use")

    def test_profile_resync_uses_the_default_profile(self):
        self.assertIsNone(self.gctl("layer")["layer"]["default_profile"])
        self.assertEqual(self.gctl("profile", "default", "0")["layer"]["default_profile"], 0)
        self.assertEqual(self.gctl("profile", "resync")["active_profile"], 0)
        self.assertEqual(self.rb.writes[-2][1:], (self.rb.snap["profiles"][0]["_path"], "SetActive"))
        self.assertIsNone(self.gctl("profile", "default", "none")["layer"]["default_profile"])
        self.gctl("profile", "use", "1")
        self.assertEqual(self.gctl("profile", "resync")["active_profile"], 1)
        with self.assertRaisesRegex(gctl.GctlError, "bad profile"):
            self.gctl("profile", "default", "one")

    def test_profile_resync_refuses_a_disabled_default(self):
        self.gctl("profile", "default", "2")
        self.gctl("profile", "disable", "2")
        with self.assertRaisesRegex(gctl.GctlError, "is disabled"):
            self.gctl("profile", "resync")

    def test_status_includes_layer(self):
        self.gctl("macro", "set", "f13", "ctrl+c")
        status = self.gctl("status")
        self.assertEqual(status["layer"]["keys"], {"f13": "ctrl+c"})
        self.assertEqual(status["active_profile"], 1)


class Device(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        patcher = unittest.mock.patch.object(gctl, "HIDRAW", self.dir.name)
        patcher.start()
        self.addCleanup(patcher.stop)

    def add_hidraw(self, hid_id):
        dev = pathlib.Path(self.dir.name, f"hidraw{len(list(pathlib.Path(self.dir.name).iterdir()))}", "device")
        dev.mkdir(parents=True)
        (dev / "uevent").write_text(f"DRIVER=logitech-hidpp-device\nHID_ID={hid_id}\nHID_NAME=x\n")

    def missing(self):
        rb = FakeRatbagd()
        rb.snap["device"]["Model"] = "usb:046d:c098:0"
        return rb

    def test_missing_device_explains_patch(self):
        self.add_hidraw("0003:0000046D:0000C547")
        with self.assertRaisesRegex(gctl.GctlError, ".device patch"):
            run(["status"], self.missing())

    def test_missed_mouse_says_restart_ratbagd(self):
        self.add_hidraw("0003:0000046D:0000C547")
        self.add_hidraw("0003:0000046D:0000409F")
        with self.assertRaisesRegex(gctl.GctlError, "systemctl restart ratbagd"):
            run(["status"], self.missing())


if __name__ == "__main__":
    unittest.main()
