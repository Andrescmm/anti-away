import hashlib
import json
import unittest
from datetime import datetime, timezone
from unittest.mock import patch
from xml.etree import ElementTree as ET

from scripts import sparkle

NS = "{" + sparkle.SPARKLE + "}"
DATE = datetime(2026, 12, 22, tzinfo=timezone.utc)
NOTES = "New & improved <feature> ]]> </description><item/>"
SIG = "A" * 86 + "=="
XML = f"""<rss xmlns:sparkle="{sparkle.SPARKLE}" version="2.0">
    <channel>
        <title>AntiAway</title>
        <item>
            <sparkle:version>10</sparkle:version>
            <sparkle:shortVersionString>1.2.4</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
            <description><![CDATA[old & signed]]></description>
            <enclosure url="{sparkle.download_url('1.2.4')}" length="3" sparkle:edSignature="{SIG}"/>
        </item>
    </channel>
</rss>""".encode()


def update(xml=XML, version="1.2.5", build="11", signature=SIG):
    return sparkle.update_feed(xml, version, build, "14.0", 3, signature, NOTES, DATE)


def asset(suffix, data):
    url = sparkle.download_url("1.2.5") + suffix
    return dict(name=url.split("/")[-1], browser_download_url=url, state="uploaded",
                size=len(data), digest="sha256:" + hashlib.sha256(data).hexdigest())


class SparkleTests(unittest.TestCase):
    def setUp(self):
        env = patch.dict(sparkle.os.environ, GH_TOKEN="")
        env.start()
        self.addCleanup(env.stop)
        self.release = dict(tag_name="v1.2.5", draft=False, prerelease=False,
                            published_at="2026-12-22T00:00:00Z",
                            assets=[asset("", b"dmg"), asset(".sig", SIG.encode())])

    def test_preserves_history_and_escapes_notes(self):
        xml = update()
        self.assertEqual(update(xml), xml)
        self.assertIn(b"<![CDATA[old & signed]]>", xml)
        new, old = ET.fromstring(xml).findall("channel/item")
        self.assertEqual(new.findtext("description"), NOTES)
        self.assertEqual(new.findtext(NS + "version"), "11")
        self.assertEqual(new.find("enclosure").get(NS + "edSignature"), SIG)
        self.assertEqual(old.find("enclosure").get("url"), sparkle.download_url("1.2.4"))

    def test_limits_history_to_five(self):
        xml = XML
        for n in range(5, 11):
            xml = update(xml, f"1.2.{n}", str(n + 6))
        items = ET.fromstring(xml).findall("channel/item")
        self.assertEqual([item.findtext(NS + "version") for item in items],
                         ["16", "15", "14", "13", "12"])

    def test_rejects_downgrade_reused_build_or_replaced_asset(self):
        for version, build in [("1.2.3", "11"), ("1.2.5", "10"), ("1.2.4", "11")]:
            with self.assertRaises(ValueError):
                update(version=version, build=build)
        with self.assertRaises(ValueError):
            update(version="1.2.4", build="10", signature="B" + SIG[1:])

    def test_stable_tags_only(self):
        for change in [dict(draft=True), dict(prerelease=True), dict(tag_name="v1.2.5-beta")]:
            with self.assertRaises(ValueError):
                sparkle.latest_version({**self.release, **change})

    def test_runner_uses_temporary_token_only_for_release_metadata(self):
        sparkle.os.environ["GH_TOKEN"] = "temporary"
        with patch.object(sparkle.subprocess, "check_output", return_value=json.dumps(self.release)) as gh:
            self.assertEqual(sparkle.latest_release("v1.2.5"), self.release)
            self.assertEqual(gh.call_args.args[0][:2], ["gh", "api"])
            self.assertEqual(gh.call_args.kwargs["env"]["GH_TOKEN"], "temporary")
            self.assertNotIn("GH_TOKEN", sparkle.os.environ)

    def test_does_not_silently_sync_an_older_latest_release(self):
        with patch.object(sparkle, "fetch", return_value=json.dumps(self.release)), \
                patch.object(sparkle.time, "sleep"):
            with self.assertRaisesRegex(ValueError, "not GitHub Latest"):
                sparkle.sync(XML, "v1.2.6")

    def test_new_release_requires_signature(self):
        self.release["assets"].pop()
        with patch.object(sparkle, "fetch", side_effect=[json.dumps(self.release), b"dmg"]):
            with self.assertRaisesRegex(ValueError, "Missing DMG signature"):
                sparkle.sync(XML)

    def test_corrupt_asset_fails_before_verification(self):
        with patch.object(sparkle, "fetch", side_effect=[json.dumps(self.release), b"bad"]):
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                sparkle.sync(XML)

    def test_download_and_verify_release_pair(self):
        with patch.object(sparkle, "fetch", side_effect=[json.dumps(self.release), b"dmg", SIG.encode()]), \
                patch.object(sparkle, "inspect_dmg", return_value=("11", "14.0")) as inspect, \
                patch.object(sparkle.Path, "read_text", return_value=NOTES):
            self.assertEqual(sparkle.sync(XML), update())
            self.assertEqual(inspect.call_args.args[1:], (SIG, "1.2.5"))
