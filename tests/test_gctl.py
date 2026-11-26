# Run with: python3 -m unittest discover -s tests
# gctl has no .py extension, so it is loaded from its path. The fixture is a
# real `gctl debug-snapshot` of the G502 X LS taken on 2026-11-25 (profile 1
# active, the G Hub macros on profile 0 included as-is).

import copy
import importlib.machinery
import importlib.util
import json
import pathlib
import tempfile
import sys
import unittest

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


def run(argv, rb=None):
    rb = rb or FakeRatbagd()
    with tempfile.TemporaryDirectory() as empty:
        return gctl.run(argv, lambda: rb, battery_root=empty), rb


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


class Device(unittest.TestCase):
    def test_missing_device_explains_patch(self):
        rb = FakeRatbagd()
        rb.snap["device"]["Model"] = "usb:046d:c098:0"
        with self.assertRaisesRegex(gctl.GctlError, ".device patch"):
            run(["status"], rb)


if __name__ == "__main__":
    unittest.main()
