"""Verify the Dock tile rewrite without touching user preferences."""

import copy
from pathlib import Path
import runpy
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/update-macos-dock.py"
rewrite = runpy.run_path(str(SCRIPT))["updated_tiles"]
APP = Path("/Users/fixture/应用 程序/TeXeed.app")


def tile(bundle, path, **extra):
    return {"GUID": 142, "tile-type": "file-tile", "tile-data": {
        "bundle-identifier": bundle,
        "file-label": "TeXeed",
        "file-data": {"_CFURLString": path, "_CFURLStringType": 15},
        **extra,
    }}


class DockPinTests(unittest.TestCase):
    def test_move_only_matching_pin_and_clear_old_bookmark(self):
        tiles = [tile("com.example.other", "file:///Applications/TeXeed.app/"),
                 tile("TeXeed.Desktop", "file:///Archive/Old/TeXeed.app/", book=b"old",
                      **{"file-mod-date": 12, "parent-mod-date": 34, "custom": [True, False]}),
                 {"tile-type": "spacer-tile", "tile-data": {}}]
        snapshot = copy.deepcopy(tiles)
        result = rewrite(tiles, APP)
        self.assertEqual(tiles, snapshot)
        self.assertEqual((result[0], result[2]), (tiles[0], tiles[2]))
        self.assertEqual(result[1]["GUID"], tiles[1]["GUID"])
        data = result[1]["tile-data"]
        self.assertEqual(data["file-data"], {"_CFURLString": APP.as_uri() + "/", "_CFURLStringType": 15})
        self.assertEqual(data["custom"], [True, False])
        self.assertFalse(any(field in data for field in ("book", "file-mod-date", "parent-mod-date")))

    def test_replacing_bundle_at_same_path_can_clear_cached_identity(self):
        tiles = [tile("TeXeed.Desktop", APP.as_uri() + "/", book=b"old")]
        self.assertIs(rewrite(tiles, APP), tiles)
        replacement = rewrite(tiles, APP, refresh=True)
        self.assertNotIn("book", replacement[0]["tile-data"])
        self.assertIs(rewrite(replacement, APP, refresh=True), replacement)

    def test_same_path_refresh_changes_only_the_icon_identity(self):
        tiles = [tile("com.example.other", "file:///Applications/Other.app/"),
                 tile("TeXeed.Desktop", APP.as_uri() + "/", custom=["keep"]),
                 {"tile-type": "spacer-tile", "tile-data": {}}]
        original = copy.deepcopy(tiles)
        old = rewrite(tiles, APP, refresh=True, icon=b"book")
        new = rewrite(old, APP, refresh=True, icon=b"cockatiel")
        self.assertNotEqual(old[1]["GUID"], new[1]["GUID"])
        self.assertEqual(new[1]["tile-data"], original[1]["tile-data"])
        self.assertEqual((new[0], new[2]), (original[0], original[2]))
        self.assertEqual(tiles, original)
        self.assertIs(rewrite(new, APP, refresh=True, icon=b"cockatiel"), new)
        self.assertIs(rewrite(new, APP, icon=b"book"), new)

    def test_icon_identity_skips_another_pin_with_the_same_number(self):
        app = tile("TeXeed.Desktop", APP.as_uri() + "/")
        other = tile("com.example.other", "file:///Applications/Other.app/")
        other["GUID"] = rewrite([app], APP, refresh=True, icon=b"cockatiel")[0]["GUID"]
        result = rewrite([app, other], APP, refresh=True, icon=b"cockatiel")
        self.assertNotEqual(result[0]["GUID"], other["GUID"])
        self.assertEqual(result[1], other)
        self.assertIs(rewrite(result, APP, refresh=True, icon=b"cockatiel"), result)

    def test_does_not_add_pin_or_change_unrelated_app(self):
        tiles = [tile("com.example.other", APP.as_uri() + "/")]
        self.assertIs(rewrite(tiles, APP, refresh=True), tiles)

    def test_recognizes_prior_pin_at_exact_path_without_bundle_id(self):
        tiles = [tile(None, str(APP), book=b"old")]
        self.assertEqual(rewrite(tiles, APP, refresh=True)[0]["tile-data"]["bundle-identifier"], "TeXeed.Desktop")

    def test_requires_unambiguous_pin(self):
        tiles = [tile("TeXeed.Desktop", "file:///Old/TeXeed.app/"), tile("TeXeed.Desktop", APP.as_uri() + "/")]
        with self.assertRaisesRegex(ValueError, "多个 TeXeed"):
            rewrite(tiles, APP)


if __name__ == "__main__":
    unittest.main()
