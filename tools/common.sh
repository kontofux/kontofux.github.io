# SPDX-License-Identifier: GPL-3.0-or-later
#
# The values the scripts share: the one place that names the application,
# the site's address and the repositories. Sourced, not executed.
# shellcheck shell=bash
# The values are used by the scripts that source this file.
# shellcheck disable=SC2034

readonly APP_ID="io.github.kontofux.Kontofux"
readonly APP_ARCH="x86_64"
readonly APP_BRANCH="stable"
readonly APP_REF="app/$APP_ID/$APP_ARCH/$APP_BRANCH"

# Where the site is served. A custom domain changes this and everything
# that embeds it: the bundles' --repo-url and the remotes users already have
# (see README.md, "Moving to another address").
readonly SITE_URL="https://kontofux.github.io/flatpak"
readonly REPO_URL="$SITE_URL/repo/"
readonly REMOTE_NAME="kontofux"

readonly FLATHUB_REPO_FILE="https://dl.flathub.org/repo/flathub.flatpakrepo"

# The app repository whose releases are published, and the workflow that
# must have attested each bundle.
readonly SOURCE_REPO="kontofux/kontofux"
readonly SOURCE_WORKFLOW=".github/workflows/release.yml"

# How many releases the repository serves: the newest one, plus the commits
# of the two before it with static deltas from them to the newest.
readonly KEEP_RELEASES=3

# A release version as the tags carry it (vX.Y.Z), without leading zeros.
readonly VERSION_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

bundle_name() {
    printf '%s-%s-%s.flatpak\n' "$APP_ID" "$1" "$APP_ARCH"
}

die() {
    printf '%s: error: %s\n' "${0##*/}" "$*" >&2
    exit 1
}

# Stops unless every named command is available. The scripts call it first:
# a missing tool would otherwise surface later as a misleading error, e.g. a
# failed check whose stderr is hidden.
require_commands() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null || die "$tool is missing; install it first"
    done
}

# The fingerprint of the primary key in an OpenPGP public key file, read
# with an empty temporary GnuPG home so no keyring of the user is touched.
primary_fingerprint() {
    local home fingerprint
    home="$(mktemp -d)" || return 1
    fingerprint="$(gpg --homedir "$home" --batch --no-tty --with-colons --show-keys -- "$1" 2>/dev/null \
        | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; exit }')"
    gpgconf --homedir "$home" --kill all 2>/dev/null || true
    gpgconf --homedir "$home" --remove-socketdir 2>/dev/null || true
    rm -rf -- "$home"
    [ -n "$fingerprint" ] || return 1
    printf '%s\n' "$fingerprint"
}
