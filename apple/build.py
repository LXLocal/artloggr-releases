"""Build the ArtLoggr Apple web wrappers using Xcode's SDKs."""

import json
import platform as host_platform
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
NAME = "ArtLoggr"
BUNDLE_ID = "com.artloggr.app"
IOS_MIN = "16.0"
MAC_MIN = "12.3"
ORIENTATIONS = [
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
]


def run(*args):
    subprocess.run(args, check=True)


def compile_app(sdk, target, executable, debug=False):
    sdk_path = subprocess.check_output(
        ("xcrun", "--sdk", sdk, "--show-sdk-path"), text=True
    ).strip()
    flags = ["-D", "DEBUG"] if debug else ["-O"]
    run("xcrun", "--sdk", sdk, "swiftc", "-parse-as-library", "-swift-version", "5",
        "-sdk", sdk_path, "-target", target, *flags, ROOT / "ArtLoggr.swift", "-o", executable)


def app_info(version):
    return {
        "CFBundleName": NAME,
        "CFBundleDisplayName": NAME,
        "CFBundleExecutable": NAME,
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": version,
    }


def ios_app(out, version, simulator):
    sdk = "iphonesimulator" if simulator else "iphoneos"
    platform = "iPhoneSimulator" if simulator else "iPhoneOS"
    app_root = out if simulator else out / "Payload"
    app = app_root / f"{NAME}.app"
    app.mkdir(parents=True)
    icons = out / "Assets.xcassets" / "AppIcon.appiconset"
    icons.mkdir(parents=True)
    run("sips", "-z", "1024", "1024", ROOT / "AppIcon.png", "--out", icons / "AppIcon.png")
    (icons.parent / "Contents.json").write_text(json.dumps({"info": {"version": 1, "author": "xcode"}}))
    (icons / "Contents.json").write_text(json.dumps({
        "info": {"version": 1, "author": "xcode"},
        "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
    }))
    icon_plist = out / "icons.plist"
    run("xcrun", "--sdk", sdk, "actool", icons.parent, "--compile", app,
        "--platform", sdk, "--minimum-deployment-target", IOS_MIN,
        "--target-device", "iphone", "--target-device", "ipad", "--app-icon", "AppIcon",
        "--output-partial-info-plist", icon_plist)
    info = app_info(version) | plistlib.loads(icon_plist.read_bytes()) | {
        "MinimumOSVersion": IOS_MIN,
        "CFBundleSupportedPlatforms": [platform],
        "UIDeviceFamily": [1, 2],
        "LSRequiresIPhoneOS": True,
        "UILaunchScreen": {},
        "UISupportedInterfaceOrientations": ORIENTATIONS,
        "UISupportedInterfaceOrientations~ipad": [*ORIENTATIONS, "UIInterfaceOrientationPortraitUpsideDown"],
        "WKAppBoundDomains": ["artloggr.com", "www.artloggr.com"],
    }
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    variant = "-simulator" if simulator else ""
    arch = host_platform.machine() if simulator else "arm64"
    compile_app(sdk, f"{arch}-apple-ios{IOS_MIN}{variant}", app / NAME, debug=simulator)
    if simulator:
        run("codesign", "--force", "--sign", "-", app)
    else:
        # The user's sideloading app signs this device build with their own account.
        run("codesign", "--remove-signature", app / NAME)
        run("xcrun", "vtool", "-show-build", app / NAME)
    return app


def mac_app(out, version):
    app = out / f"{NAME}.app"
    contents = app / "Contents"
    binaries = contents / "MacOS"
    resources = contents / "Resources"
    binaries.mkdir(parents=True)
    resources.mkdir()
    iconset = out / "ArtLoggr.iconset"
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            suffix = "@2x" if scale == 2 else ""
            pixels = str(size * scale)
            run("sips", "-z", pixels, pixels, ROOT / "AppIcon.png",
                "--out", iconset / f"icon_{size}x{size}{suffix}.png")
    run("iconutil", "-c", "icns", iconset, "-o", resources / "ArtLoggr.icns")
    info = app_info(version) | {
        "CFBundleIconFile": "ArtLoggr",
        "LSMinimumSystemVersion": MAC_MIN,
        "NSHighResolutionCapable": True,
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    slices = [out / f"{NAME}-{arch}" for arch in ("arm64", "x86_64")]
    for arch, binary in zip(("arm64", "x86_64"), slices):
        compile_app("macosx", f"{arch}-apple-macosx{MAC_MIN}", binary)
    executable = binaries / NAME
    run("lipo", "-create", *slices, "-output", executable)
    run("lipo", executable, "-verify_arch", "arm64", "x86_64")
    run("codesign", "--force", "--sign", "-", app)
    run("codesign", "--verify", "--strict", app)
    return app


def main():
    version, output = sys.argv[1:]
    if not re.fullmatch(r"[1-9][0-9]{0,3}\.[0-9]{1,2}\.[0-9]{1,2}", version):
        raise SystemExit("Expected an Apple-compatible major.minor.patch version")
    out = Path(output).resolve()
    work = out / "work"
    assets = out / "assets"
    assets.mkdir(parents=True)
    ios = ios_app(work / "device", version, simulator=False)
    ios_app(work / "simulator", version, simulator=True)
    # An IPA must have only the Payload directory at its root.
    run("ditto", "-c", "-k", "--keepParent", "--norsrc", ios.parent, assets / "ArtLoggr.ipa")
    mac = mac_app(work / "mac", version)
    run("ditto", "-c", "-k", "--keepParent", mac, assets / "ArtLoggr-macOS.zip")


if __name__ == "__main__":
    main()
