#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks a Flatpak bundle against the release contract (README.md).

    check-bundle.py header BUNDLE --ref REF --repo-url URL --runtime-repo URL --gpg-keys FILE
        Checks the bundle's header and prints the commit it carries.
    check-bundle.py metainfo-version FILE
        Prints the newest release version in an AppStream metainfo file.

A bundle is an OSTree static delta superblock whose metadata names the ref,
the repository the installed app updates from ("origin", from
`flatpak build-bundle --repo-url`), the runtime repository, and the public
key that installing it configures for that repository ("gpg-keys"). Without
that key Flatpak adds the update remote with signature checks switched off,
so its absence is an error, as is any other key.
"""

import argparse
import re
import sys
import xml.etree.ElementTree as ElementTree

import gi

gi.require_version("GLib", "2.0")
from gi.repository import GLib  # noqa: E402

# OSTREE_STATIC_DELTA_SUPERBLOCK_FORMAT (ostree-repo-static-delta-private.h).
SUPERBLOCK_FORMAT = "(a{sv}tayay(a{sv}aya(say)sstayay)aya(uayttay)a(yaytt))"
VERSION_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")


class ContractError(Exception):
    """The bundle or file does not satisfy the release contract."""


def _lookup(metadata, key, type_string):
    return metadata.lookup_value(key, GLib.VariantType.new(type_string))


def check_header(data, ref, repo_url, runtime_repo, gpg_keys):
    """Checks a bundle's header (its bytes) and returns the commit checksum."""
    superblock = GLib.Variant.new_from_bytes(
        GLib.VariantType.new(SUPERBLOCK_FORMAT), GLib.Bytes.new(data), False
    )
    metadata = superblock.get_child_value(0)

    endianness = _lookup(metadata, "ostree.endianness", "y")
    if endianness is not None and endianness.get_byte() != ord("l"):
        raise ContractError("the bundle is not little-endian")

    def string(key):
        value = _lookup(metadata, key, "s")
        return None if value is None else value.get_string()

    expected = {"ref": ref, "origin": repo_url, "runtime-repo": runtime_repo}
    for key, want in expected.items():
        have = string(key)
        if have != want:
            raise ContractError(f"{key} is {have!r}, expected {want!r}")

    if string("collection-id"):
        raise ContractError("the bundle has a collection ID; the repository has none")

    keys = _lookup(metadata, "gpg-keys", "ay")
    if keys is None:
        raise ContractError("the bundle has no public key (flatpak build-bundle --gpg-keys)")
    if keys.get_data_as_bytes().get_data() != gpg_keys:
        raise ContractError("the bundle's public key is not the repository's key")

    app_metadata = string("metadata")
    if app_metadata is None:
        raise ContractError("the bundle has no application metadata")
    keyfile = GLib.KeyFile.new()
    try:
        keyfile.load_from_data(app_metadata, len(app_metadata.encode()), GLib.KeyFileFlags.NONE)
        name = keyfile.get_string("Application", "name")
    except GLib.Error as error:
        raise ContractError(f"the application metadata is unusable: {error.message}") from error
    app_id = ref.split("/")[1]
    if name != app_id:
        raise ContractError(f"the application is {name!r}, expected {app_id!r}")

    commit = bytes(superblock.get_child_value(3).get_data_as_bytes().get_data())
    if len(commit) != 32:
        raise ContractError("the bundle's commit checksum is malformed")
    return commit.hex()


def newest_release(metainfo):
    """Returns the newest release version X.Y.Z of a metainfo document."""
    try:
        root = ElementTree.fromstring(metainfo)
    except ElementTree.ParseError as error:
        raise ContractError(f"the metainfo is not valid XML: {error}") from error
    versions = []
    for release in root.iterfind("./releases/release"):
        match = VERSION_RE.match(release.get("version", ""))
        if match:
            versions.append(tuple(int(part) for part in match.groups()))
    if not versions:
        raise ContractError("the metainfo names no release X.Y.Z")
    return ".".join(str(part) for part in max(versions))


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    commands = parser.add_subparsers(dest="command", required=True)
    header = commands.add_parser("header")
    header.add_argument("bundle")
    header.add_argument("--ref", required=True)
    header.add_argument("--repo-url", required=True)
    header.add_argument("--runtime-repo", required=True)
    header.add_argument("--gpg-keys", required=True)
    metainfo = commands.add_parser("metainfo-version")
    metainfo.add_argument("file")
    args = parser.parse_args(argv)

    try:
        if args.command == "header":
            with open(args.gpg_keys, "rb") as keys_file:
                keys = keys_file.read()
            mapped = GLib.MappedFile.new(args.bundle, False)
            print(check_header(mapped.get_bytes().get_data(), args.ref, args.repo_url, args.runtime_repo, keys))
        else:
            with open(args.file, "rb") as metainfo_file:
                print(newest_release(metainfo_file.read()))
    except (ContractError, OSError, GLib.Error) as error:
        message = error.message if isinstance(error, GLib.Error) else str(error)
        print(f"check-bundle.py: error: {message}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
