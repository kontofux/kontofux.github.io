#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs what the scripts need into the debian:trixie-slim containers of
# the Publish jobs build and verify and of CI's tests: one list for all of
# them, so the tests run with exactly the tools a publish has. Without
# recommended packages, so every tool a script calls must be named here;
# the scripts check for theirs up front (require_commands in common.sh).
#
#   tools/install-packages.sh

set -euo pipefail

packages=(
    ca-certificates # HTTPS for curl, ostree and flatpak
    curl            # verify-site.sh
    flatpak
    gnupg # gpg, gpg-agent, gpgconf
    gpgv  # since trixie only recommended by gnupg
    jq
    ostree
    python3
    python3-gi # check-bundle.py
)

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends "${packages[@]}"
