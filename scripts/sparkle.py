"""Check a local DMG or sync the latest public GitHub release into appcast.xml."""

import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import tempfile
import time
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
from xml.dom import minidom
from xml.sax.saxutils import escape

REPO = "Andrescmm/anti-away"
ROOT = Path(__file__).resolve().parents[1]
FEED = ROOT / "appcast.xml"
INFO = plistlib.loads((ROOT / "AntiAway/Resources/Info.plist").read_bytes())
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def latest_version(release):
    tag = release["tag_name"]
    require(not release["draft"] and not release["prerelease"] and
            re.fullmatch("v" + VERSION, tag), "Expected a stable vX.Y.Z release")
    return tag[1:]


def download_url(version):
    return f"https://github.com/{REPO}/releases/download/v{version}/AntiAway-{version}.dmg"


def fetch(url, limit):
    return subprocess.check_output([
        "curl", "--proto", "=https", "-fsSL", "--retry", "3", "--max-time", "90",
        "--max-filesize", str(limit), url,
    ])


def download(release, url, limit):
    asset, = [a for a in release["assets"] if a["name"] == url.split("/")[-1]]
    require(asset["state"] == "uploaded" and asset["browser_download_url"] == url
            and 0 < asset["size"] <= limit, "Invalid GitHub asset")
    data = fetch(url, limit)
    require(len(data) == asset["size"] and
            "sha256:" + hashlib.sha256(data).hexdigest() == asset["digest"],
            "GitHub size or digest mismatch")
    return data


def inspect_dmg(dmg, signature, version):
    # Authenticate the exact bytes before mounting anything from a release.
    subprocess.run(["xcrun", "swift", ROOT / "scripts/verify_update.swift",
                    INFO["SUPublicEDKey"], signature, dmg], check=True)
    subprocess.run(["xcrun", "stapler", "validate", dmg], check=True)
    with tempfile.TemporaryDirectory() as mount:
        subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                        "-mountpoint", mount, dmg], check=True)
        try:
            app = Path(mount) / "AntiAway.app"
            subprocess.run(["codesign", "--verify", "--deep", "--strict",
                            '-R=anchor apple generic and certificate leaf[subject.OU] = "9XV8H38HB4"',
                            app], check=True)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        finally:
            subprocess.run(["hdiutil", "detach", mount], check=True)
    require(info["CFBundleIdentifier"] == "com.fizzsoftware.AntiAway"
            and info["CFBundleShortVersionString"] == version
            and info["SUPublicEDKey"] == INFO["SUPublicEDKey"]
            and info["SUFeedURL"] == INFO["SUFeedURL"], "Unexpected app identity or version")
    return info["CFBundleVersion"], info["LSMinimumSystemVersion"]


def update_feed(xml, version, build, minimum, length, signature, notes, published):
    require(re.fullmatch(VERSION, version) and re.fullmatch("[1-9][0-9]*", build)
            and re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", minimum), "Invalid version metadata")
    doc = minidom.parseString(xml)
    channel, = doc.getElementsByTagName("channel")
    items = channel.getElementsByTagName("item")
    current = items[0]

    def value(item, name):
        return item.getElementsByTagNameNS(SPARKLE, name)[0].firstChild.data

    url = download_url(version)
    if value(current, "shortVersionString") == version:
        enclosed, = current.getElementsByTagName("enclosure")
        require(value(current, "version") == build
                and value(current, "minimumSystemVersion") == minimum
                and enclosed.getAttribute("url") == url
                and enclosed.getAttribute("length") == str(length)
                and enclosed.getAttributeNS(SPARKLE, "edSignature") == signature,
                "Published version differs from the existing feed")
        return xml

    for item in items:
        require(int(build) > int(value(item, "version")) and
                tuple(map(int, version.split("."))) >
                tuple(map(int, value(item, "shortVersionString").split("."))),
                "Version and build must both increase")

    # Keep previous entries and CDATA intact. Notes are text, never XML markup.
    fragment = minidom.parseString(f'''<item xmlns:sparkle="{SPARKLE}">
            <title>{version}</title>
            <pubDate>{format_datetime(published)}</pubDate>
            <link>https://github.com/{REPO}</link>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
            <description sparkle:format="markdown">{escape(notes)}</description>
            <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{escape(signature)}"/>
        </item>''').documentElement
    fragment.removeAttribute("xmlns:sparkle")
    channel.insertBefore(doc.importNode(fragment, deep=True), current)
    channel.insertBefore(doc.createTextNode("\n        "), current)
    for old in items[4:]:
        if old.previousSibling.nodeType == old.TEXT_NODE:
            channel.removeChild(old.previousSibling)
        channel.removeChild(old)
    result = doc.toxml(encoding="utf-8", standalone=True).replace(b"?><rss", b"?>\n<rss", 1)
    minidom.parseString(result)
    return result


def prepare(xml, version, dmg, signature, published):
    build, minimum = inspect_dmg(dmg, signature, version)
    notes = (ROOT / f"docs/release-notes/AntiAway-{version}.md").read_text()
    updated = update_feed(xml, version, build, minimum, dmg.stat().st_size,
                          signature, notes, published)
    print(f"Verified AntiAway {version} ({build}), minimum macOS {minimum}")
    return updated


def latest_release(expected):
    api = f"repos/{REPO}/releases/latest"
    # Shared runners can exhaust the unauthenticated GitHub API quota.
    # Only gh needs a token. Download and verify assets as a public client.
    token = os.environ.pop("GH_TOKEN", None)
    for attempt in range(4):
        if attempt:
            time.sleep(15)
        if token:
            raw = subprocess.check_output(["gh", "api", api],
                                          env={**os.environ, "GH_TOKEN": token})
        else:
            raw = fetch("https://api.github.com/" + api, 2_000_000)
        release = json.loads(raw)
        if not expected or release["tag_name"] == expected:
            return release
    raise ValueError("Published tag is not GitHub Latest. Check the release before retrying.")


def sync(xml, expected=None):
    release = latest_release(expected)
    version = latest_version(release)
    url = download_url(version)
    with tempfile.TemporaryDirectory() as tmp:
        dmg = Path(tmp) / f"AntiAway-{version}.dmg"
        dmg.write_bytes(download(release, url, 100 * 1024 * 1024))
        if any(a["name"] == dmg.name + ".sig" for a in release["assets"]):
            signature = download(release, url + ".sig", 1024).decode("ascii").strip()
        else:
            # Existing releases predate .sig assets. Only recheck a published entry.
            current = minidom.parseString(xml).getElementsByTagName("enclosure")[0]
            require(current.getAttribute("url") == url, "Missing DMG signature asset")
            signature = current.getAttributeNS(SPARKLE, "edSignature")
        published = datetime.fromisoformat(release["published_at"].replace("Z", "+00:00"))
        return prepare(xml, version, dmg, signature, published)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", metavar="VERSION", help="Validate locally without publishing")
    mode.add_argument("--sync", action="store_true", help="Update appcast.xml from GitHub")
    args = parser.parse_args()
    original = FEED.read_bytes()
    if args.check:
        require(re.fullmatch(VERSION, args.check), "Expected X.Y.Z")
        path = ROOT / f"build/AntiAway-{args.check}.dmg"
        prepare(original, args.check, path, path.with_suffix(".dmg.sig").read_text().strip(),
                datetime.now(timezone.utc))
    else:
        updated = sync(original, os.environ.get("SPARKLE_RELEASE_TAG"))
        if updated != original:
            FEED.write_bytes(updated)
            print("Updated appcast.xml")
        else:
            print("appcast.xml is already up to date")
