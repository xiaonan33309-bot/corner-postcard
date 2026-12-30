"""Prepare a booted iPhone for the StreetRoam XCTest job."""

import json
import os
import subprocess
import time
from uuid import UUID


IPHONE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-"
PREFERRED_TYPE = IPHONE_TYPE + "15-Pro-Max"
IOS_RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-"


def major_minor(version):
    return tuple(int(part) for part in (version + ".0").split(".")[:2])


def installed_runtimes(minimum, sdk):
    # A fresh runner can start CoreSimulator before its runtimes are registered, and its first answer can take over a minute.
    for attempt in range(3):
        try:
            inventory = json.loads(subprocess.check_output(
                ["xcrun", "simctl", "list", "-j"], text=True, timeout=120
            ))
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            reason = str(error)
        else:
            ios = [r for r in inventory["runtimes"] if r["identifier"].startswith(IOS_RUNTIME)]
            eligible = [r for r in ios if r["isAvailable"] and
                        major_minor(minimum) <= major_minor(r["version"]) <= major_minor(sdk)]
            if eligible:
                eligible.sort(key=lambda r: major_minor(r["version"]), reverse=True)
                return inventory, eligible
            reason = ", ".join(f"{r['name']} (available={r['isAvailable']})" for r in ios) or "none"
        if attempt < 2:
            time.sleep(3)
    raise SystemExit(f"No usable iOS runtime for deployment target {minimum} and SDK {sdk}. "
                     f"CoreSimulator reported: {reason}")


def select_device(inventory, runtimes):
    for runtime in runtimes:
        phones = []
        for device in inventory["devices"].get(runtime["identifier"], []):
            kind = device.get("deviceTypeIdentifier")
            is_phone = kind.startswith(IPHONE_TYPE) if kind else device["name"].startswith("iPhone ")
            if device["isAvailable"] and is_phone:
                phones.append(device)
        if phones:
            phone = min(phones, key=lambda d: (d["state"] != "Booted",
                                                d.get("deviceTypeIdentifier") != PREFERRED_TYPE,
                                                d["name"], d["udid"]))
            return phone["udid"], phone["name"], runtime["name"]

    # Some runner images install an iOS runtime without creating a device.
    for runtime in runtimes:
        types = runtime.get("supportedDeviceTypes")
        if types is None:
            # Older inventories lack per-runtime types. The 15 Pro Max supports iOS 17+.
            types = [t for t in inventory.get("devicetypes", [])
                     if t["identifier"] == PREFERRED_TYPE and major_minor(runtime["version"]) >= (17, 0)]
        phones = [t for t in types if t["identifier"].startswith(IPHONE_TYPE)]
        if phones:
            model = min(phones, key=lambda t: (t["identifier"] != PREFERRED_TYPE, t["identifier"]))
            udid = subprocess.check_output(
                ["xcrun", "simctl", "create", "StreetRoam-CI", model["identifier"], runtime["identifier"]],
                text=True, timeout=45
            ).strip()
            return udid, model["name"], runtime["name"]
    raise SystemExit("No supported iPhone type on the installed runtimes: " +
                     ", ".join(r["name"] for r in runtimes))


def main():
    settings = json.loads(subprocess.check_output(
        ["xcodebuild", "-project", "StreetRoam.xcodeproj", "-target", "StreetRoam",
         "-configuration", "Debug", "-sdk", "iphonesimulator", "-showBuildSettings", "-json"],
        text=True, timeout=45
    ))[0]["buildSettings"]
    inventory, runtimes = installed_runtimes(settings["IPHONEOS_DEPLOYMENT_TARGET"], settings["SDK_VERSION"])
    raw_udid, model, runtime = select_device(inventory, runtimes)
    udid = str(UUID(raw_udid)).upper()
    print(f"Booting {model} on {runtime} ({udid})", flush=True)
    # The first start of a new simulator takes several minutes on a busy Mac.
    subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True, timeout=600)
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as env:
        print(f"ROAM_SIM_UDID={udid}", file=env)


if __name__ == "__main__":
    main()
