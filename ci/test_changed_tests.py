import re
import unittest
from pathlib import Path

import changed_tests

ROOT = Path(__file__).resolve().parent.parent
UI = changed_tests.UI_CLASS + "/"


def choose(*names, **patches):
    return changed_tests.choose([{"filename": n} for n in names] +
                                [{"filename": changed_tests.UI.as_posix(), "patch": p} for p in patches.values()], ROOT)


class ChangedTests(unittest.TestCase):
    def test_every_name_in_the_table_exists(self):
        ui = (ROOT / changed_tests.UI).read_text(encoding="utf-8")
        units = "".join(p.read_text(encoding="utf-8") for p in (ROOT / changed_tests.UNIT).glob("*.swift"))
        for _, tests in changed_tests.AREAS:
            for name in tests or []:
                self.assertIn(f"func {name}(" if name.startswith("test") else f"class {name}:",
                              ui if name.startswith("test") else units)

    def test_every_ui_test_belongs_to_an_area(self):
        ui = (ROOT / changed_tests.UI).read_text(encoding="utf-8")
        listed = {t for _, tests in changed_tests.AREAS for t in tests or []}
        self.assertEqual(set(re.findall(r"    func (test\w+)\(", ui)) - listed, set())

    def test_an_area_runs_only_its_own_tests(self):
        self.assertEqual(choose("App/Assist/ShotCoach.swift", "README.md", "StreetRoam.xcodeproj/project.pbxproj"),
                         ["StreetRoamTests/ShotCoachTests",
                          UI + "testAICompositionGuidesWithoutAButtonPress", UI + "testCameraScreenShowsLabelledControls"])

    def test_shared_and_new_app_files_run_everything(self):
        for name in ("App/Screens/AppModel.swift", "App/Design/Theme.swift", "App/Info.plist", "App/New/Thing.swift"):
            self.assertEqual(choose("App/Assist/ShotCoach.swift", name), [])

    def test_a_change_outside_the_app_only_opens_it(self):
        self.assertEqual(choose("README.md", "ci/localization/de.json"),
                         [UI + "testWelcomeIssuesTravellerCardThenOpensTheMap"])

    def test_a_changed_unit_test_file_runs_its_classes(self):
        self.assertEqual(choose("Tests/StreetRoamTests/PostmarkTests.swift"),
                         ["StreetRoamTests/PostmarkDrawingTests", "StreetRoamTests/PostmarkPlacementTests"])

    def test_a_changed_ui_test_runs_alone_and_a_shared_helper_runs_all(self):
        lines = (ROOT / changed_tests.UI).read_text(encoding="utf-8").splitlines()
        test = next(i for i, l in enumerate(lines, 1) if "func testKeptPostcardsAreInMine(" in l)
        helper = next(i for i, l in enumerate(lines, 1) if "func openCamera(" in l)
        inside = f"@@ -{test + 1},1 +{test + 1},2 @@\n {lines[test]}\n+{lines[test + 1]}"
        self.assertEqual(choose(a=inside), [UI + "testKeptPostcardsAreInMine"])
        removed = f"@@ -{test + 1},2 +{test + 1},1 @@\n {lines[test]}\n-        gone()"
        self.assertEqual(choose(a=removed), [UI + "testKeptPostcardsAreInMine"])
        comment = f"@@ -{test - 1},1 +{test - 1},3 @@\n {lines[test - 2]}\n+    // A comment above the test.\n+{lines[test - 1]}"
        self.assertNotIn(UI + "testCameraScreenShowsLabelledControls", choose(a=comment))
        shared = f"@@ -{helper + 1},1 +{helper + 1},1 @@\n-        old()\n+{lines[helper]}"
        self.assertGreater(len(choose(a=shared)), 10)


if __name__ == "__main__":
    unittest.main()
