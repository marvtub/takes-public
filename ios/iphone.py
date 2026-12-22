"""Print the paired iPhone UDID from devicectl's device list, or nothing."""
import json
import sys

try:
    devices = json.load(sys.stdin)["result"]["devices"]
except (ValueError, KeyError, TypeError):
    sys.exit("Could not read the device list from devicectl.")

for device in devices:
    hw = device.get("hardwareProperties", {})
    # devicectl reports iPads as iOS too.
    if hw.get("deviceType") == "iPhone" and hw.get("reality") == "physical":
        print(hw["udid"])
        break
