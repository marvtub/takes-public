import json
import os
import re
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import takes_mcp as t  # noqa: E402


class ToolDocsTests(unittest.TestCase):
    """tools/list describes every parameter and gives every tool its hints (2026-10-10): MCP
    directories such as Smithery score both."""

    def test_every_parameter_has_a_description(self):
        missing = []

        def walk(tool, schema, at):
            for k, v in schema.get("properties", {}).items():
                if not v.get("description"):
                    missing.append("%s.%s%s" % (tool, at, k))
                walk(tool, v, at + k + ".")
                if isinstance(v.get("items"), dict):
                    walk(tool, v["items"], at + k + "[].")
        for n, d, props, req, _ in t.TOOLS:
            walk(n, t.listed(n, d, props, req)["inputSchema"], "")
        self.assertEqual(missing, [], "add these to PARAM_DOC or give them a description")
        # Listing leaves the table alone.
        self.assertEqual(t.S, {"type": "string"})
        for n, d, props, req, _ in t.TOOLS:
            self.assertIn("annotations", t.listed(n, d, props, req))

    def test_hint_sets_name_real_tools(self):
        defined = {n[2:] for n in dir(t) if n.startswith("t_")}
        for hints in (t.READ_ONLY, t.DESTRUCTIVE, t.OPEN_WORLD):
            self.assertTrue(hints <= defined, hints - defined)
        self.assertFalse(t.READ_ONLY & t.DESTRUCTIVE)

    def test_always_load_only_in_the_takes_chat(self):
        try:
            os.environ["TAKES_CHAT"] = "1"
            loaded = {n for n, d, props, req, _ in t.TOOLS
                      if t.listed(n, d, props, req).get("_meta", {}).get("anthropic/alwaysLoad") is True}
            self.assertEqual(loaded, t.ALWAYS_LOAD)
            os.environ.pop("TAKES_CHAT")
            # A terminal Claude keeps every takes tool deferred.
            self.assertFalse(any("_meta" in t.listed(n, d, props, req) for n, d, props, req, _ in t.TOOLS))
        finally:
            os.environ.pop("TAKES_CHAT", None)

    def test_always_load_names_real_tools_and_stays_small(self):
        names = {n for n, *_ in t.TOOLS}
        self.assertTrue(t.ALWAYS_LOAD <= names, t.ALWAYS_LOAD - names)
        size = len(json.dumps([t.listed(n, d, props, req) for n, d, props, req, _ in t.TOOLS if n in t.ALWAYS_LOAD]))
        # 28000 since render_edit and publish_edit (2026-10-11): an edit chat calls them every version.
        # 16500 since set_storyboard, set_post and add_broll went back to deferred and the rest got
        # shorter (2026-10-11): about 15400 then.
        self.assertLess(size, 16500, "the tools that load with every Takes chat grew: keep them short")

    def test_tool_index_names_real_tools(self):
        named = set(re.findall(r"\b[a-z]+(?:_[a-z]+)+\b", t.TOOL_INDEX))
        self.assertTrue(named)
        self.assertTrue(named <= set(t.BY_NAME), named - set(t.BY_NAME))
        self.assertFalse(named & t.SOCIAL_TOOLS)
        self.assertNotIn("article", t.TOOL_INDEX)

    @patch.dict(t.TOOL_GATES, {name: lambda: True for name in t.TOOL_GATES})
    def test_families_list_one_tool_and_keep_the_old_names_callable(self):
        """A family is one listed tool with an action (2026-11-12); its old tools are not listed but
        still answer tools/call, so an old chat or rule that names one keeps working.
        Enable optional plugins only in this fixture, independent of the Mac's installs."""
        listed = {n for n, *_ in t.TOOLS if t.shown_tool(n)}
        self.assertLess(len(listed), 90)
        for old, (new, action) in t.MERGED_INTO.items():
            self.assertIn(new, listed)
            self.assertIn(old, t.BY_NAME)
            if old != new:
                self.assertNotIn(old, listed)
            self.assertIn(action, t.listed(*t.BY_NAME[new][:4])["inputSchema"]["properties"]["action"]["enum"])
        # One parameter name has one type in a family: delete takes ids where create takes objects.
        for n in listed:
            props = t.listed(*t.BY_NAME[n][:4])["inputSchema"]["properties"]
            for k, v in props.items():
                if v.get("type") == "array":
                    self.assertIn("items", v, "%s.%s" % (n, k))

    def test_a_family_runs_the_old_tool(self):
        got = []
        tool = t.BY_NAME["variants"]
        old = tool[4].__defaults__[0]["delete"]
        try:
            fake = (old[0], old[1], old[2], old[3], lambda a: got.append(a) or {"ok": True})
            tool[4].__defaults__[0]["delete"] = fake
            self.assertEqual(tool[4]({"action": "delete", "session": "P/s", "ids": ["v1"]}), {"ok": True})
            self.assertEqual(got, [{"session": "P/s", "variants": ["v1"]}])
            with self.assertRaisesRegex(ValueError, "needs ids"):
                tool[4]({"action": "delete", "session": "P/s"})
            with self.assertRaisesRegex(ValueError, "action is one of"):
                tool[4]({"action": "nope", "session": "P/s"})
        finally:
            tool[4].__defaults__[0]["delete"] = old
        # A tool that kept its name runs its old self without an action.
        self.assertEqual(t.BY_NAME["higgsfield"][4].__defaults__[1], "run")

    def test_tool_call_reply_is_compact_json(self):
        import io
        import tempfile
        import shutil

        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        old_root = os.environ.get("TAKES_ROOT")
        os.environ["TAKES_ROOT"] = tmp
        self.addCleanup(lambda: os.environ.__setitem__("TAKES_ROOT", old_root) if old_root is not None else os.environ.pop("TAKES_ROOT", None))
        os.makedirs(os.path.join(tmp, "Café"))
        buf = io.StringIO()
        with patch.object(t.sys, "stdout", buf):
            t.handle({"jsonrpc": "2.0", "id": 7, "method": "tools/call",
                      "params": {"name": "list_projects", "arguments": {}}})
        msg = json.loads(buf.getvalue())
        text = msg["result"]["content"][0]["text"]
        self.assertNotIn("\n", text)
        self.assertIn("Café", text)
        self.assertEqual(text, json.dumps(json.loads(text), separators=(",", ":"), ensure_ascii=False))


if __name__ == "__main__":
    unittest.main()
