"""Both install and renewal must skip iPads, even when they are listed first."""
import json
from pathlib import Path
import subprocess
import sys
import unittest


def pick(*devices):
    data = {"result": {"devices": [{"hardwareProperties": device} for device in devices]}}
    return subprocess.check_output(
        [sys.executable, Path(__file__).resolve().parents[1] / "iphone.py"],
        input=json.dumps(data), text=True).strip()


class PhoneSelectionTests(unittest.TestCase):
    ipad = dict(platform="iOS", reality="physical", deviceType="iPad", udid="tablet")
    simulator = dict(platform="iOS", reality="simulated", deviceType="iPhone", udid="sim")
    phone = dict(platform="iOS", reality="physical", deviceType="iPhone", udid="phone")

    def test_selects_physical_iphone(self):
        self.assertEqual(pick(self.ipad, self.simulator, self.phone), "phone")

    def test_no_iphone_means_no_install(self):
        self.assertEqual(pick(self.ipad, self.simulator), "")


if __name__ == "__main__":
    unittest.main()
