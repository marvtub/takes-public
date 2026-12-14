"""The disk image layout check stays active when Python optimization is enabled."""
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SOURCE = Path(__file__).resolve().parents[2] / "scripts/public/dmg/test-layout.sh"


@unittest.skipUnless(SOURCE.is_file(), "The public export omits its disk image tooling")
class DMGLayout(unittest.TestCase):
    def test_invalid_layout_fails_with_python_optimization(self):
        validator = re.search(r"<<'PY'\n(.*?)\nPY(?:\n|$)", SOURCE.read_text(), re.DOTALL)
        self.assertIsNotNone(validator)

        with tempfile.TemporaryDirectory() as folder:
            fixture = Path(folder)
            (fixture / "ds_store.py").write_text('''import ast
from pathlib import Path

class Store(dict):
    def __enter__(self):
        return self

    def __exit__(self, *_):
        pass

class DSStore:
    @staticmethod
    def open(path, mode):
        return Store(ast.literal_eval(Path(path).read_text()))
''')
            layout = fixture / ".DS_Store"
            layout.write_text(repr({
                "Takes.app": {"Iloc": (999, 999)},
                "Applications": {"Iloc": (470, 158)},
                "How to open Takes after installing.webloc": {"Iloc": (320, 232)},
            }))
            env = os.environ | {"PYTHONOPTIMIZE": "1", "PYTHONPATH": str(fixture)}
            result = subprocess.run(
                [sys.executable, "-", str(layout)], input=validator.group(1), env=env,
                capture_output=True, text=True, timeout=10,
            )

        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Takes.app is in the wrong position", result.stderr)


if __name__ == "__main__":
    unittest.main()
