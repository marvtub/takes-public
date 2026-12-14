"""run_parallel.py: a chunk leaves the environment as it found it (2026-10-22)."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_parallel  # noqa: E402

REPO = Path(__file__).resolve().parents[2]


class Leaky(unittest.TestCase):
    """Takes a variable away and adds one, as test_site_rules took TAKES_PAGE_SHOTS away."""

    def test_changes_the_environment(self):
        if os.environ.get("TAKES_LEAK_TEST") != "1":
            self.skipTest("run only by RunParallel")
        os.environ.pop("TAKES_PAGE_SHOTS", None)
        os.environ["TAKES_LEAKED"] = "1"


class RunParallel(unittest.TestCase):
    def test_a_chunk_puts_the_environment_back(self):
        keep = dict(os.environ)
        try:
            os.environ.update({"TAKES_PAGE_SHOTS": "off", "TAKES_LEAK_TEST": "1"})
            ids, ran, skipped, bad, _, _ = run_parallel.run(["test_run_parallel.Leaky.test_changes_the_environment"])
            self.assertEqual((ran, skipped, bad), (1, 0, []))
            # Without it, the next class in that worker opened Chrome for page screenshots.
            self.assertEqual(os.environ.get("TAKES_PAGE_SHOTS"), "off")
            self.assertNotIn("TAKES_LEAKED", os.environ)
        finally:
            os.environ.clear()
            os.environ.update(keep)

    def test_filtered_test_sh_runs_only_swift_and_metal_runs_once(self):
        test_sh = REPO / "test.sh"
        src = test_sh.read_text()
        self.assertEqual(src.count("-scheme TakesEmbed"), 1)
        syntax = subprocess.run(["bash", "-n", str(test_sh)], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "scripts").mkdir()
            (root / "ios").mkdir()
            (root / "bin").mkdir()
            shutil.copy2(test_sh, root / "test.sh")
            (root / "scripts/test-queue.sh").write_text(
                'LOW=(env)\ntakes_on_exit() { :; }\nqueue_wait() { echo queue >> "$LOG"; }\ntook() { :; }\n'
            )
            for rel in ("scripts/test-queue-tests.sh", "ios/check-outbox.sh", "ios/check-voice-polling.sh"):
                p = root / rel
                p.write_text('#!/bin/bash\necho "%s" >> "$LOG"\n' % rel)
                p.chmod(0o755)
            for name, body in (
                ("python3", 'echo "python3 $*" >> "$LOG"'),
                ("swift", 'echo "swift $*" >> "$LOG"'),
                ("xcode-select", 'echo /Applications/Xcode.app/Contents/Developer'),
            ):
                p = root / "bin" / name
                p.write_text("#!/bin/bash\n" + body + "\n")
                p.chmod(0o755)
            log = root / "calls.log"
            env = dict(os.environ, PATH=str(root / "bin") + ":/usr/bin:/bin", LOG=str(log))
            res = subprocess.run(["bash", str(root / "test.sh"), "--filter", "Demo"],
                                 cwd=root, env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            lines = log.read_text().splitlines()
            self.assertEqual(lines, ["swift test --filter Demo"])


if __name__ == "__main__":
    unittest.main()
