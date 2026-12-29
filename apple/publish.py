"""Upload verified Apple assets, then point the public AltSource at the tagged IPA."""

import base64
import hashlib
import json
import plistlib
import subprocess
import sys
from pathlib import Path
from zipfile import ZipFile

REPO = "LXLocal/artloggr-releases"
RAW = f"https://raw.githubusercontent.com/{REPO}/main"
ICON = f"{RAW}/apple/AppIcon.png"
ASSETS = ("ArtLoggr.ipa", "ArtLoggr-macOS.zip")


def gh(*args, data=None):
    return subprocess.check_output(("gh", *args), input=data, text=True, encoding="utf-8")


def source_entry(ipa, release):
    with ZipFile(ipa) as archive:
        if archive.testzip():
            raise ValueError("IPA archive failed integrity check")
        plist = plistlib.loads(archive.read("Payload/ArtLoggr.app/Info.plist"))
        if any(not name.startswith("Payload/ArtLoggr.app/") and name != "Payload/"
               for name in archive.namelist()):
            raise ValueError("Unexpected IPA archive layout")
        if "Payload/ArtLoggr.app/ArtLoggr" not in archive.namelist():
            raise ValueError("Missing iOS executable")
    version = plist["CFBundleShortVersionString"]
    if f"v{version}" != release["tag_name"] or plist["CFBundleSupportedPlatforms"] != ["iPhoneOS"]:
        raise ValueError("The IPA version or platform does not match its release")
    if plist["CFBundleIdentifier"] != "com.artloggr.app":
        raise ValueError("Unexpected bundle ID")
    return {
        "version": version,
        "buildVersion": plist["CFBundleVersion"],
        "date": release["published_at"],
        "downloadURL": f"https://github.com/{REPO}/releases/download/v{version}/{ipa.name}",
        "size": ipa.stat().st_size,
        "sha256": hashlib.sha256(ipa.read_bytes()).hexdigest(),
        "minOSVersion": plist["MinimumOSVersion"],
    }


def publish(tag, directory):
    endpoint = f"repos/{REPO}/releases/tags/{tag}"
    release = json.loads(gh("api", endpoint))
    if release["draft"] or release["prerelease"] or not release["published_at"]:
        raise ValueError("Choose a published stable release")
    version = source_entry(directory / ASSETS[0], release)
    with ZipFile(directory / ASSETS[1]) as archive:
        mac_plist = plistlib.loads(archive.read("ArtLoggr.app/Contents/Info.plist"))
        if archive.testzip() or mac_plist["CFBundleShortVersionString"] != version["version"]:
            raise ValueError("macOS archive failed validation")
        archive.getinfo("ArtLoggr.app/Contents/MacOS/ArtLoggr")

    existing = {asset["name"]: asset for asset in release["assets"]}
    sums = directory / "APPLE-SHA256SUMS.txt"
    sums.write_text("".join(
        f"{hashlib.sha256((directory / name).read_bytes()).hexdigest()}  {name}\n" for name in ASSETS
    ), encoding="utf-8")
    for name in (*ASSETS, sums.name):
        path = directory / name
        digest = "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()
        if (asset := existing.get(name)) and asset.get("state") == "uploaded":
            if asset["digest"] != digest:
                raise ValueError(f"{name} already exists with different bytes. Publish a new version.")
            continue
        if asset:
            gh("api", "--method", "DELETE", f"repos/{REPO}/releases/assets/{asset['id']}")
        gh("release", "upload", tag, str(path), "--repo", REPO)

    endpoint = f"repos/{REPO}/contents/apps.json"
    listing = json.loads(gh("api", f"repos/{REPO}/contents?ref=main"))
    current = next((item for item in listing if item["name"] == "apps.json"), None)
    previous = []
    if current:
        metadata = json.loads(gh("api", endpoint + "?ref=main"))
        current = metadata
        previous = json.loads(base64.b64decode(metadata["content"]))["apps"][0]["versions"]
    versions = [entry for entry in previous if entry["version"] != version["version"]]
    versions.append(version)
    versions.sort(key=lambda entry: tuple(map(int, entry["version"].split("."))), reverse=True)
    source = {
        "name": "ArtLoggr",
        "identifier": "com.artloggr.source",
        "subtitle": "Official ArtLoggr downloads",
        "iconURL": ICON,
        "website": "https://artloggr.com/",
        "apps": [{
            "name": "ArtLoggr",
            "bundleIdentifier": "com.artloggr.app",
            "developerName": "ArtLoggr",
            "iconURL": ICON,
            "localizedDescription": "Log, rate, and share the art and media you love.",
            "appPermissions": {"entitlements": [], "privacy": {}},
            "versions": versions,
        }],
        "news": [],
    }
    content = (json.dumps(source, indent=2) + "\n").encode()
    if current and base64.b64decode(current["content"]) == content:
        return
    body = {
        "message": f"Publish ArtLoggr Apple source for {tag}",
        "content": base64.b64encode(content).decode("ascii"),
        "branch": "main",
    }
    if current:
        body["sha"] = current["sha"]
    print(gh("api", "--method", "PUT", endpoint, "--input", "-", "--jq", ".content.download_url",
             data=json.dumps(body)).strip())


if __name__ == "__main__":
    publish(sys.argv[1], Path(sys.argv[2]).resolve())
