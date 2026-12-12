#!/usr/bin/env python3
"""Native SwiftUI frame smoke test; macOS + Xcode and the installed project Pods.

Run from the repo root: python3 Tests/verify-cast-header-ui.py --output /tmp/ui-results
Linux: --preflight checks instrumentation/parser and validator only. It never
claims to have rendered iOS. No changes to the checkout or existing simulators.
The temporary app uses the real ContentView and Google Cast control with local
synthetic controller state. This does not test a TV session or real VoiceOver.
"""
import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
APP = "app.example.castbridge"
CASES = ("idle", "sources", "connect", "playing", "narrow", "ax", "rejoin")
DOCK = ("dock-audio", "skip-back", "toggle-playback", "skip-forward", "dock-subtitles")


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def command(*args, capture=False, **kwargs):
    done = subprocess.run(args, text=True, check=True, stdout=subprocess.PIPE if capture else None, **kwargs)
    return done.stdout.strip() if capture else None


def instrument(scratch):
    base = ROOT / "CastRemote"
    app = (base / "CastRemoteApp.swift").read_text()
    fixture = (ROOT / "Tests/CastHeaderSmoke.swift").read_text()
    # Do not replace AppDelegate, CastButton, ContentView or any media logic.
    first = app.index("@main struct CastRemoteApp:")
    last = app.index("struct CastButton:", first)
    (scratch / "CastRemoteApp.swift").write_text(app[:first] + fixture + "\n" + app[last:])
    view = (base / "ContentView.swift").read_text()
    ids = ['"cast-settings"', '"cast-device"', '"return-stremio"', '"open-stremio"',
           '"browse-sources"', '"toggle-playback"', '"playback-timeline"', '"source-compatible-only"',
           'forward ? "skip-forward" : "skip-back"', 'audio ? "dock-audio" : "dock-subtitles"']
    for key in ids:
        token = ".accessibilityIdentifier(" + key + ")"
        require(view.count(token) == 1, "Missing or ambiguous control " + key)
        view = view.replace(token, token + ".smokeFrame(" + key + ")")
    (scratch / "ContentView.swift").write_text(view)
    require("CastButton().castHeaderControl()" in view and '.accessibilityLabel("Impostazioni")' in view,
            "Expected header controls not found")


def check(report):
    mode = report["mode"]
    boxes = report["frames"]
    x, y, w, h = boxes["viewport"]
    if mode in ("narrow", "ax"):
        require(abs(w - 320) <= 1, "Narrow-width fixture did not take effect")

    def get(name, match=None):
        left, top, width, height = boxes[name]
        require(width >= 43.5 and height >= 43.5, f"{name} hit area below 44 pt: {boxes[name]}")
        require(x - 1 <= left and left + width <= x + w + 1, f"{name} escaped viewport")
        if match:
            require(abs(width - match) <= 0.5 and abs(height - match) <= 0.5,
                    f"{name} size {width}x{height}, expected {match}x{match}")
        return left, top, width, height

    settings = get("cast-settings", 44)
    cast = get("cast-device", 44)
    native = report["buttons"]
    require(len(native) == 1, "Exactly one native Cast button must be on screen")
    require(native[0]["edges"] and all(abs(n - 44) <= 0.5 for n in native[0]["size"]),
            f"Native Cast hit target mismatch: {native}")
    require(y - 1 <= settings[1] and cast[1] + 44 <= y + h + 1, "Header or Cast button not visible")
    if mode == "connect":
        require(cast[1] > settings[1] + 44, "Connect action must be in the bottom dock")
    else:
        require(abs(settings[1] - cast[1]) <= 0.5, "Icons not aligned")
        require(abs(abs(settings[0] - cast[0]) - 54) <= 0.5, "Expected 10 pt gap")
    if mode == "idle":
        get("open-stremio")
    else:
        back = get("return-stremio")
        if mode == "ax":
            require(settings[1] >= back[1] + back[3] - 1, "Large text did not reflow to its own row")
    if mode == "sources":
        get("source-compatible-only")
    if mode in ("playing", "narrow", "ax", "rejoin"):
        get("browse-sources")
        slider = get("playback-timeline")
        row = sorted(get(key) for key in DOCK)
        require(all(a[0] + a[2] <= b[0] + 0.5 for a, b in zip(row, row[1:])),
                "Overlapping transport controls")
        require(all(slider[1] + slider[3] <= top + 1 and top + height <= y + h + 1
                    for _, top, _, height in row), "Clipped or overlapping player dock")


def test_validator():
    # Synthetic results only to catch regressions in the test itself.
    report = {"mode": "narrow", "buttons": [{"size": [44, 44], "edges": True}], "frames": {
        "viewport": [0, 0, 320, 600], "cast-settings": [204, 12, 44, 44],
        "cast-device": [258, 12, 44, 44], "return-stremio": [16, 8, 160, 44],
        "browse-sources": [200, 190, 90, 44], "playback-timeline": [60, 458, 200, 44],
        **{key: [22 + 55 * i, 508, 44, 44] for i, key in enumerate(DOCK)}}}
    check(report)
    for name, bad in [("cast-settings", [204, 12, 64, 44]), ("cast-device", [258, 10, 44, 44]),
                      ("dock-audio", [60, 508, 44, 44]), ("skip-back", [77, 508, 40, 44])]:
        try:
            check({**report, "frames": {**report["frames"], name: bad}})
        except RuntimeError:
            continue
        raise RuntimeError("Validator missed geometry regression: " + name)


def simulate(root, output):
    # Derive a matching device and installed runtime but never boot, reset or
    # install the app on any pre-existing simulator.
    def sim(*args, **kwargs):
        return command("xcrun", "simctl", *args, **kwargs)

    devices = json.loads(sim("list", "devices", "available", "-j", capture=True))["devices"]
    phones = [(runtime, d["deviceTypeIdentifier"]) for runtime, entries in devices.items()
              for d in entries if d.get("deviceTypeIdentifier") and ".iPhone-" in d["deviceTypeIdentifier"]]
    require(phones, "No available iPhone simulator runtime")
    runtime, model = max(phones, key=lambda p: tuple(int(x) for x in p[0].split(".iOS-")[-1].split("-")))
    udid = sim("create", "CastBridgeSmoke-" + uuid.uuid4().hex[:8], model, runtime, capture=True)
    require(str(uuid.UUID(udid)) == udid.lower(), "Unexpected simulator id")
    try:
        sim("bootstatus", udid, "-b")
        sim("install", udid, str(root / "derived/Build/Products/Release-iphonesimulator/CastRemote.app"))
        data = Path(sim("get_app_container", udid, APP, "data", capture=True)) / "Documents"
        output.mkdir(parents=True, exist_ok=True)
        for mode in CASES:
            path = data / f"ui-{mode}.json"
            sim("launch", udid, APP, env={**os.environ, "SIMCTL_CHILD_CAST_UI_CASE": mode})
            for _ in range(120):
                if path.exists():
                    break
                time.sleep(0.25)
            require(path.exists(), f"{mode}: no result from the isolated app")
            report = json.loads(path.read_text())
            require(report["mode"] == mode, "Wrong fixture")
            shutil.copyfile(path, output / path.name)
            sim("io", udid, "screenshot", str(output / f"fixture-{mode}.png"))
            check(report)
            print(f"PASS iOS SwiftUI fixture: {mode}", flush=True)
            sim("terminate", udid, APP)
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
        sim("delete", udid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preflight", action="store_true", help="No build or simulator")
    parser.add_argument("--output", type=Path, default=Path(os.environ.get("RUNNER_TEMP", tempfile.gettempdir())) / "cast-header-results")
    args = parser.parse_args()
    test_validator()
    with tempfile.TemporaryDirectory(prefix="cast-header-") as work:
        root = Path(work)
        if args.preflight:
            instrument(root)
            command("swiftc", "-frontend", "-parse", "-swift-version", "5",
                    "-target", "arm64-apple-ios16.1-simulator",
                    str(root / "CastRemoteApp.swift"), str(root / "ContentView.swift"))
            print("PASS instrumentation, Swift parser, validator only. No iOS execution.")
            return
        require(platform.system() == "Darwin", "Native run needs macOS and Xcode; use --preflight on Linux.")
        require((ROOT / "CastRemote.xcworkspace").is_dir() and (ROOT / "Pods").is_dir(),
                "Run after the normal project pod install step")
        for name in ("CastRemote", "CastRemote.xcworkspace", "CastRemote.xcodeproj", "CastLiveActivity"):
            shutil.copytree(ROOT / name, root / name, symlinks=True)
        for name in ("Pods", "Podfile", "Podfile.lock", "Sources", "Shared", "Resources", "ThirdParty",
                     "ThirdPartyLicenses", "ThirdPartyNotices", "THIRD_PARTY_NOTICES.md"):
            if (ROOT / name).exists():
                (root / name).symlink_to(ROOT / name)
        instrument(root / "CastRemote")
        command("xcodebuild", "-workspace", "CastRemote.xcworkspace", "-scheme", "CastRemote",
                "-configuration", "Release", "-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator",
                "ARCHS=" + platform.machine(), "ONLY_ACTIVE_ARCH=YES", "-jobs", "1",
                "-derivedDataPath", str(root / "derived"), "SWIFT_ENABLE_EXPLICIT_MODULES=NO",
                "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "build", cwd=root)
        simulate(root, args.output.resolve())


if __name__ == "__main__":
    main()
