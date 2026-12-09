# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests tools/check-bundle.py with synthetic bundle headers.

Run: python3 -m unittest discover -s tests
"""

import importlib.util
import pathlib
import unittest

import gi

gi.require_version("GLib", "2.0")
from gi.repository import GLib  # noqa: E402

TOOLS = pathlib.Path(__file__).resolve().parent.parent / "tools"
spec = importlib.util.spec_from_file_location("check_bundle", TOOLS / "check-bundle.py")
check_bundle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_bundle)

REF = "app/io.github.kontofux.Kontofux/x86_64/stable"
REPO_URL = "https://kontofux.github.io/flatpak/repo/"
RUNTIME_REPO = "https://dl.flathub.org/repo/flathub.flatpakrepo"
KEYS = b"\x99\x02\x0dpublic key bytes"
COMMIT = bytes(range(32))
APP_METADATA = "[Application]\nname=io.github.kontofux.Kontofux\nruntime=org.gnome.Platform/x86_64/50\n"


def bundle(overrides=None):
    """The bytes of a bundle header; an override of None leaves the key out."""
    metadata = {
        "ref": GLib.Variant("s", REF),
        "origin": GLib.Variant("s", REPO_URL),
        "runtime-repo": GLib.Variant("s", RUNTIME_REPO),
        "gpg-keys": GLib.Variant("ay", KEYS),
        "metadata": GLib.Variant("s", APP_METADATA),
        "ostree.endianness": GLib.Variant("y", ord("l")),
    }
    for key, value in (overrides or {}).items():
        if value is None:
            metadata.pop(key, None)
        else:
            metadata[key] = value
    commit = ({}, b"", [], "subject", "body", 0, bytes(32), bytes(32))
    superblock = GLib.Variant(
        check_bundle.SUPERBLOCK_FORMAT, (metadata, 0, b"", COMMIT, commit, b"", [], [])
    )
    return superblock.get_data_as_bytes().get_data()


def check(data):
    return check_bundle.check_header(data, REF, REPO_URL, RUNTIME_REPO, KEYS)


class HeaderTest(unittest.TestCase):
    def test_valid_bundle_gives_its_commit(self):
        self.assertEqual(check(bundle()), COMMIT.hex())

    def test_without_endianness_marker_is_accepted(self):
        self.assertEqual(check(bundle({"ostree.endianness": None})), COMMIT.hex())

    def test_rejects(self):
        cases = {
            "missing key": {"gpg-keys": None},
            "other key": {"gpg-keys": GLib.Variant("ay", b"another key")},
            "repo-url of the .flatpakrepo file": {
                "origin": GLib.Variant("s", "https://kontofux.github.io/flatpak/kontofux.flatpakrepo")
            },
            "no repo-url": {"origin": None},
            "branch master": {"ref": GLib.Variant("s", "app/io.github.kontofux.Kontofux/x86_64/master")},
            "other runtime repo": {"runtime-repo": GLib.Variant("s", "https://example.org/x.flatpakrepo")},
            "collection ID": {"collection-id": GLib.Variant("s", "io.github.kontofux.Kontofux")},
            "big-endian": {"ostree.endianness": GLib.Variant("y", ord("B"))},
            "other application": {"metadata": GLib.Variant("s", "[Application]\nname=org.example.App\n")},
            "no application metadata": {"metadata": None},
            "broken application metadata": {"metadata": GLib.Variant("s", "not a key file")},
        }
        for name, overrides in cases.items():
            with self.subTest(name), self.assertRaises(check_bundle.ContractError):
                check(bundle(overrides))

    def test_rejects_truncated_file(self):
        with self.assertRaises(check_bundle.ContractError):
            check(bundle()[:40])


class MetainfoTest(unittest.TestCase):
    def test_newest_release_by_version(self):
        metainfo = b"""<?xml version="1.0"?>
<component type="desktop-application">
  <releases>
    <release version="1.9.0" date="2026-01-01"/>
    <release version="1.10.0" date="2026-02-01"><description><p>x</p></description></release>
    <release version="1.10.0-rc1" date="2026-01-15"/>
  </releases>
</component>"""
        self.assertEqual(check_bundle.newest_release(metainfo), "1.10.0")

    def test_no_release(self):
        with self.assertRaises(check_bundle.ContractError):
            check_bundle.newest_release(b"<component><releases/></component>")

    def test_not_xml(self):
        with self.assertRaises(check_bundle.ContractError):
            check_bundle.newest_release(b"<component>")


if __name__ == "__main__":
    unittest.main()
