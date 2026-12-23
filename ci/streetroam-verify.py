"""Fail closed for the single app and current entitlement set in this project."""
import datetime as dt
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

stage, directory = sys.argv[1:]
work = Path(directory)
bundle = "dev.streetroam.walk"
team = os.environ["TEAM"]
uuid = os.environ["PROFILE_UUID"]
distribution = os.environ.get("DISTRIBUTION_MODE", "internal")
store = distribution == "app-store"
if distribution not in ("app-store", "internal"):
    raise SystemExit("Unknown distribution mode")

def read(path):
    return plistlib.loads(path.read_bytes())

def require(ok, description):
    if not ok:
        raise SystemExit("StreetRoam validation failed: " + description)

p = read(work / "profile.plist")
ent = p["Entitlements"]
prefixes = p["ApplicationIdentifierPrefix"]
require(len(prefixes) == 1, "ambiguous App ID prefix")
app_id = prefixes[0] + "." + bundle
require(p["TeamIdentifier"] == [team] and ent["com.apple.developer.team-identifier"] == team, "team")
require(p["UUID"].upper() == uuid.upper() and "iOS" in p["Platform"], "profile identity/platform")
now = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
require(p["CreationDate"] <= now < p["ExpirationDate"], "profile validity")
require(ent["application-identifier"] == app_id, "explicit StreetRoam App ID")
require("ProvisionedDevices" not in p and not p.get("ProvisionsAllDevices"), "App Store distribution")
require(ent.get("get-task-allow") is False and ent.get("beta-reports-active") is True, "TestFlight profile")

if stage == "profile":
    identities = re.findall(r'^\s*\d+\) ([a-fA-F0-9]{40}) "([^"]+)"', (work / "identities").read_text(), re.M)
    require(len(identities) == 1, "exactly one currently valid code-signing identity")
    sha1, label = identities[0]
    require(label.startswith("Apple Distribution: ") and label.endswith(f"({team})"), "distribution identity")
    certs = [der for der in p["DeveloperCertificates"]
             if hashlib.sha256(der).hexdigest() == os.environ["CERT_SHA256"].lower()
             and hashlib.sha1(der).hexdigest() == sha1.lower()]
    require(len(certs) == 1, "approved profile certificate matches imported identity")
    leaf = work / "leaf.der"
    leaf.write_bytes(certs[0])
    subject = subprocess.check_output(["openssl", "x509", "-inform", "DER", "-in", str(leaf),
                                       "-noout", "-subject", "-nameopt", "sep_multiline,sname"], text=True)
    require(re.search(r"^\s*OU\s*=\s*" + re.escape(team) + r"\s*$", subject, re.M), "certificate team OU")
    (work / "identity").write_text(sha1)
    options = dict(method="app-store-connect", destination="export", signingStyle="manual",
                   signingCertificate=sha1, provisioningProfiles={bundle: uuid}, teamID=team,
                   manageAppVersionAndBuildNumber=False, testFlightInternalTestingOnly=not store)
    (work / "options.plist").write_bytes(plistlib.dumps(options))
elif stage == "package":
    payload = work / "unpacked/Payload"
    app = payload / "StreetRoam.app"
    require(list(payload.glob("*.app")) == [app] and not list(app.rglob("*.appex")), "single application")
    info = read(app / "Info.plist")
    require(info["CFBundleIdentifier"] == bundle and info["CFBundleSupportedPlatforms"] == ["iPhoneOS"],
            "device app identity")
    release_version = os.environ["RELEASE_VERSION"]
    require(info["CFBundleShortVersionString"] == release_version and info["CFBundleVersion"] == os.environ["BUILD"],
            "version and build")
    model = app / "AnimeStudent.mlmodelc"
    require(model.is_dir() and any(p.is_file() and p.stat().st_size for p in model.rglob("*")),
            "compiled offline anime model")
    if store:
        executable = (app / info["CFBundleExecutable"]).read_bytes()
        require(all(marker not in executable for marker in (b"StreetRoam-TestRuns", b"StreetRoam-TestExports", b"StreetRoamStoreMedia")),
                "test diagnostics or media export in App Store binary")
        require(not any((app / name).exists() for name in ("StreetRoamViolet.usdz", "StreetRoamViolet.poses", "VioletSurface")),
                "legacy character resources in App Store binary")
    signed = read(work / "signed-entitlements.plist")
    require(signed["application-identifier"] == app_id and signed["com.apple.developer.team-identifier"] == team,
            "signed app identity")
    require(not signed.get("get-task-allow") and signed.get("beta-reports-active") is True, "release entitlements")
    require(set(signed.get("keychain-access-groups", [])) <= {app_id}, "keychain scope")
    # 街角地图: one CloudKit container in production, and iCloud key-value storage for the traveller card.
    container = "iCloud.dev.streetroam.walk"
    require(signed.get("com.apple.developer.icloud-container-identifiers") == [container], "iCloud container")
    require(signed.get("com.apple.developer.icloud-services") == ["CloudKit"], "iCloud services")
    require(signed.get("com.apple.developer.icloud-container-environment") == "Production", "CloudKit production")
    require(signed.get("com.apple.developer.ubiquity-kvstore-identifier") == app_id, "key-value store scope")
    allowed = {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
               "beta-reports-active", "keychain-access-groups", "com.apple.developer.icloud-container-identifiers",
               "com.apple.developer.icloud-services", "com.apple.developer.icloud-container-environment",
               "com.apple.developer.ubiquity-kvstore-identifier"}
    unexpected = set(signed) - allowed
    require(not unexpected, "unexpected entitlement requires review: " + ", ".join(sorted(unexpected)))
else:
    raise SystemExit("Unknown validation stage")
