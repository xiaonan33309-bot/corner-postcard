"""Collect the two app-rendered UI regions from the simulator or its persistent test attachments."""
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess

names = ("home-entrances-ui.png", "album-playback-ui.png", "postcard-ui.png", "compose-ui.png",
         "ai-coach-ui.png")
optional_pages = ("home-screen-review.png", "scan-instructions-content-review.png")


def valid_png(path):
    if not path.is_file():
        return False
    with path.open("rb") as source:
        header = source.read(24)
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        return False
    width, height = struct.unpack(">II", header[16:24])
    return width == 1206 and height > 0


def main():
    temp = Path(os.environ["RUNNER_TEMP"])
    output = temp / "streetroam-store-media"
    output.mkdir()
    container = subprocess.run(
        ["xcrun", "simctl", "get_app_container", os.environ["ROAM_SIM_UDID"], "dev.streetroam.walk", "data"],
        capture_output=True, text=True)
    if container.returncode == 0 and container.stdout.strip():
        cache = Path(container.stdout.strip()) / "Library/Caches/StreetRoamStoreMedia"
        for name in names + optional_pages:
            if valid_png(cache / name):
                shutil.copyfile(cache / name, output / name)

    missing = [name for name in names if not (output / name).is_file()]
    if missing:
        attachments = temp / "store-media-attachments"
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments",
                        "--path", str(temp / "StreetRoam.xcresult"), "--output-path", str(attachments)], check=True)
        manifest = json.loads((attachments / "manifest.json").read_text())
        for name in missing:
            candidates = set()
            for test in manifest:
                for item in test.get("attachments", []):
                    # Xcode may append a timestamp and UUID to the suggested name.
                    suggestion = item.get("suggestedHumanReadableName", "")
                    if suggestion == name or suggestion.startswith(Path(name).stem + "_") or suggestion.startswith(name + "_"):
                        file = attachments / Path(item["exportedFileName"]).name
                        if valid_png(file):
                            candidates.add(file)
            if len(candidates) != 1:
                raise SystemExit("Missing or ambiguous offscreen render: " + name)
            shutil.copyfile(candidates.pop(), output / name)
    print("Collected " + ", ".join(names))


if __name__ == "__main__":
    main()
