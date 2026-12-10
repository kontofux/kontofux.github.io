#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Downloads the bundles of the releases select-releases.sh picked and
# verifies each one before anything else uses it:
#   - its line in the release's SHA256SUMS matches the file;
#   - GitHub's build-provenance attestation for it verifies, made by the
#     app repository's release workflow running for exactly this tag on a
#     GitHub-hosted runner.
# Any failure stops with an error. Writes DEST/manifest.tsv, one line
# "TAG<TAB>VERSION<TAB>FILE<TAB>SHA256" per release, oldest first.
#
#   tools/fetch-releases.sh SELECTED.tsv DEST
#
# Needs gh (authenticated by GH_TOKEN), sha256sum and awk.

set -euo pipefail

# shellcheck source=tools/common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
require_commands gh sha256sum awk

[ $# -eq 2 ] || die "usage: $0 SELECTED.tsv DEST"
selected="$1"
dest="$2"
mkdir -p -- "$dest"
: >"$dest/manifest.tsv"

while IFS=$'\t' read -r tag version; do
    [[ "$version" =~ $VERSION_RE ]] && [ "$tag" = "v$version" ] || die "unexpected line in $selected"
    bundle="$(bundle_name "$version")"
    dir="$dest/$tag"
    mkdir -- "$dir"

    echo "::group::$tag"
    gh release download "$tag" --repo "$SOURCE_REPO" --dir "$dir" \
        --pattern "$bundle" --pattern SHA256SUMS

    # Exactly one line for the bundle (text or binary mode), and it matches.
    lines="$(awk -v f="$bundle" '$2 == f || $2 == "*" f' "$dir/SHA256SUMS")"
    [ "$(printf '%s\n' "$lines" | grep -c .)" -eq 1 ] || die "$tag: SHA256SUMS has no single line for $bundle"
    sha256="$(printf '%s\n' "$lines" | awk '{ print $1 }')"
    [[ "$sha256" =~ ^[0-9a-f]{64}$ ]] || die "$tag: malformed checksum in SHA256SUMS"
    (cd -- "$dir" && printf '%s  %s\n' "$sha256" "$bundle" | sha256sum --check --strict) \
        || die "$tag: $bundle doesn't match SHA256SUMS"

    gh attestation verify "$dir/$bundle" \
        --repo "$SOURCE_REPO" \
        --cert-identity "https://github.com/$SOURCE_REPO/$SOURCE_WORKFLOW@refs/tags/$tag" \
        --source-ref "refs/tags/$tag" \
        --deny-self-hosted-runners \
        || die "$tag: the attestation of $bundle doesn't verify"
    echo "::endgroup::"

    printf '%s\t%s\t%s\t%s\n' "$tag" "$version" "$tag/$bundle" "$sha256" >>"$dest/manifest.tsv"
done <"$selected"

[ -s "$dest/manifest.tsv" ] || die "no release to fetch"
