#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds the signed Flatpak repository from the verified bundles, from
# scratch every time.
#
#   tools/build-repo.sh REPO GNUPGHOME KEY-ID PUBLIC-KEY BUNDLES COMMITS.tsv
#
# BUNDLES is the directory fetch-releases.sh wrote, with manifest.tsv (oldest
# release first). Each bundle is checked against the release contract
# (check-bundle.py), imported as it is and its commit signed: the commit in
# the repository is the bundle's own, so an app installed from the bundle
# file is up to date with the repository, and rebuilding gives the same
# commits. The newest release is imported last and so is the head of the
# branch. The older commits stay in the repository (`flatpak update
# --commit=` can go back to them) with static deltas from them to the newest
# commit, so updating from either downloads only what changed.
#
# Without --prune: the repository starts empty, so nothing in it is stale,
# and pruning would delete the older commits kept on purpose. The deltas
# between the releases are made with ostree after `build-update-repo
# --generate-static-deltas`, which deletes every delta except from-empty and
# from-parent, and a second `build-update-repo` lists them in the summary.
#
# Writes COMMITS.tsv: "TAG<TAB>VERSION<TAB>COMMIT" per release, oldest first.

set -euo pipefail

tools="$(dirname -- "${BASH_SOURCE[0]}")"
# shellcheck source=tools/common.sh
. "$tools/common.sh"
# flatpak and ostree sign through GPGME, which runs gpg and gpg-agent.
require_commands flatpak ostree python3 gpg gpg-agent gpgconf sha256sum

[ $# -eq 6 ] || die "usage: $0 REPO GNUPGHOME KEY-ID PUBLIC-KEY BUNDLES COMMITS.tsv"
repo="$1"
gnupg_home="$2"
key_id="$3"
public_key="$4"
bundles="$5"
commits_tsv="$6"

[[ "$key_id" =~ ^[0-9A-F]{40}$ ]] || die "KEY-ID must be a fingerprint"
[ ! -e "$repo" ] || die "$repo already exists; the repository is always built from scratch"
manifest="$bundles/manifest.tsv"
[ -s "$manifest" ] || die "$manifest is missing"

sign=(--gpg-sign="$key_id" --gpg-homedir="$gnupg_home")
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# The Publish job builds it at _site/flatpak/repo, in a site that doesn't
# exist yet; ostree creates only the last directory.
mkdir -p -- "$(dirname -- "$repo")"
ostree --repo="$repo" init --mode=archive
: >"$commits_tsv"
commits=()
previous=""
while IFS=$'\t' read -r tag version file sha256; do
    [[ "$version" =~ $VERSION_RE ]] && [ "$tag" = "v$version" ] || die "unexpected line in $manifest"
    [ "$file" = "$tag/$(bundle_name "$version")" ] || die "$tag: unexpected file name $file"
    if [ -n "$previous" ] && [ "$(printf '%s\n%s\n' "$previous" "$version" | sort -V | tail -n 1)" != "$version" ]; then
        die "$manifest is not ordered oldest first"
    fi
    previous="$version"
    bundle="$bundles/$file"

    # The file is the one fetch-releases.sh verified.
    printf '%s  %s\n' "$sha256" "$bundle" | sha256sum --check --strict --status \
        || die "$tag: $file is not the verified bundle"

    commit="$(python3 -I "$tools/check-bundle.py" header "$bundle" \
        --ref "$APP_REF" --repo-url "$REPO_URL" \
        --runtime-repo "$FLATHUB_REPO_FILE" --gpg-keys "$public_key")" \
        || die "$tag: the bundle does not satisfy the release contract"

    echo "Importing $tag ($commit) …"
    flatpak build-import-bundle --no-update-summary "${sign[@]}" "$repo" "$bundle"
    [ "$(ostree --repo="$repo" rev-parse "$APP_REF")" = "$commit" ] \
        || die "$tag: the bundle did not set $APP_REF to its commit"
    ostree --repo="$repo" show --print-metadata-key=ostree.ref-binding "$commit" | grep -qF "'$APP_REF'" \
        || die "$tag: the commit is not bound to $APP_REF"
    ostree --repo="$repo" cat "$commit" "/files/share/metainfo/$APP_ID.metainfo.xml" >"$work/metainfo.xml" \
        || die "$tag: the commit has no metainfo"
    [ "$(python3 -I "$tools/check-bundle.py" metainfo-version "$work/metainfo.xml")" = "$version" ] \
        || die "$tag: the bundle's newest release in its metainfo is not $version"

    commits+=("$commit")
    printf '%s\t%s\t%s\n' "$tag" "$version" "$commit" >>"$commits_tsv"
done <"$manifest"

head="${commits[-1]}"
echo "Updating the repository (appstream, deltas, summary) …"
flatpak build-update-repo "${sign[@]}" \
    --title="Kontofux" \
    --comment="Kontofux, banking for GNOME, from its developers" \
    --description="The official Flatpak repository of Kontofux. Kontofux is not on Flathub; its runtime comes from Flathub." \
    --homepage="https://github.com/$SOURCE_REPO" \
    --default-branch="$APP_BRANCH" \
    --gpg-import="$public_key" \
    --generate-static-deltas \
    "$repo"

for commit in "${commits[@]}"; do
    [ "$commit" != "$head" ] || continue
    echo "Generating the delta ${commit:0:12} → ${head:0:12} …"
    ostree --repo="$repo" static-delta generate --from="$commit" --to="$head"
done

flatpak build-update-repo "${sign[@]}" --no-update-appstream "$repo"

# Not served: transaction leftovers and the summary cache.
rm -rf -- "$repo/tmp" "$repo/.lock"
