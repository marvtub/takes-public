import json
import re
import os
import shutil
import stat
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import takes_mcp as t  # noqa: E402


@unittest.skipUnless(t.SOCIAL, "mod_check is private")
class ModCheckTests(unittest.TestCase):
    """mod_check runs the check script the app writes into the mods folder (2026-11-06). The script is
    the app's; here a fake one stands in for it, so the test checks the tool's side only."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.environ["TAKES_MODS"] = self.dir

    def tearDown(self):
        os.environ.pop("TAKES_MODS", None)
        shutil.rmtree(self.dir, ignore_errors=True)

    def fake_check(self, out, code=0):
        path = os.path.join(self.dir, "check")
        with open(path, "w") as f:
            f.write("#!/bin/sh\necho '%s'\nexit %d\n" % (out, code))
        os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)

    def test_no_folder_says_how_to_start(self):
        with self.assertRaisesRegex(ValueError, "Plugins > Mods"):
            t.t_mod_check({"name": "this-week"})

    def test_names_stay_inside_the_folder(self):
        self.fake_check('{"ok": true}')
        for bad in ("", "../x", "_samples", ".hidden"):
            with self.assertRaises(ValueError):
                t.t_mod_check({"name": bad})

    def test_result_has_the_shot_and_the_app_error(self):
        self.fake_check('{"ok": false, "error": {"message": "x", "line": 3}}', 1)
        os.makedirs(os.path.join(self.dir, "m"))
        open(os.path.join(self.dir, "m", "m.shot.png"), "wb").close()
        with open(os.path.join(self.dir, "m", "m.error"), "w") as f:
            f.write("main.js:3:5: x\n")
        out = t.t_mod_check({"name": "m"})
        self.assertFalse(out["ok"])
        self.assertEqual(out["error"]["line"], 3)
        self.assertTrue(out["shot"].endswith("m/m.shot.png"))
        self.assertEqual(out["app_error"], "main.js:3:5: x")
        self.assertTrue(out["manual"].endswith("AGENTS.md"))

    def test_live_check_refuses_an_old_preview_and_preserves_static_error(self):
        self.fake_check('{"ok": false, "error": {"message": "broken save"}}', 1)
        os.makedirs(os.path.join(self.dir, "m"))
        open(os.path.join(self.dir, "m", "m.shot.png"), "wb").close()
        reason = "Live pictures need the isolated preview host. Static checks still work."
        with open(os.path.join(self.dir, "_live-pictures-unavailable"), "w") as f:
            f.write(reason)
        out = t.t_mod_check({"name": "m"})
        self.assertIs(out["ok"], False)
        self.assertEqual(out["error"]["message"], "broken save")
        self.assertIs(out["seen"], False)
        self.assertEqual(out["shot_error"], reason)
        self.assertNotIn("shot", out)

    def test_stage_checks_carry_the_checked_revision_and_named_state(self):
        revision = "a" * 64
        self.fake_check(json.dumps({"ok": True, "stage_revision": revision}))
        with patch.object(t, "mod_section_board", return_value="stage"), patch.object(t, "mod_alive", return_value=True), \
                patch.object(t, "mod_request", return_value={"seen": True, "rendered_revision": revision}) as request:
            out = t.t_mod_check({"name": "pill", "state": "stage.no-session-notice"})
        self.assertTrue(out["seen"])
        self.assertEqual(out["rendered_revision"], revision)
        self.assertEqual(request.call_args.args[1], {"shot": {
            "board": "stage", "state": "stage.no-session-notice", "mod": "pill", "mod_revision": revision,
        }})

    def test_take_checks_keep_revision_specific_evidence(self):
        revision = "b" * 64
        evidence = {
            "ok": True, "seen": True, "board": "record", "state": "record.takes-mixed",
            "take_revision": revision, "take_picture_checked": True,
            "requested_revision": revision, "rendered_revision": revision,
            "frames_by_look": {"light": {"parts": []}, "dark": {"parts": []}},
        }
        self.fake_check(json.dumps(evidence))
        with patch.object(t, "mod_shot") as shot:
            out = t.t_mod_check({"name": "rows", "state": "record.takes-mixed"})
        shot.assert_not_called()
        self.assertEqual(out["frames_by_look"], evidence["frames_by_look"])
        self.assertEqual(out["rendered_revision"], revision)

        folder = os.path.join(self.dir, "rows")
        os.makedirs(folder)
        open(os.path.join(folder, "rows.shot.png"), "wb").close()
        with open(os.path.join(folder, "rows.error"), "w") as f:
            f.write("Invalid take_parts lane.")
        self.fake_check(json.dumps({"ok": False, "error": {"message": "Bad lane"}, "take_revision": revision}), 1)
        out = t.t_mod_check({"name": "rows"})
        self.assertFalse(out["ok"])
        self.assertFalse(out["seen"])
        self.assertEqual(out["error"]["message"], "Bad lane")
        self.assertEqual(out["app_error"], "Invalid take_parts lane.")
        self.assertNotIn("shot", out)

    def test_chat_checks_keep_current_picture_and_static_failure(self):
        revision = "c" * 64
        evidence = {
            "ok": True, "seen": True, "board": "chat", "state": "chat.running-rows",
            "mod_revision": revision, "mod_picture_checked": True,
            "requested_revision": revision, "rendered_revision": revision,
            "frames_by_look": {"light": {"parts": []}, "dark": {"parts": []}},
        }
        self.fake_check(json.dumps(evidence))
        with patch.object(t, "mod_shot") as shot:
            self.assertEqual(t.t_mod_check({"name": "chat-jobs", "state": "chat.running-rows"})["rendered_revision"], revision)
        shot.assert_not_called()

        folder = os.path.join(self.dir, "chat-jobs")
        os.makedirs(folder)
        open(os.path.join(folder, "chat-jobs.shot.png"), "wb").close()
        with open(os.path.join(folder, "chat-jobs.error"), "w") as f:
            f.write("This job is no longer visible.")
        self.fake_check(json.dumps({"ok": False, "error": {"message": "Stale job id"},
                                    "board": "chat", "mod_revision": revision}), 1)
        out = t.t_mod_check({"name": "chat-jobs"})
        self.assertFalse(out["ok"])
        self.assertFalse(out["seen"])
        self.assertEqual(out["board"], "chat")
        self.assertEqual(out["error"]["message"], "Stale job id")
        self.assertEqual(out["app_error"], "This job is no longer visible.")
        self.assertNotIn("shot", out)

    def test_climb_check_keeps_the_aged_fixture_and_revision(self):
        revision = "d" * 64
        evidence = {"ok": True, "seen": True, "board": "climb", "state": "climb.needs-aged",
                    "mod_revision": revision, "mod_picture_checked": True, "requested_revision": revision,
                    "rendered_revision": revision, "parts": [{"id": "climb.ask", "key": "ask-day-30"}]}
        self.fake_check(json.dumps(evidence))
        with patch.object(t, "mod_shot") as shot:
            out = t.t_mod_check({"name": "keep-asks"})
        shot.assert_not_called()
        self.assertEqual(out["state"], "climb.needs-aged")
        self.assertEqual(out["rendered_revision"], revision)
        self.assertEqual(out["parts"], evidence["parts"])

    def test_fixture_ready_marker_works_when_pid_probe_is_unavailable(self):
        with open(os.path.join(self.dir, "_alive"), "w") as f:
            f.write("987")
        with patch.object(t.os, "kill", side_effect=PermissionError):
            self.assertFalse(t.mod_alive(self.dir))
            open(os.path.join(self.dir, ".serving"), "w").close()
            self.assertTrue(t.mod_alive(self.dir))
        with patch.object(t.os, "kill", side_effect=ProcessLookupError):
            self.assertFalse(t.mod_alive(self.dir))

    def shipped(self, name="sidebar"):
        d = os.path.join(self.dir, "_shipped", name)
        os.makedirs(d)
        with open(os.path.join(d, "mod.json"), "w") as f:
            f.write('{"name": "Sidebar", "slot": "sidebar", "version": "1.0.0"}\n')
        with open(os.path.join(d, "main.js"), "w") as f:
            f.write("function render() { return null; }\n")
        for f in os.listdir(d):
            os.chmod(os.path.join(d, f), 0o444)
        return d

    def test_clone_copies_a_shipped_part_and_never_twice(self):
        src = self.shipped()
        with open(os.path.join(src, "icon.svg"), "w") as f:
            f.write("<svg/>")
        with open(os.path.join(src, "sidebar.shot.png"), "w") as f:
            f.write("shot")
        out = t.t_mod_clone({"name": "sidebar"})
        mine = os.path.join(self.dir, "sidebar")
        self.assertEqual(out["folder"], mine)
        with open(os.path.join(mine, "icon.svg")) as f:
            self.assertEqual(f.read(), "<svg/>")
        self.assertFalse(os.path.exists(os.path.join(mine, "sidebar.shot.png")))
        with open(os.path.join(mine, "mod.json")) as f:
            m = json.load(f)
        self.assertEqual(m["cloned_from"], {"name": "sidebar", "version": "1.0.0"})
        self.assertEqual(m["slot"], "sidebar")
        # The copy is the user's to edit.
        self.assertTrue(os.access(os.path.join(mine, "main.js"), os.W_OK))
        with self.assertRaisesRegex(ValueError, "there already"):
            t.t_mod_clone({"name": "sidebar"})
        with self.assertRaisesRegex(ValueError, "Shipped: sidebar"):
            t.t_mod_clone({"name": "rail"})
        with self.assertRaises(ValueError):
            t.t_mod_clone({"name": "_shipped"})

    def test_check_finds_a_shipped_part_without_a_copy(self):
        self.fake_check('{"ok": true}')
        d = self.shipped()
        out = t.t_mod_check({"name": "sidebar"})
        self.assertEqual(out["folder"], d)
        os.makedirs(os.path.join(self.dir, "sidebar"))
        self.assertEqual(t.t_mod_check({"name": "sidebar"})["folder"], os.path.join(self.dir, "sidebar"))

    def board_files(self):
        registry = {"version": 1, "boards": {
            "climb": {"title": "Climb", "sections": [
                {"id": "climb.hill", "title": "Hill", "fields": {}, "replaceable": False},
                {"id": "climb.tickets", "title": "Tickets", "fields": {"count": "number"}, "replaceable": True}]},
            "performance": {"title": "Performance", "sections": [
                {"id": "performance.overview", "title": "Overview", "fields": {}, "replaceable": True}]}}}
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump(registry, f)
        path = os.path.join(self.dir, "_shipped", "layouts", "climb.json")
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            json.dump({"sections": ["climb.hill", "climb.tickets"]}, f)
        os.chmod(path, 0o444)
        with open(os.path.join(os.path.dirname(path), "performance.json"), "w") as f:
            json.dump({"sections": ["performance.overview"]}, f)
        return registry, path

    def write_layout(self, sections):
        path = os.path.join(self.dir, "layouts", "climb.json")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            json.dump({"sections": sections}, f)
        return path

    def test_board_check_lists_registry_and_checks_shipped_layout_without_name(self):
        registry, shipped = self.board_files()
        out = t.t_mod_check({"board": "climb"})
        self.assertTrue(out["ok"])
        self.assertEqual(out["board"], "climb")
        self.assertEqual(out["sections"], registry["boards"]["climb"]["sections"])
        self.assertEqual(out["layout"], {"sections": ["climb.hill", "climb.tickets"]})
        self.assertEqual(out["path"], shipped)
        self.assertTrue(out["shipped"])
        performance = t.t_mod_check({"board": "performance"})
        self.assertTrue(performance["ok"])
        self.assertEqual(performance["sections"], registry["boards"]["performance"]["sections"])

    def test_layout_clone_is_editable_copy_and_delete_restores_shipped(self):
        _, shipped = self.board_files()
        out = t.t_mod_clone({"name": "layouts/climb.json"})
        mine = os.path.join(self.dir, "layouts", "climb.json")
        self.assertEqual(out["path"], mine)
        self.assertTrue(os.stat(mine).st_mode & stat.S_IWUSR)
        self.write_layout(["climb.tickets", "climb.hill"])
        checked = t.t_mod_check({"board": "climb"})
        self.assertEqual(checked["path"], mine)
        self.assertFalse(checked["shipped"])
        self.assertEqual(checked["layout"]["sections"], ["climb.tickets", "climb.hill"])
        with self.assertRaisesRegex(ValueError, "there already"):
            t.t_mod_clone({"board": "climb"})
        os.unlink(mine)
        self.assertEqual(t.t_mod_check({"board": "climb"})["path"], shipped)
        self.assertEqual(t.t_mod_clone({"board": "climb"})["path"], mine)

    def test_layout_check_reports_order_with_titles_and_hidden_and_unknown_ids(self):
        self.board_files()
        out = t.t_mod_check({"board": "climb"})
        self.assertEqual(out["order"], [{"id": "climb.hill", "title": "Hill"},
                                        {"id": "climb.tickets", "title": "Tickets"}])
        self.assertEqual(out["hidden"], [])
        self.assertEqual(out["unknown"], [])
        self.write_layout(["climb.tickets"])
        out = t.t_mod_check({"name": "layouts/climb.json"})
        self.assertEqual(out["order"], [{"id": "climb.tickets", "title": "Tickets"}])
        self.assertEqual(out["hidden"], ["climb.hill"])
        self.assertNotIn("shot", out)
        self.write_layout([])
        out = t.t_mod_check({"board": "climb"})
        self.assertEqual(out["order"], [])
        self.assertEqual(out["hidden"], ["climb.hill", "climb.tickets"])
        self.write_layout(["climb.typo", "performance.overview"])
        out = t.t_mod_check({"board": "climb"})
        self.assertFalse(out["ok"])
        self.assertEqual(out["unknown"], ["climb.typo", "performance.overview"])
        self.assertNotIn("order", out)

    def test_layout_check_validates_ids_duplicates_types_and_empty(self):
        self.board_files()
        for sections, message in ((["climb.missing"], "climb.missing"),
                                  (["performance.overview"], "performance.overview"),
                                  (["climb.hill", "climb.hill"], "Duplicate"),
                                  ([7], "strings"), ("climb.hill", "array")):
            with self.subTest(sections=sections):
                self.write_layout(sections)
                out = t.t_mod_check({"name": "layouts/climb.json"})
                self.assertFalse(out["ok"])
                self.assertIn(message, out["error"]["message"])
                self.assertEqual(out["error"]["file"], "layouts/climb.json")
        self.write_layout([])
        self.assertTrue(t.t_mod_check({"board": "climb"})["ok"])

    def test_board_errors_are_useful_and_layout_names_stay_inside_mods(self):
        with self.assertRaisesRegex(ValueError, "sections.json.*Plugins > Mods"):
            t.t_mod_check({"board": "climb"})
        self.board_files()
        with self.assertRaisesRegex(ValueError, "Unknown board.*climb.*performance"):
            t.t_mod_check({"board": "unknown"})
        with self.assertRaisesRegex(ValueError, "Unknown board"):
            t.t_mod_clone({"name": "layouts/unknown.json"})
        for name in ("layouts/../climb.json", "layouts/.climb.json", "layouts/climb.json/extra", "layouts/../../x.json"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                t.t_mod_clone({"name": name})
        with self.assertRaisesRegex(ValueError, "same board"):
            t.t_mod_check({"board": "performance", "name": "layouts/climb.json"})

    def test_broken_layout_never_falls_back_to_shipped_or_gets_overwritten(self):
        self.board_files()
        mine = self.write_layout([])
        with open(mine, "w") as f:
            f.write("{broken")
        out = t.t_mod_check({"board": "climb"})
        self.assertFalse(out["ok"])
        self.assertIn("JSON", out["error"]["message"])
        self.assertEqual(out["path"], mine)
        with self.assertRaisesRegex(ValueError, "there already"):
            t.t_mod_clone({"board": "climb"})
        with open(mine) as f:
            self.assertEqual(f.read(), "{broken")

    def test_layout_requires_sections_and_registry_is_the_source_of_ids(self):
        registry, _ = self.board_files()
        registry["boards"]["climb"]["sections"].append(
            {"id": "climb.future", "title": "Future", "fields": {}, "replaceable": True})
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump(registry, f)
        mine = self.write_layout(["climb.future"])
        self.assertTrue(t.t_mod_check({"board": "climb"})["ok"])
        # A key the app does not know is an error there too (ModsLayouts.swift), so it is one here.
        with open(mine, "w") as f:
            json.dump({"sections": ["climb.future"], "gap": 10}, f)
        out = t.t_mod_check({"board": "climb"})
        self.assertFalse(out["ok"])
        self.assertIn("Unknown key gap", out["error"]["message"])

    def chrome(self):
        """mods/chrome.json as the app writes it: the hill has a line under it and takes the room that is left."""
        with open(os.path.join(self.dir, "chrome.json"), "w") as f:
            json.dump({"version": 1, "boards": {"climb": {
                "regions": {"top": {"ids": ["climb.hill"], "layered": False}, "page": {"ids": ["climb.tickets", "climb.more"], "layered": False}},
                "sections": {"climb.hill": {"regions": ["top"], "rules": ["bottom"]},
                             "climb.tickets": {"regions": ["page"], "fills": True},
                             "climb.more": {"regions": ["page"]}}}}}, f)

    def test_layout_without_sections_keeps_takes_order(self):
        self.board_files()
        self.chrome()
        mine = self.write_layout([])
        with open(mine, "w") as f:
            json.dump({"rules": {"climb.hill": False}}, f)
        out = t.t_mod_check({"board": "climb"})
        self.assertTrue(out["ok"], out)
        self.assertEqual([o["id"] for o in out["order"]], ["climb.hill", "climb.tickets"])
        self.assertEqual(out["order_from"], "takes")
        self.assertEqual(out["hidden"], [])
        self.assertEqual(out["rules_off"], ["climb.hill"])

    def test_layout_rules_wants_a_section_with_a_rule(self):
        self.board_files()
        self.chrome()
        mine = self.write_layout([])
        for rules, words in [({"climb.tickets": False}, "no line to turn off. Sections of climb with a line: climb.hill"),
                             ({"climb.nope": False}, "Unknown section climb.nope in rules"),
                             ({"climb.hill": 0.4}, "must be false")]:
            with open(mine, "w") as f:
                json.dump({"rules": rules}, f)
            out = t.t_mod_check({"board": "climb"})
            self.assertFalse(out["ok"])
            self.assertIn(words, out["error"]["message"])

    def routed_layout_files(self):
        from pathlib import Path
        base = Path(self.dir)
        start = ["start.hero", "start.actions", "start.continue"]
        launch = ["launch.toolbar", "launch.editor", "launch.preview", "launch.empty_bar", "launch.empty"]
        chat_homes = {
            "chat.header": "header", "chat.transcript": "viewport", "chat.empty": "messages",
            "chat.rows": "messages", "chat.composer": "composer",
            "chat.jobs": "tray", "chat.commands": "tray", "chat.queued": "tray",
        }
        chat_hosts = ["header", "viewport", "messages", "tray", "composer"]
        chat_pins = ["chat.transcript", "chat.composer", "chat.rows"]
        chat_movable = ["chat.header", "chat.jobs", "chat.commands", "chat.queued"]
        sections = {"boards": {
            "start": {"sections": [{"id": i} for i in start]},
            "launch": {"sections": [{"id": i} for i in launch]},
            "plan": {"sections": [{"id": "plan.header"}]},
            "chat": {"sections": [{"id": i, "replaceable": i not in chat_pins} for i in chat_homes]},
        }}
        chrome = {"version": 2, "boards": {
            "start": {"routing": {"hosts": ["middle", "foot"], "contexts": [["middle", "foot"]],
                                  "homes": dict(zip(start, ["middle", "middle", "foot"])),
                                  "eligible": {i: ["middle", "foot"] for i in start},
                                  "pinned": [], "fill_eligible": {}}},
            "launch": {
                "routing": {"hosts": ["toolbar", "wide", "narrow", "empty_bar", "empty"],
                            "contexts": [["toolbar", "wide"], ["toolbar", "narrow"], ["empty_bar", "empty"]],
                            "homes": dict(zip(launch, ["toolbar", "wide", "wide", "empty_bar", "empty"])),
                            "alternate_homes": {i: "narrow" for i in launch[1:3]}, "eligible": {}, "pinned": [],
                            "fill_eligible": {"wide": launch[1:3]}, "default_fill": {"wide": "launch.preview"}},
                "regions": {"wide": {"ids": launch[1:3]}, "narrow": {"ids": launch[1:3]}},
                "sections": {"launch.preview": {"fills": True, "rules": ["leading"], "regions": ["narrow", "wide"]},
                             "launch.editor": {"regions": ["narrow", "wide"]}},
            },
            "plan": {"sections": {"plan.header": {"rules": ["top"]}}},
            "chat": {
                "routing": {"hosts": chat_hosts, "contexts": [chat_hosts], "homes": chat_homes,
                            "eligible": {i: ["header", "tray"] for i in chat_movable},
                            "pinned": chat_pins, "fill_eligible": {}},
                "capabilities": {"chat.rows": [], "chat.transcript": ["hide", "place"], "chat.composer": ["hide", "place"]},
                "sections": {"chat.header": {"rules": ["bottom"], "regions": ["header", "tray"]}},
            },
        }}
        (base / "sections.json").write_text(json.dumps(sections))
        (base / "chrome.json").write_text(json.dumps(chrome))
        (base / "layouts").mkdir()
        (base / "_shipped" / "layouts").mkdir(parents=True)
        return base, chrome

    def test_routed_layout_vectors(self):
        from pathlib import Path
        base, chrome = self.routed_layout_files()
        path = Path(__file__).resolve().parents[2] / "Tests/TakesTests/Private/layout-vectors.json"
        for v in json.loads(path.read_text()):
            with self.subTest(vector=v["name"]):
                name = "layouts/%s.json" % v["board"]
                (base / "_shipped" / name).write_text(json.dumps(v.get("shipped", {})))
                (base / name).write_text(json.dumps(v["layout"]))
                out = t.t_mod_check({"board": v["board"]})
                self.assertEqual(out["ok"], v["ok"], out)
                for given, actual in (("claims", "region_claims"), ("rules_off", "rules_off"), ("fill_claims", "fill_claims")):
                    if given in v:
                        self.assertEqual(out[actual], v[given])
                if "order" in v:
                    self.assertEqual([i["id"] for i in out["order"]], v["order"])
                if "warns" in v:
                    self.assertEqual(bool(out.get("warnings")), v["warns"], out)
                if out["ok"] and v["board"] == "start":
                    self.assertIn("route", out["can"]["start.actions"])
                    self.assertIn("foot", out["eligible_hosts"]["start.actions"])
                if out["ok"] and v["board"] == "launch":
                    self.assertEqual(out["fill_eligible"], {"wide": ["launch.editor", "launch.preview"]})
                    self.assertEqual(out["default_fill"], {"wide": "launch.preview"})
                    self.assertIn("fills", out["can"]["launch.editor"])
                    self.assertNotIn("route", out["can"]["launch.editor"])
                if out["ok"] and v["board"] == "chat":
                    self.assertEqual(out["eligible_hosts"]["chat.header"], ["header", "tray"])
                    self.assertEqual(out["can"]["chat.rows"], [])
                    self.assertEqual(out["can"]["chat.composer"], ["hide", "place"])
        chrome["version"] = 3
        (base / "chrome.json").write_text(json.dumps(chrome))
        out = t.t_mod_check({"board": "start"})
        self.assertFalse(out["ok"])
        self.assertIn("Unsupported chrome.json version", out["error"]["message"])

    def test_start_check_pins_layout_bytes_and_named_fixture(self):
        import hashlib
        base, _ = self.routed_layout_files()
        own = b'{"regions":{"foot":["start.actions"]}}'
        defaults = b'{}'
        (base / "layouts/start.json").write_bytes(own)
        (base / "_shipped/layouts/start.json").write_bytes(defaults)
        th, seen = self.play_app({"ok": True, "seen": False, "shot_error": "Fixture is unavailable."})
        out = t.t_mod_check({"board": "start", "state": "start.first"})
        th.join()
        self.assertTrue(out["ok"])
        self.assertEqual(seen, [{"shot": {"board": "start", "state": "start.first",
                                         "layout_revision": hashlib.sha256(own).hexdigest(),
                                         "shipped_revision": hashlib.sha256(defaults).hexdigest()}}])
        self.assertEqual(out["requested_revision"], seen[0]["shot"]["layout_revision"])
        (base / "layouts/start.json").write_text('{"sections":null}')
        (base / "layouts/start.error").write_text("The last save failed.")
        out = t.t_mod_check({"board": "start"})
        self.assertFalse(out["ok"])
        self.assertEqual(out["app_error"], "The last save failed.")
        self.assertNotIn("order", out)

    def test_layout_check_without_app_is_not_seen(self):
        self.board_files()
        out = t.t_mod_check({"board": "climb"})
        self.assertTrue(out["ok"])
        self.assertIs(out["seen"], False)
        self.assertIn("not running with Mods on", out["shot_error"])
        # A process id that is gone is nobody too.
        with open(os.path.join(self.dir, "_alive"), "w") as f:
            f.write("999999\n")
        self.assertIs(t.t_mod_check({"board": "climb"})["seen"], False)
        # A broken layout asks for no picture.
        self.write_layout(["climb.typo"])
        self.assertNotIn("seen", t.t_mod_check({"board": "climb"}))

    def play_app(self, answer):
        """A thread plays the app: it is alive, takes the request and writes the answer."""
        import threading
        import time
        with open(os.path.join(self.dir, "_alive"), "w") as f:
            f.write("%d\n" % os.getpid())
        seen = []

        def play():
            d = os.path.join(self.dir, "_requests")
            for _ in range(500):
                names = [n for n in (os.listdir(d) if os.path.isdir(d) else []) if n.endswith(".json") and not n.endswith(".ready.json")]
                if names:
                    with open(os.path.join(d, names[0])) as f:
                        seen.append(json.load(f))
                    with open(os.path.join(d, names[0][:-5] + ".ready.json"), "w") as f:
                        json.dump(answer, f)
                    return
                time.sleep(0.01)

        th = threading.Thread(target=play)
        th.start()
        return th, seen

    def test_layout_check_returns_shots_and_frames(self):
        self.board_files()
        answer = {"ok": True, "seen": True, "shots": {"light": "/x/_shots/climb.light.png", "dark": "/x/_shots/climb.dark.png"},
                  "frames": [{"id": "climb.hill", "x": 0, "y": 0, "w": 900, "h": 300, "region": "top"}],
                  "not_drawn": [{"id": "climb.tickets", "why": "layout"}], "layout_state": "changed",
                  "diff": ["climb.tickets hidden by layouts/climb.json"], "view": "fresh", "data": "live",
                  "root": {"name": "root", "filled": True}}
        self.write_layout(["climb.hill"])
        th, seen = self.play_app(answer)
        out = t.t_mod_check({"board": "climb", "state": "climb.page"})
        th.join()
        self.assertEqual(seen, [{"shot": {
            "board": "climb", "state": "climb.page",
            "layout_revision": out["requested_revision"],
            "shipped_revision": out["requested_shipped_revision"],
        }}])
        self.assertIs(out["seen"], True)
        self.assertEqual(out["shots"]["light"], "/x/_shots/climb.light.png")
        self.assertEqual(out["frames"][0]["id"], "climb.hill")
        self.assertEqual(out["layout_state"], "changed")
        self.assertEqual(out["layout"], {"sections": ["climb.hill"]})  # the parsed file keeps its key
        self.assertEqual(out["hidden"], ["climb.tickets"])
        # The app says why it could not draw: that is the answer, not an error of the check.
        th, _ = self.play_app({"ok": True, "seen": False, "shot_error": "A take is recording. Check again when it ends."})
        out = t.t_mod_check({"board": "climb"})
        th.join()
        self.assertTrue(out["ok"])
        self.assertIs(out["seen"], False)
        self.assertIn("recording", out["shot_error"])

    def test_cross_region_move_and_hidden_filler_warn(self):
        registry, _ = self.board_files()
        registry["boards"]["climb"]["sections"].append({"id": "climb.more", "title": "More", "fields": {}, "replaceable": True})
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump(registry, f)
        self.chrome()
        # Inside one region the order counts: no warning.
        self.write_layout(["climb.hill", "climb.more", "climb.tickets"])
        self.assertNotIn("warnings", t.t_mod_check({"board": "climb"}))
        # Tickets over the hill: another region, so nothing moves. Said, not silent.
        self.write_layout(["climb.tickets", "climb.hill", "climb.more"])
        out = t.t_mod_check({"board": "climb"})
        self.assertTrue(out["ok"])
        self.assertIn("across regions has no effect", out["warnings"][0])
        self.write_layout(["climb.hill", "climb.more"])
        out = t.t_mod_check({"board": "climb"})
        self.assertEqual(out["warnings"], ["climb.tickets fills the region page; with it hidden the room it had stays empty."])
        # What each section allows: the hill cannot be replaced, and has a line.
        self.assertEqual(out["can"]["climb.hill"], ["hide", "move", "place", "rule"])
        self.assertEqual(out["can"]["climb.tickets"], ["hide", "move", "place", "replace", "fills"])

    def test_tool_schema_allows_board_without_name_and_stays_private(self):
        for name in ("mod_check", "mod_clone"):
            self.assertIn(name, t.SOCIAL_TOOLS)
            _, _, props, required, _ = t.BY_NAME[name]
            self.assertIn("board", props)
            self.assertNotIn("name", required)
        # Exercise the public-view import and actual dispatch gate, without starting a server.
        path = t.__file__
        import importlib.util
        spec = importlib.util.spec_from_file_location("takes_public_mods_test", path)
        public = importlib.util.module_from_spec(spec)
        with patch.dict(os.environ, {"TAKES_PUBLIC_VIEW": "1"}):
            spec.loader.exec_module(public)
        self.assertFalse({"mod_check", "mod_clone"} & set(public.BY_NAME))
        replies = []
        public.reply = lambda *args, **kwargs: replies.append((args, kwargs))
        for name in ("mod_check", "mod_clone"):
            public.handle({"id": 1, "method": "tools/call", "params": {"name": name}})
            self.assertIn("Unknown tool", replies[-1][1]["error"]["message"])

    def test_generated_dotted_board_can_be_checked_and_cloned(self):
        registry, _ = self.board_files()
        registry["boards"]["site.overview"] = {"title": "Overview", "sections": [
            {"id": "site.overview.headline", "title": "Headline", "fields": {}, "replaceable": True}]}
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump(registry, f)
        src = os.path.join(self.dir, "_shipped", "layouts", "site.overview.json")
        with open(src, "w") as f:
            json.dump({"sections": ["site.overview.headline"]}, f)
        checked = t.t_mod_check({"board": "site.overview"})
        self.assertTrue(checked["ok"])
        self.assertEqual(checked["path"], src)
        copied = t.t_mod_clone({"name": "layouts/site.overview.json"})
        self.assertEqual(copied["path"], os.path.join(self.dir, "layouts", "site.overview.json"))
        self.assertTrue(t.t_mod_check({"name": "layouts/site.overview.json"})["ok"])
        for bad in ("layouts/site..overview.json", "layouts/..site.json", "layouts/site...json"):
            with self.subTest(name=bad), self.assertRaises(ValueError):
                t.t_mod_clone({"name": bad})


@unittest.skipUnless(t.SOCIAL, "mod_log is private")
class ModLogTests(unittest.TestCase):
    """mod action=log reads mods/<name>/.log.jsonl, which the app writes (2026-11-14): a line when a run
    starts and one when it ends, with the same id."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.environ["TAKES_MODS"] = self.dir
        os.makedirs(os.path.join(self.dir, "m"))

    def tearDown(self):
        os.environ.pop("TAKES_MODS", None)
        shutil.rmtree(self.dir, ignore_errors=True)

    def log(self, rows, name="m", shipped=False):
        d = os.path.join(self.dir, "_shipped", name) if shipped else os.path.join(self.dir, name)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, ".log.jsonl"), "a") as f:
            for r in rows:
                f.write(json.dumps(dict({"mod": name}, **r)) + "\n")
            f.write("not json\n")

    def test_the_last_line_of_an_id_is_the_run_newest_first(self):
        self.log([{"id": "a-1", "kind": "load", "status": "ok", "start": "2026-11-14T10:00:00.000Z"},
                  {"id": "a-2", "kind": "hook", "name": "take_added", "status": "running", "start": "2026-11-14T10:01:00.000Z"},
                  {"id": "a-3", "kind": "exec", "name": "say", "cause": "a-2", "status": "running", "start": "2026-11-14T10:01:00.100Z"},
                  {"id": "a-3", "kind": "exec", "name": "say", "cause": "a-2", "status": "failed", "start": "2026-11-14T10:01:00.100Z", "error": "exit 1"},
                  {"id": "a-2", "kind": "hook", "name": "take_added", "status": "ok", "start": "2026-11-14T10:01:00.000Z"}])
        out = t.t_mod_log({"name": "m"})
        self.assertEqual([r["id"] for r in out["runs"]], ["a-3", "a-2", "a-1"])
        self.assertEqual([r["status"] for r in out["runs"]], ["failed", "ok", "ok"])
        self.assertEqual((out["failed"], out["running"]), (1, 0))
        self.assertEqual([r["id"] for r in t.t_mod_log({"name": "m", "limit": 1})["runs"]], ["a-3"])
        self.assertEqual([r["id"] for r in t.t_mod_log({"name": "m", "failed": True})["runs"]], ["a-3"])

    def test_a_run_cut_off_by_a_quit_is_lost_and_one_that_runs_now_is_running(self):
        self.log([{"id": "a-1", "kind": "exec", "name": "sleep", "status": "running", "start": "2026-11-14T10:00:00.000Z"},
                  {"id": "b-1", "kind": "load", "status": "ok", "start": "2026-11-14T11:00:00.000Z"},
                  {"id": "b-2", "kind": "exec", "name": "sleep", "status": "running", "start": "2026-11-14T11:00:01.000Z"}])
        runs = {r["id"]: r["status"] for r in t.t_mod_log({"name": "m"})["runs"]}
        self.assertEqual(runs, {"a-1": "lost", "b-1": "ok", "b-2": "running"})

    def test_no_log_yet_says_so_and_names_stay_inside_the_folder(self):
        out = t.t_mod_log({"name": "m"})
        self.assertEqual(out["runs"], [])
        self.assertIn("not been loaded", out["note"])
        for bad in ("../x", "_samples", ".hidden", "nope"):
            with self.assertRaises(ValueError):
                t.t_mod_log({"name": bad})

    def test_no_name_reads_every_mod_and_the_shipped_log_too(self):
        # In Public view the shipped mod runs and logs in _shipped/, also when the user has a copy.
        self.log([{"id": "a-1", "kind": "hook", "status": "ok", "start": "2026-11-14T10:00:00.000Z"}])
        self.log([{"id": "p-1", "kind": "hook", "status": "failed", "start": "2026-11-14T12:00:00.000Z"}], shipped=True)
        self.log([{"id": "s-1", "kind": "load", "status": "ok", "start": "2026-11-14T09:00:00.000Z"}], name="sidebar", shipped=True)
        self.assertEqual([r["id"] for r in t.t_mod_log({"name": "m"})["runs"]], ["p-1", "a-1"])
        self.assertEqual([r["id"] for r in t.t_mod_log({})["runs"]], ["p-1", "a-1", "s-1"])

    def test_check_adds_the_last_runs_and_how_many_failed_since_the_load(self):
        path = os.path.join(self.dir, "check")
        with open(path, "w") as f:
            f.write("#!/bin/sh\necho '{\"ok\": true}'\n")
        os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)
        self.log([{"id": "a-0", "kind": "hook", "status": "failed", "start": "2026-11-14T09:00:00.000Z"},
                  {"id": "a-1", "kind": "load", "status": "ok", "start": "2026-11-14T10:00:00.000Z"},
                  {"id": "a-2", "kind": "hook", "status": "failed", "start": "2026-11-14T10:01:00.000Z"}])
        out = t.t_mod_check({"name": "m"})
        self.assertEqual(out["failed_runs"], 1)
        self.assertEqual(out["log"][0]["id"], "a-2")

    def test_clone_leaves_the_log_behind(self):
        d = os.path.join(self.dir, "_shipped", "sidebar")
        os.makedirs(d)
        for name, text in (("mod.json", '{"name": "Sidebar", "slot": "sidebar", "version": "1.0.0"}'), ("main.js", "function render() { return null; }")):
            with open(os.path.join(d, name), "w") as f:
                f.write(text)
        self.log([{"id": "s-1", "kind": "load", "status": "ok"}], name="sidebar", shipped=True)
        t.t_mod_clone({"name": "sidebar"})
        self.assertFalse(os.path.exists(os.path.join(self.dir, "sidebar", ".log.jsonl")))

    def test_gap_appends_one_line(self):
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump({"boards": {"record": {"title": "Record", "sections": [{"id": "record.takes"}]}}}, f)
        out = t.t_mod_gap({"ask": "hide the  trash button\non each take", "kind": "no_part", "section": "record.takes", "detail": "rows are one piece"})
        self.assertTrue(out["ok"])
        self.assertEqual(out["gaps"], 1)
        t.t_mod_gap({"ask": "hide the mic meter on the record pill", "kind": "no_section"})
        with open(os.path.join(self.dir, "_gaps.jsonl")) as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]["ask"], "hide the trash button on each take")
        self.assertEqual((rows[0]["kind"], rows[0]["board"], rows[0]["section"], rows[0]["detail"]),
                         ("no_part", "record", "record.takes", "rows are one piece"))
        self.assertNotIn("board", rows[1])
        self.assertRegex(rows[0]["at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$")

    def test_gap_wants_a_real_kind_and_section(self):
        with open(os.path.join(self.dir, "sections.json"), "w") as f:
            json.dump({"boards": {"record": {"title": "Record", "sections": [{"id": "record.takes"}]}}}, f)
        for a, words in [({"ask": "x", "kind": "too_hard"}, "kind is one of: no_section"),
                         ({"ask": " ", "kind": "no_part"}, "ask is the user's request"),
                         ({"ask": "x", "kind": "no_part", "board": "nope"}, "Unknown board nope"),
                         ({"ask": "x", "kind": "no_part", "board": "record", "section": "record.nope"}, "Unknown section record.nope")]:
            with self.assertRaisesRegex(ValueError, words):
                t.t_mod_gap(a)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "_gaps.jsonl")))
        # The kinds are the manual's: the Swift list and this one are the same ids.
        with open(os.path.join(os.path.dirname(__file__), "..", "..", "Sources/Takes/Plugins/Private/ModsKit.swift")) as f:
            block = f.read().split("static let gapKinds", 1)[1].split("] = [", 1)[1].split("\n    ]", 1)[0]
        self.assertEqual(re.findall(r'\("([a-z_]+)", "', block), t.MOD_GAP_KINDS)

    def test_the_tools_are_private_and_log_is_read_only(self):
        self.assertTrue({"mod_log", "mod_run", "mod_gap"} <= t.SOCIAL_TOOLS)
        self.assertNotIn("mod_gap", t.READ_ONLY)
        self.assertIn("mod_log", t.READ_ONLY)
        self.assertNotIn("mod_run", t.READ_ONLY)


@unittest.skipUnless(t.SOCIAL, "mod_run is private")
class ModRunTests(unittest.TestCase):
    """mod action=run leaves a request file for the running app and reads the run from the log. A thread
    plays the app here."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.environ["TAKES_MODS"] = self.dir
        os.makedirs(os.path.join(self.dir, "m"))
        self.seen = []

    def tearDown(self):
        os.environ.pop("TAKES_MODS", None)
        shutil.rmtree(self.dir, ignore_errors=True)

    def app(self, answer, rows=()):
        import threading

        def play():
            d = os.path.join(self.dir, "_requests")
            for _ in range(200):
                names = [n for n in (os.listdir(d) if os.path.isdir(d) else []) if n.endswith(".json") and not n.endswith(".ready.json")]
                if names:
                    with open(os.path.join(d, names[0])) as f:
                        self.seen.append(json.load(f))
                    with open(os.path.join(self.dir, "m", ".log.jsonl"), "a") as f:
                        for r in rows:
                            f.write(json.dumps(r) + "\n")
                    with open(os.path.join(d, names[0][:-5] + ".ready.json"), "w") as f:
                        json.dump(answer, f)
                    return
                time.sleep(0.01)

        th = threading.Thread(target=play)
        th.start()
        return th

    def test_run_asks_the_app_and_returns_the_run_with_its_calls(self):
        th = self.app({"ok": True, "run_id": "a-5"},
                      [{"id": "a-5", "mod": "m", "kind": "command", "name": "count", "status": "running", "start": "2026-11-14T10:00:00.000Z"},
                       {"id": "a-6", "mod": "m", "kind": "exec", "name": "echo", "cause": "a-5", "status": "ok", "start": "2026-11-14T10:00:00.100Z"},
                       {"id": "a-5", "mod": "m", "kind": "command", "name": "count", "status": "ok", "start": "2026-11-14T10:00:00.000Z", "result": "\"7\""}])
        out = t.t_mod_run({"name": "m", "command": "count"})
        th.join()
        self.assertEqual(self.seen, [{"run": {"name": "m", "command": "count"}}])
        self.assertEqual(out["run"]["status"], "ok")
        self.assertEqual([c["id"] for c in out["calls"]], ["a-6"])
        self.assertEqual(os.listdir(os.path.join(self.dir, "_requests")), [])

    def test_an_event_goes_with_its_data_and_a_run_that_goes_on_says_so(self):
        th = self.app({"ok": True, "run_id": "a-9"},
                      [{"id": "a-9", "mod": "m", "kind": "hook", "name": "take_added", "status": "running", "start": "2026-11-14T10:00:00.000Z"}])
        out = t.t_mod_run({"name": "m", "event": "take_added", "data": {"number": 4}, "wait_s": 0.2})
        th.join()
        self.assertEqual(self.seen, [{"run": {"name": "m", "event": "take_added", "data": {"number": 4}}}])
        self.assertEqual(out["run"]["status"], "running")
        self.assertIn("still runs", out["note"])

    def test_the_apps_no_is_the_error(self):
        th = self.app({"ok": False, "error": {"message": "The mod m has no command nope. Commands: count."}})
        with self.assertRaisesRegex(ValueError, "no command nope"):
            t.t_mod_run({"name": "m", "command": "nope"})
        th.join()

    def test_run_says_when_takes_is_not_running(self):
        with patch.object(t, "mod_request", lambda base, body, wait=3.0: None):
            with self.assertRaisesRegex(ValueError, "not running with Mods on"):
                t.t_mod_run({"name": "m", "command": "count"})

    def test_run_wants_a_command_or_an_event(self):
        for bad in ({"name": "m"}, {"name": "m", "command": "a", "event": "take_added"}, {"name": "../m", "command": "a"},
                    {"name": "m", "event": "take_added", "data": "x"}):
            with self.assertRaises(ValueError):
                t.t_mod_run(bad)


@unittest.skipUnless(t.SOCIAL, "mods are private")
class ModTakeAddedTests(unittest.TestCase):
    """import_take runs outside the app, so it tells the mods' on("take_added") with a request file."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.old = {k: os.environ.get(k) for k in ("TAKES_MODS", "TAKES_ROOT")}

    def tearDown(self):
        for k, v in self.old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.dir, ignore_errors=True)

    def requests(self):
        d = os.path.join(self.dir, "_requests")
        out = []
        for n in sorted(os.listdir(d)) if os.path.isdir(d) else []:
            with open(os.path.join(d, n)) as f:
                out.append(json.load(f)["emit"])
        return sorted(out, key=lambda e: e["number"])

    def test_one_request_per_take_number_with_its_files(self):
        os.environ["TAKES_MODS"] = self.dir
        t.mod_take_added("/lib/P/s", [{"take": 3, "file": "take-03-camera.mov", "duration": 4.0},
                                      {"take": 3, "file": "take-03-screen.mov", "duration": 6.5},
                                      {"take": 4, "file": "take-04-camera.mov", "duration": None}])
        self.assertEqual(self.requests(), [
            {"name": "take_added", "source": "import", "session": "/lib/P/s", "number": 3,
             "files": ["take-03-camera.mov", "take-03-screen.mov"], "duration": 6.5},
            {"name": "take_added", "source": "import", "session": "/lib/P/s", "number": 4,
             "files": ["take-04-camera.mov"], "duration": None}])

    def test_no_mods_folder_or_a_made_up_library_writes_nothing(self):
        os.environ["TAKES_MODS"] = os.path.join(self.dir, "missing")
        t.mod_take_added("/lib/P/s", [{"take": 1, "file": "a.mov", "duration": 1}])
        self.assertFalse(os.path.exists(os.path.join(self.dir, "missing")))
        # A test or a script on its own library (TAKES_ROOT) must not tell the running Takes.
        os.environ.pop("TAKES_MODS")
        os.environ["TAKES_ROOT"] = self.dir
        with patch.object(t, "mods_dir", lambda: self.dir):
            t.mod_take_added(os.path.join(self.dir, "P/s"), [{"take": 1, "file": "a.mov", "duration": 1}])
        self.assertEqual(self.requests(), [])


if __name__ == "__main__":
    unittest.main()
