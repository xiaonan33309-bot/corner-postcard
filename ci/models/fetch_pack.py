#!/usr/bin/env python3
"""Downloads a published model pack: fetch_pack.py <pack id> <folder>."""
import hashlib
import json
import pathlib
import sys
import urllib.request

MANIFEST = "https://github.com/xiaonan33309-bot/streetroam-support/releases/latest/download/manifest.json"


def main():
    pack_id, folder = sys.argv[1], pathlib.Path(sys.argv[2])
    with urllib.request.urlopen(MANIFEST) as response:
        packs = json.load(response)["packs"]
    pack = next((p for p in packs if p["id"] == pack_id), None)
    if pack is None:
        sys.exit(f"No pack {pack_id} in the manifest.")
    for file in pack["files"]:
        target = folder / file["path"]
        if folder.resolve() not in target.resolve().parents:
            sys.exit(f"Unsafe path {file['path']}.")
        target.parent.mkdir(parents=True, exist_ok=True)
        urllib.request.urlretrieve(file["url"], target)
        if hashlib.sha256(target.read_bytes()).hexdigest() != file["sha256"]:
            sys.exit(f"{file['path']} arrived damaged.")
    print(f"{pack_id} version {pack['version']}: {sum(f['size'] for f in pack['files']) / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
