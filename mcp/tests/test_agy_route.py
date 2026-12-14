"""Video work asks Antigravity's CLI (agy) first when it is installed, and the Gemini key only when agy fails."""
import json
import os
import stat
import tempfile
import unittest
from unittest import mock

import takes_mcp as m

FAKE = """#!/bin/sh
# A stand-in agy: logs its folder and arguments, answers like agy --output-format json.
pwd > "$AGY_LOG"; ls >> "$AGY_LOG"; printf '%%s\\n' "$@" >> "$AGY_LOG"
%s
"""


class AgyRoute(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.log = os.path.join(self.tmp, "log")
        self.clip = os.path.join(self.tmp, "Secret Name.mp4")
        open(self.clip, "wb").write(b"not really a video")
        self.env = mock.patch.dict(os.environ, {"AGY_LOG": self.log})
        self.env.start()

    def tearDown(self):
        self.env.stop()

    def fake(self, body):
        p = os.path.join(self.tmp, "agy")
        open(p, "w").write(FAKE % body)
        os.chmod(p, os.stat(p).st_mode | stat.S_IEXEC)
        os.environ["TAKES_AGY"] = p
        return p

    def test_agy_answers_and_never_sees_the_file_name(self):
        answer = {"name": "Desk Typing", "summary": "Typing.", "shots": [], "tags": ["desk"], "setting": "office",
                  "people": "one man", "camera": "static", "mood": "calm", "best_uses": [], "best_moments": []}
        self.fake("echo '%s'" % json.dumps({"result": json.dumps(answer)}))
        with mock.patch.object(m, "gemini_key", return_value=None):
            got = m.gemini_call(self.clip, "video/mp4", None)
        self.assertEqual(got["name"], "Desk Typing")
        log = open(self.log).read()
        self.assertIn("input.mp4", log)
        self.assertNotIn("Secret Name", log)
        self.assertIn("--json-schema", log)
        self.assertIn("--output-format", log)

    def test_falls_back_to_the_key_when_agy_fails(self):
        self.fake("echo 'quota exceeded' >&2; exit 1")
        with mock.patch("urllib.request.urlopen", side_effect=ValueError("key path reached")):
            with self.assertRaisesRegex(ValueError, "key path reached"):
                m.gemini_call(self.clip, "video/mp4", "k")

    def test_agy_fails_and_no_key_says_both(self):
        self.fake("exit 1")
        with self.assertRaisesRegex(ValueError, "Antigravity failed and there is no Gemini key"):
            m.gemini_call(self.clip, "video/mp4", None)

    def test_off_means_off(self):
        os.environ["TAKES_AGY"] = "off"
        self.assertIsNone(m.agy_cmd())
        with mock.patch.object(m, "gemini_key", return_value=None):
            self.assertFalse(m.gemini_ready())

    def test_agy_alone_makes_video_work_ready(self):
        self.fake("exit 0")
        with mock.patch.object(m, "gemini_key", return_value=None):
            self.assertTrue(m.gemini_ready())


if __name__ == "__main__":
    unittest.main()
