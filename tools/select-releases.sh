#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Picks the releases to publish from the GitHub API's release list of the
# app repository (JSON on stdin; several pages, as `gh api --paginate`
# prints them, are fine): the newest KEEP_RELEASES published releases (not
# drafts, not prereleases) with a tag vX.Y.Z, by version. Prints one line
# "TAG<TAB>VERSION" per release, oldest first. Fails if there is none, or if
# a picked release lacks the bundle or SHA256SUMS: a broken release stops
# the publish rather than being skipped.

set -euo pipefail

# shellcheck source=tools/common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
require_commands jq

selected="$(jq -s -r \
    --arg version_re "$VERSION_RE" \
    --arg app "$APP_ID" \
    --arg arch "$APP_ARCH" \
    --argjson keep "$KEEP_RELEASES" '
    [.[] | if type == "array" then .[] else error("not a release list") end]
    | map(select(
        .draft == false and .prerelease == false
        and (.tag_name | type == "string")
        and (.tag_name | test("^v")) and (.tag_name[1:] | test($version_re))))
    | map(.version = .tag_name[1:])
    | sort_by(.version | split(".") | map(tonumber))
    | .[-$keep:][]
    | (.assets // [] | map(.name)) as $names
    | .version as $version
    | [.tag_name, $version,
       (($names | index("\($app)-\($version)-\($arch).flatpak")) != null
        and ($names | index("SHA256SUMS")) != null)]
    | @tsv')" || die "could not read the release list"

[ -n "$selected" ] || die "$SOURCE_REPO has no published release vX.Y.Z"

while IFS=$'\t' read -r tag version complete; do
    [ "$complete" = true ] || die "release $tag lacks $(bundle_name "$version") or SHA256SUMS"
    printf '%s\t%s\n' "$tag" "$version"
done <<<"$selected"
