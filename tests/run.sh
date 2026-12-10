#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Runs all tests. Needs what tools/install-packages.sh installs (bash, jq,
# GnuPG 2.2 or later with gpgv, flatpak, ostree and python3 with PyGObject);
# no network, no Flatpak installation. Temporary files go to TMPDIR.

set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

./test-workflows.sh
./test-select-releases.sh
python3 -I -m unittest discover --start-directory . --pattern 'test_*.py'
./test-site-and-key-import.sh
./test-generate-signing-key.sh
