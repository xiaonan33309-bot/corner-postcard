"""Picks the tests for the files a branch changed compared with main, for ios.yml.

Writes `tests` to the step's outputs, separated by spaces. Empty means every test: when a change can reach any screen, or
when a file is not listed below. The full run before a merge covers what this choice leaves out."""

import json
import os
import re
import urllib.request
from pathlib import Path

UNIT = Path("Tests/StreetRoamTests")
UI = Path("Tests/StreetRoamUITests/StreetRoamUITests.swift")
UI_CLASS = "StreetRoamUITests/StreetRoamUITests"

START = ["testWelcomeIssuesTravellerCardThenOpensTheMap"]
CAMERA = ["testCameraScreenShowsLabelledControls", "testAICompositionGuidesWithoutAButtonPress"]
SHOOT = ["testShootChooseLayoutWriteAndComeBack", "testAFailedDrawingCanBeTriedAgain"]
MINE = ["testKeptPostcardsAreInMine", "testSwipingBetweenPostcardsAndTheButtonsInMine", "testManyPublishedPostcards"]
TRAVELLER = ["testDeletingTheTravellerCardStartsOver"]
MAP = ["testOfflineMapSaysSoAndTheAppStillOpens", "testOwnMapShowsCardsOnBothSidesOfThePacific",
       "testTheMapStandsIn3DCloseUpAndLiesFlatFurtherAway", "testTheMapTurnsWithThePhoneAndShowsTheWayToAPostcard"]
UPDATE = ["testAModelUpdateStaysOutOfTheWay"]
BACK = ["testSwipingFromTheLeftEdgeGoesBack"]
POSTCARD = ["PostcardTests", "PlaceWordsTests", "MessageSamplerTests", "PostmarkPlacementTests", "PictureFocusTests", "PostmarkDrawingTests"]

# The first line that fits a file counts, so files come before their folder. A name that starts with "test" is a UI test,
# any other a class of unit tests. None: the file reaches every screen, so everything is tested.
AREAS = [
    ("App/Assist/", ["ShotCoachTests"] + CAMERA),
    ("App/Camera/PlaceFinder.swift", ["PostcardTests"] + MAP),
    ("App/Camera/", ["PostcardTests"] + CAMERA + SHOOT),
    ("App/Rendering/", ["ModelPackTests", "ModelUpdateTests", "PortraitPassTests", "PostcardTests"] + SHOOT),
    ("App/Models/", ["ModelPackTests", "ModelUpdateTests"] + UPDATE),
    ("App/Identity/", ["SharedMapTests", "PostcardTests"] + START + TRAVELLER),
    ("App/Postcard/", POSTCARD + SHOOT + MINE),
    ("App/Map/MineScreen.swift", ["SharedMapTests"] + MINE + TRAVELLER),
    ("App/Map/PublishedPostcards.swift", ["SharedMapTests"] + MINE),
    ("App/Map/MapPostcardPopup.swift", ["SharedMapTests"] + MINE + MAP),
    ("App/Map/PublishSheet.swift", ["SharedMapTests"] + SHOOT + MINE),
    ("App/Map/", ["SharedMapTests"] + MAP),
    ("App/Screens/ModelUpdateCard.swift", ["ModelUpdateTests"] + UPDATE),
    ("App/Screens/CameraScreen.swift", ["PostcardTests"] + CAMERA + SHOOT),
    ("App/Screens/HomeScreen.swift", ["PostcardTests"] + MINE + MAP + BACK),
    ("App/Screens/Album", ["PostcardTests"] + MINE),
    ("App/Screens/DevelopScreen.swift", ["PostcardTests"] + SHOOT),
    ("App/Screens/ComposeSheet.swift", ["PostcardTests"] + SHOOT),
    ("App/Screens/SignaturePad.swift", ["PostcardTests"] + SHOOT),
    ("App/Screens/PostcardScreen.swift", ["PostcardTests"] + SHOOT + MINE),
    ("App/Screens/PostcardPage.swift", ["PostcardTests"] + SHOOT + MINE),
    ("App/Screens/ZoomViewer.swift", ["PostcardTests"] + SHOOT + MINE),
    ("App/", None),
    ("Tests/Fixtures/", ["ModelPackTests"]),
    ("Tests/", None),
]
# Every run compiles the app and checks its translations; these files need no more than that.
COMPILED_ONLY = ("App/Localizable.xcstrings", "App/InfoPlist.xcstrings", "StreetRoam.xcodeproj/")


def changed_test_functions(source, patch):
    """The tests whose lines a patch touches; None when it touches what several tests share."""
    lines = source.splitlines()
    owner, current = [], None
    for line in lines:
        if found := re.match(r"    func (test\w+)\(", line):
            current = found[1]
        owner.append(current)
        if line == "    }":
            current = None
    def counts(line):
        # Blank lines and comments change no test; a new test brings its comment and @MainActor above it.
        return line[1:].strip() and not line[1:].strip().startswith(("//", "@"))

    touched, number = set(), 0
    for line in patch.splitlines():
        if found := re.match(r"@@ -\S+ \+(\d+)", line):
            number = int(found[1])
        elif line.startswith("+"):
            if counts(line):
                touched.add(owner[number - 1])
            number += 1
        elif line.startswith("-"):
            # The removed line stood between these two.
            if counts(line):
                around = [owner[i] for i in (number - 2, number - 1) if 0 <= i < len(owner)]
                touched.add(next((name for name in around if name), None))
        elif not line.startswith("\\"):
            number += 1
    return None if None in touched else touched


def choose(files, root=Path(".")):
    """Test names for xcodebuild's -only-testing; [] means every test."""
    ui_source = (root / UI).read_text(encoding="utf-8")
    ui_tests = set(re.findall(r"    func (test\w+)\(", ui_source))
    classes = {}
    for path in sorted((root / UNIT).glob("*.swift")):
        source = path.read_text(encoding="utf-8")
        # Compiled only for its own kind of run.
        if "STREETROAM_MODEL_INSTALL" not in source:
            classes[(UNIT / path.name).as_posix()] = re.findall(r"^final class (\w+): XCTestCase", source, re.M)
    known = ui_tests | {name for names in classes.values() for name in names}

    chosen = set()
    for file in files:
        name = file["filename"]
        if name.startswith(COMPILED_ONLY) or not name.startswith(("App/", "Tests/")):
            continue
        if name == UI.as_posix():
            functions = changed_test_functions(ui_source, file["patch"]) if file.get("patch") else None
            chosen |= ui_tests if functions is None else functions
        elif name.startswith(UNIT.as_posix() + "/"):
            chosen |= set(classes.get(name, []))
        elif name.endswith("LanguageScreensUITests.swift"):
            print("The screens in every language have a run of their own: language_screens.")
        else:
            tests = next(tests for start, tests in AREAS if name.startswith(start))
            if tests is None:
                print(f"{name} can reach any screen: every test runs.")
                return []
            chosen |= set(tests)
    if missing := chosen - known:
        print(f"No longer in the project: {', '.join(sorted(missing))}. Every test runs; update ci/changed_tests.py.")
        return []
    # A run without tests would only compile, so the app is at least opened once.
    chosen = chosen or set(START)
    return sorted(f"{UI_CLASS}/{t}" if t in ui_tests else f"StreetRoamTests/{t}" for t in chosen)


def main():
    url = "{GITHUB_API_URL}/repos/{GITHUB_REPOSITORY}/compare/main...{GITHUB_SHA}".format(**os.environ)
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}",
                                                   "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        files = json.load(response)["files"]
    # GitHub lists at most 300 files.
    tests = choose(files) if len(files) < 300 else []
    print("\n".join(tests) or "Every test")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"tests={' '.join(tests)}\n")


if __name__ == "__main__":
    main()
