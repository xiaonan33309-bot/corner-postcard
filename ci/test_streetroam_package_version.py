import datetime as dt
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest


class InternalVersionTests(unittest.TestCase):
    def test_package_must_match_requested_version_and_build(self):
        verifier = Path(__file__).with_name("streetroam-verify.py")
        team, profile_id = "FIXTURE", "fixture-profile"
        bundle = "dev.streetroam.walk"
        entitlements = {
            "application-identifier": team + "." + bundle,
            "com.apple.developer.team-identifier": team,
            "get-task-allow": False,
            "beta-reports-active": True,
            "com.apple.developer.icloud-container-identifiers": ["iCloud." + bundle],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.ubiquity-kvstore-identifier": team + "." + bundle,
        }
        now = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
        profile = {
            "Entitlements": entitlements, "ApplicationIdentifierPrefix": [team], "TeamIdentifier": [team],
            "UUID": profile_id, "Platform": ["iOS"],
            "CreationDate": now - dt.timedelta(days=1), "ExpirationDate": now + dt.timedelta(days=1),
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "unpacked/Payload/StreetRoam.app"
            app.mkdir(parents=True)
            model = app / "AnimeStudent.mlmodelc"
            model.mkdir()
            (model / "model.bin").write_bytes(b"fixture")
            (root / "profile.plist").write_bytes(plistlib.dumps(profile))
            (root / "signed-entitlements.plist").write_bytes(plistlib.dumps(entitlements))
            env = {**os.environ, "TEAM": team, "PROFILE_UUID": profile_id, "BUILD": "7",
                   "RELEASE_VERSION": "1.1", "DISTRIBUTION_MODE": "internal"}
            for version, build, valid in [("1.1", "7", True), ("0.1.0", "7", False), ("1.1", "6", False)]:
                with self.subTest(version=version, build=build):
                    info = {"CFBundleIdentifier": bundle, "CFBundleSupportedPlatforms": ["iPhoneOS"],
                            "CFBundleShortVersionString": version, "CFBundleVersion": build}
                    (app / "Info.plist").write_bytes(plistlib.dumps(info))
                    result = subprocess.run([sys.executable, str(verifier), "package", directory],
                                            env=env, capture_output=True, text=True)
                    if valid:
                        self.assertEqual(result.returncode, 0, result.stderr)
                    else:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("version and build", result.stderr)
