#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Writes the site around the repository build-repo.sh made in
# SITE/flatpak/repo:
#
#   /index.html                                 points to the app and /flatpak/
#   /flatpak/index.html                         install and update instructions
#   /flatpak/kontofux.flatpakrepo               the repository, with its key
#   /flatpak/io.github.kontofux.Kontofux.flatpakref   the app, with the key
#   /flatpak/kontofux.gpg                       the public key
#   /flatpak/releases.json                      the published releases and commits
#
#   tools/build-site.sh SITE PUBLIC-KEY COMMITS.tsv

set -euo pipefail

tools="$(dirname -- "${BASH_SOURCE[0]}")"
templates="$tools/../site"
# shellcheck source=tools/common.sh
. "$tools/common.sh"
require_commands gpg gpgconf jq awk base64 du

# GitHub Pages serves sites of at most 1 GB.
readonly SIZE_LIMIT=1000000000
readonly SIZE_WARNING=800000000

[ $# -eq 3 ] || die "usage: $0 SITE PUBLIC-KEY COMMITS.tsv"
site="$1"
public_key="$2"
commits_tsv="$3"
flatpak_dir="$site/flatpak"
[ -f "$flatpak_dir/repo/summary" ] || die "$flatpak_dir/repo holds no repository"
[ -s "$commits_tsv" ] || die "$commits_tsv is empty"

fingerprint="$(primary_fingerprint "$public_key")" || die "$public_key is not an OpenPGP public key"
key_base64="$(base64 -w 0 "$public_key")"

# Only validated values reach the HTML below, so none needs escaping.
rows=""
while IFS=$'\t' read -r tag version commit; do
    [[ "$version" =~ $VERSION_RE ]] && [ "$tag" = "v$version" ] && [[ "$commit" =~ ^[0-9a-f]{64}$ ]] \
        || die "unexpected line in $commits_tsv"
    rows="<tr><td><a href=\"https://github.com/$SOURCE_REPO/releases/tag/$tag\">$version</a></td><td><code>$commit</code></td></tr>
$rows"
    newest="$version"
done <"$commits_tsv"

cat >"$flatpak_dir/kontofux.flatpakrepo" <<EOF
[Flatpak Repo]
Title=Kontofux
Url=$REPO_URL
Homepage=https://github.com/$SOURCE_REPO
Comment=Kontofux, banking for GNOME, from its developers
Description=The official Flatpak repository of Kontofux. Its runtime comes from Flathub.
DefaultBranch=$APP_BRANCH
GPGKey=$key_base64
EOF

cat >"$flatpak_dir/$APP_ID.flatpakref" <<EOF
[Flatpak Ref]
Name=$APP_ID
Branch=$APP_BRANCH
Title=Kontofux
Url=$REPO_URL
SuggestRemoteName=$REMOTE_NAME
Homepage=https://github.com/$SOURCE_REPO
Comment=Banking for GNOME
RuntimeRepo=$FLATHUB_REPO_FILE
IsRuntime=false
GPGKey=$key_base64
EOF

cp -- "$public_key" "$flatpak_dir/kontofux.gpg"

jq -R -n '{releases: [inputs | split("\t") | {tag: .[0], version: .[1], commit: .[2]}]}' \
    <"$commits_tsv" >"$flatpak_dir/releases.json"

# The fingerprint in groups of four, as GnuPG prints it.
fingerprint_groups="$(printf '%s\n' "$fingerprint" | sed 's/.\{4\}/& /g; s/ $//')"
# Through the environment: awk -v would interpret backslashes.
VERSION="$newest" FINGERPRINT="$fingerprint_groups" ROWS="$rows" SITE="$SITE_URL" awk '
    {
        gsub(/@VERSION@/, ENVIRON["VERSION"])
        gsub(/@FINGERPRINT@/, ENVIRON["FINGERPRINT"])
        gsub(/@SITE_URL@/, ENVIRON["SITE"])
    }
    /@RELEASES@/ { printf "%s", ENVIRON["ROWS"]; next }
    { print }
' "$templates/flatpak/index.html.in" >"$flatpak_dir/index.html"
cp -- "$templates/index.html" "$site/index.html"

size="$(du -sb -- "$site" | cut -f 1)"
[ "$size" -le "$SIZE_LIMIT" ] || die "the site is $size bytes, more than GitHub Pages serves ($SIZE_LIMIT)"
if [ "$size" -gt "$SIZE_WARNING" ]; then
    echo "::warning::The site is $size bytes, close to the GitHub Pages limit of $SIZE_LIMIT."
fi
echo "Site: $size bytes, newest release $newest."
