"""open_in_app starts Takes with the user's own HOME, never a test's scratch one (2026-11-27): `open`
passes its environment to an app it starts, and Finish setup then found no Claude sign-in."""
import os
import pwd
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import takes_mcp as t  # noqa: E402


class OpenInApp(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self._run = t.subprocess.run
        t.subprocess.run = lambda args, **kw: self.calls.append((args, kw))
        self._env = dict(os.environ)
        os.environ["HOME"] = "/tmp/fixture/home"
        os.environ["TMPDIR"] = "/tmp/fixture/tmp"

    def tearDown(self):
        t.subprocess.run = self._run
        os.environ.clear()
        os.environ.update(self._env)

    def test_opens_with_the_users_home(self):
        t.open_in_app("/x/My Session")
        args, kw = self.calls[0]
        self.assertEqual(args, ["open", "-g", "takes://open?path=/x/My%20Session"])
        self.assertEqual(kw["env"]["HOME"], pwd.getpwuid(os.getuid()).pw_dir)
        self.assertNotIn("TMPDIR", kw["env"])


if __name__ == "__main__":
    unittest.main()
