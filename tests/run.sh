#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Runs all tests. Needs bash, jq, GnuPG 2.2 or later and python3 with PyGObject
# (python3-gi); no network, no Flatpak installation. Temporary files go to
# TMPDIR.

set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

./test-select-releases.sh
python3 -I -m unittest discover --start-directory . --pattern 'test_*.py'
./test-site-and-key-import.sh
./test-generate-signing-key.sh
