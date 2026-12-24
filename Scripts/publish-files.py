#!/usr/bin/env python3
"""Puts the files of a release on https://dl.damirka.space, where the sites and the IDE look for them.

    Scripts/publish-files.py 0.9.1 <folder with the files of the release>

ide/<version>/ gets the files, then ide/latest.json names them, so it never points to a file that is not there yet.
This version and the newest other one stay; older ones are only on GitHub.

Needs the AWS CLI and R2_ENDPOINT, R2_BUCKET, AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
"""

import datetime
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

SITE = "https://dl.damirka.space"
GITHUB = "https://github.com/Damirka1/ChillIt-IDE/releases"
ROOT = "ide"
FILES = {
    "macos-arm64": "ChillIt-{}-arm64.dmg",
    "windows-x64": "ChillIt-{}-windows-x64-setup.exe",
    "windows-x64-zip": "ChillIt-{}-windows-x64.zip",
    "linux-x64": "ChillIt-{}-linux-x64.AppImage",
    "linux-x64-tar": "ChillIt-{}-linux-x64.tar.gz",
}


def aws(*arguments):
    command = ["aws", "--endpoint-url", os.environ["R2_ENDPOINT"], "--region", "auto", *arguments]
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout


def order(version):
    return tuple(int(part) for part in version.split("."))


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        while part := file.read(1 << 20):
            digest.update(part)
    return digest.hexdigest()


def notes(version):
    """The section of the changelog about this version, without its title."""
    text = (pathlib.Path(__file__).parent.parent / "CHANGELOG.md").read_text(encoding="utf-8")
    found = re.search(rf"^## {re.escape(version)}\b[^\n]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    return found[1].strip() if found else ""


def main():
    version, folder = sys.argv[1], pathlib.Path(sys.argv[2])
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        sys.exit(f"Not a version: {version}")
    names = {key: name.format(version) for key, name in FILES.items()}
    if missing := [name for name in names.values() if not (folder / name).is_file()]:
        sys.exit("Missing files: " + ", ".join(missing))
    bucket = os.environ["R2_BUCKET"]

    files = {}
    for key, name in names.items():
        path, target = folder / name, f"{ROOT}/{version}/{name}"
        size = path.stat().st_size
        print(f"Uploading {name} ({size / 1e6:.0f} MB)", flush=True)
        aws("s3", "cp", str(path), f"s3://{bucket}/{target}", "--no-progress", "--cache-control", "public, max-age=3600")
        stored = json.loads(aws("s3api", "head-object", "--bucket", bucket, "--key", target, "--output", "json"))
        if stored["ContentLength"] != size:
            sys.exit(f"{name}: {stored['ContentLength']} bytes arrived instead of {size}")
        files[key] = {"name": name, "url": f"{SITE}/{target}", "size": size, "sha256": sha256(path)}

    latest = {
        "version": version,
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d"),
        "page": f"{GITHUB}/tag/v{version}",
        "history": GITHUB,
        "notes": notes(version),
        "files": files,
    }
    with tempfile.TemporaryDirectory() as temporary:
        path = pathlib.Path(temporary) / "latest.json"
        path.write_text(json.dumps(latest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        aws("s3", "cp", str(path), f"s3://{bucket}/{ROOT}/latest.json", "--no-progress",
            "--content-type", "application/json; charset=utf-8", "--cache-control", "public, max-age=60")
    print(f"The latest version is {version}", flush=True)

    listed = json.loads(aws("s3api", "list-objects-v2", "--bucket", bucket, "--prefix", f"{ROOT}/", "--delimiter", "/",
                            "--output", "json") or "{}")
    folders = [entry["Prefix"].split("/")[1] for entry in listed.get("CommonPrefixes") or []]
    others = sorted((name for name in folders if re.fullmatch(r"\d+\.\d+\.\d+", name) and name != version), key=order)
    for old in others[:-1]:
        print(f"Removing {old}", flush=True)
        aws("s3", "rm", f"s3://{bucket}/{ROOT}/{old}/", "--recursive", "--only-show-errors")


main()
