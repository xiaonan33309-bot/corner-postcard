import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import select_ios_simulator as simulator


UDID = "5D187203-405D-4E7A-A867-D85FA7E3FD3C"
MODEL = {"identifier": simulator.PREFERRED_TYPE, "name": "iPhone 15 Pro Max"}
IPAD = "com.apple.CoreSimulator.SimDeviceType.iPad-A16"


def runtime(version="18.5", available=True):
    return {"identifier": simulator.IOS_RUNTIME + version.replace(".", "-"),
            "name": "iOS " + version, "version": version, "isAvailable": available,
            "supportedDeviceTypes": [{"identifier": IPAD, "name": "iPad"}, MODEL]}


class SimulatorSelectionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.env = Path(temporary.name) / "github-env"
        self.env.touch()
        self.enter_patch(patch.dict(os.environ, GITHUB_ENV=str(self.env)))
        self.output = self.enter_patch(patch.object(subprocess, "check_output"))
        self.boot = self.enter_patch(patch.object(subprocess, "run"))
        self.sleep = self.enter_patch(patch.object(simulator.time, "sleep"))
        self.settings = json.dumps([{"buildSettings": {"SDK_VERSION": "18.5", "IPHONEOS_DEPLOYMENT_TARGET": "17.0"}}])

    def enter_patch(self, mock_patch):
        self.addCleanup(mock_patch.stop)
        return mock_patch.start()

    def inventory(self, runtimes, phones=()):
        groups = {runtimes[0]["identifier"]: list(phones)} if runtimes else {}
        return json.dumps({"runtimes": runtimes, "devicetypes": [MODEL], "devices": groups})

    def assert_handoff(self):
        self.boot.assert_called_once_with(["xcrun", "simctl", "bootstatus", UDID, "-b"], check=True, timeout=150)
        self.assertEqual(self.env.read_text().splitlines(), ["ROAM_SIM_UDID=" + UDID])

    def test_reuse_available_booted_iphone(self):
        phone = {"name": "CI phone", "deviceTypeIdentifier": simulator.IPHONE_TYPE + "16e",
                 "udid": UDID, "state": "Booted", "isAvailable": True}
        devices = [dict(phone, udid="unused", isAvailable=False),
                   dict(phone, udid="unused", name="iPhone alias", deviceTypeIdentifier=IPAD),
                   dict(phone, udid="unused", state="Shutdown", deviceTypeIdentifier=simulator.PREFERRED_TYPE),
                   phone]
        self.output.side_effect = [self.settings, self.inventory([runtime()], devices)]
        simulator.main()
        self.assertEqual(self.output.call_count, 2)
        self.assert_handoff()

    def test_cold_registry_creates_one_iphone_when_the_runtime_appears(self):
        self.output.side_effect = [self.settings, self.inventory([]), self.inventory([runtime()]), UDID + "\n"]
        simulator.main()
        commands = [call.args[0] for call in self.output.call_args_list]
        self.assertEqual(commands[1:3], [["xcrun", "simctl", "list", "-j"]] * 2)
        self.assertEqual(commands[3:], [["xcrun", "simctl", "create", "StreetRoam-CI",
                                         MODEL["identifier"], runtime()["identifier"]]])
        self.assert_handoff()

    def test_legacy_inventory_can_use_a_compatible_installed_type(self):
        older = runtime("17.5")
        del older["supportedDeviceTypes"]
        self.output.side_effect = [self.settings, self.inventory([older]), UDID]
        simulator.main()
        self.assertIn(older["identifier"], self.output.call_args.args[0])
        self.assert_handoff()

    def test_no_compatible_runtime_stops_before_creation_or_boot(self):
        unusable = self.inventory([runtime("16.4"), runtime("26.0"), runtime(available=False)])
        self.output.side_effect = [self.settings, unusable, unusable, unusable]
        with self.assertRaisesRegex(SystemExit, "No usable iOS runtime"):
            simulator.main()
        self.assertEqual(self.output.call_count, 4)
        self.boot.assert_not_called()
        self.assertEqual(self.env.read_text(), "")

    def test_boot_failure_does_not_export_a_destination(self):
        self.output.side_effect = [self.settings, self.inventory([runtime()]), UDID]
        self.boot.side_effect = subprocess.CalledProcessError(1, "bootstatus")
        with self.assertRaises(subprocess.CalledProcessError):
            simulator.main()
        self.assertEqual(self.env.read_text(), "")


if __name__ == "__main__":
    unittest.main()
