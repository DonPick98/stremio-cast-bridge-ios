"""Prepare and, when explicitly enabled, publish a tested Classic candidate."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import zipfile


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def prepare(ipa):
    with zipfile.ZipFile(ipa) as archive:
        root = "Payload/CastRemote.app/"
        require(archive.testzip() is None, "Damaged IPA")
        require(not any(p.endswith((".mobileprovision", ".p12", ".pem")) for p in archive.namelist()), "Signing material")
        info = plistlib.loads(archive.read(root + "Info.plist"))
        widget = plistlib.loads(archive.read(root + "PlugIns/CastLiveActivity.appex/Info.plist"))
    require(info["CastBridgeUpdateChannel"] == "classic", "Wrong channel")
    require(info["CFBundleIdentifier"] == info["CastBridgeCanonicalBundleID"] == "app.example.castbridge", "Unexpected application")
    require(info["CastBridgeReceiverAppID"] == "CC1AD845", "Unexpected receiver")
    for field in ("CFBundleVersion", "CFBundleShortVersionString"):
        require(info[field] == widget[field], "Widget version mismatch")
    version = info["CFBundleShortVersionString"]
    minimum = info["MinimumOSVersion"]
    for field in (version, minimum):
        require(re.fullmatch(r"[0-9]+\.[0-9]+(\.[0-9]+)?", field), "Invalid version")
    build = int(info["CFBundleVersion"])
    require(0 < build <= 2147483647 and 1048576 < ipa.stat().st_size <= 524288000, "Invalid build")
    require(ipa.name == f"CastBridge-{build}-unsigned.ipa", "Build mismatch")
    manifest = ipa.with_name("cast-bridge-update.json")
    manifest.write_text(json.dumps(dict(version=version, build=build, minimumIOS=minimum,
        bundleIdentifier=info["CFBundleIdentifier"], asset=ipa.name,
        sha256=hashlib.sha256(ipa.read_bytes()).hexdigest()), indent=2) + "\n")
    return build, version, manifest


def publish(ipa, build, version, manifest):
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    require(repo == "DonPick98/stremio-cast-bridge-ios" and os.environ["GITHUB_REF"] == "refs/heads/test/classic-1-0", "Wrong branch")
    tag = f"classic-{build}"

    def api(path, *args):
        return json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/{path}", *args]))

    def check_head():
        require(api("git/ref/heads/test/classic-1-0")["object"]["sha"] == sha, "Branch advanced")

    check_head()
    for release in api("releases?per_page=100"):
        if release["tag_name"] == tag:
            require(release["target_commitish"] == sha and release["prerelease"] and not release["draft"], "Build already reserved. Never overwrite an IPA.")
            return
    draft = api("releases", "-X", "POST", "-f", "tag_name="+tag, "-f", "target_commitish="+sha,
                "-f", f"name=Cast Bridge Classic {version} ({build})", "-F", "draft=true", "-F", "prerelease=true",
                "-f", "body=Build Classic di prova per SideStore e AltStore Classic. IPA non firmata.")
    subprocess.run(["gh", "release", "upload", tag, str(ipa), str(manifest), "-R", repo], check=True)
    path = "releases/" + str(draft["id"])
    row = api(path)
    require(row["draft"] and row["prerelease"] and row["target_commitish"] == sha and len(row["assets"]) == 2, "Unexpected draft")
    for f in (ipa, manifest):
        item = next(a for a in row["assets"] if a["name"] == f.name)
        require(item["digest"] == "sha256:"+hashlib.sha256(f.read_bytes()).hexdigest(), "Digest mismatch")
    check_head()
    result = api(path, "-X", "PATCH", "-F", "draft=false", "-F", "prerelease=true", "-f", "make_latest=false")
    require(result["prerelease"] and not result["draft"], "Publication failed")
    print(result["html_url"])


if __name__ == "__main__":
    ipa, = Path(".").glob("CastBridge-*-unsigned.ipa")
    metadata = prepare(ipa)
    if sys.argv[1:] == ["--publish"]:
        publish(ipa, *metadata)
