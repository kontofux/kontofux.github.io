#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Checks the live site after a deploy, as a new user would meet it, with
# nothing but the committed public key as trust anchor:
#
#   1. the .flatpakrepo and .flatpakref carry the committed key, the
#      repository's address, branch stable and (the .flatpakref) Flathub as
#      runtime repository;
#   2. the summary verifies against the key and stable points to the newest
#      release's commit (retried for a while, until the CDN serves the new
#      deployment);
#   3. the newest commit downloads completely through its from-empty delta,
#      its signature verifies, it is bound to the stable ref and its
#      metainfo names the newest version;
#   4. every older commit listed in releases.json is signed, and the summary
#      lists a delta from it to the newest; the previous release is
#      downloaded object by object and updated to the newest through that
#      delta, as an installed app would be;
#   5. Flatpak itself accepts the .flatpakrepo, reports the newest commit
#      and the app's metadata, and its appstream data names the app and the
#      newest version (what GNOME Software shows).
#
# Installing the app is not part of it: that would download the GNOME
# runtime from Flathub and test Flathub and the host more than this site.
#
#   tools/verify-site.sh PUBLIC-KEY COMMIT VERSION

set -euo pipefail

tools="$(dirname -- "${BASH_SOURCE[0]}")"
# shellcheck source=tools/common.sh
. "$tools/common.sh"
# ostree and flatpak verify signatures through GPGME, which runs gpg.
require_commands curl ostree flatpak python3 jq gpg base64 realpath

readonly ATTEMPTS=20
readonly RETRY_SECONDS=30

[ $# -eq 3 ] || die "usage: $0 PUBLIC-KEY COMMIT VERSION"
public_key="$(realpath -- "$1")"
head="$2"
version="$3"
[[ "$head" =~ ^[0-9a-f]{64}$ ]] || die "COMMIT must be a commit checksum"
[[ "$version" =~ $VERSION_RE ]] || die "VERSION must be X.Y.Z"

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

fetch() {
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        --retry 3 --retry-all-errors --output "$2" -- "$1"
}

# The value of KEY in a key file's only group.
value() {
    sed -n "s/^$2=//p" "$1"
}

new_ostree_repo() {
    rm -rf -- "$1"
    ostree --repo="$1" init --mode=bare-user-only
    ostree --repo="$1" remote add --set=gpg-verify=true --set=gpg-verify-summary=true \
        --gpg-import="$public_key" "$REMOTE_NAME" "$REPO_URL" >/dev/null
}

echo "::group::1. .flatpakrepo and .flatpakref"
fetch "$SITE_URL/kontofux.flatpakrepo" "$work/kontofux.flatpakrepo"
fetch "$SITE_URL/$APP_ID.flatpakref" "$work/app.flatpakref"
for file in "$work/kontofux.flatpakrepo" "$work/app.flatpakref"; do
    value "$file" GPGKey | base64 -d >"$work/embedded.gpg"
    cmp -s "$work/embedded.gpg" "$public_key" || die "${file##*/}: GPGKey is not the committed key"
    [ "$(value "$file" Url)" = "$REPO_URL" ] || die "${file##*/}: Url is not $REPO_URL"
done
[ "$(value "$work/kontofux.flatpakrepo" DefaultBranch)" = "$APP_BRANCH" ] || die ".flatpakrepo: DefaultBranch is not $APP_BRANCH"
[ "$(value "$work/app.flatpakref" Name)" = "$APP_ID" ] || die ".flatpakref: Name is not $APP_ID"
[ "$(value "$work/app.flatpakref" Branch)" = "$APP_BRANCH" ] || die ".flatpakref: Branch is not $APP_BRANCH"
[ "$(value "$work/app.flatpakref" RuntimeRepo)" = "$FLATHUB_REPO_FILE" ] || die ".flatpakref: RuntimeRepo is not Flathub"
fetch "$SITE_URL/kontofux.gpg" "$work/served.gpg"
cmp -s "$work/served.gpg" "$public_key" || die "kontofux.gpg is not the committed key"
echo "::endgroup::"

echo "::group::2. Signed summary, stable at the newest commit"
served=""
for attempt in $(seq 1 "$ATTEMPTS"); do
    new_ostree_repo "$work/probe"
    if ostree --repo="$work/probe" pull --commit-metadata-only "$REMOTE_NAME" "$APP_REF" >/dev/null; then
        served="$(ostree --repo="$work/probe" rev-parse "$REMOTE_NAME:$APP_REF")"
        [ "$served" = "$head" ] && break
        echo "Attempt $attempt: stable is still at $served."
    else
        echo "Attempt $attempt: the repository did not verify."
    fi
    [ "$attempt" -lt "$ATTEMPTS" ] && sleep "$RETRY_SECONDS"
done
[ "$served" = "$head" ] || die "the live repository does not serve $head on $APP_REF"
echo "::endgroup::"

echo "::group::3. The newest commit"
new_ostree_repo "$work/new"
ostree --repo="$work/new" pull --require-static-deltas "$REMOTE_NAME" "$APP_REF"
[ "$(ostree --repo="$work/new" rev-parse "$REMOTE_NAME:$APP_REF")" = "$head" ] || die "the pull did not give $head"
ostree --repo="$work/new" show --gpg-verify-remote="$REMOTE_NAME" "$head" | tee "$work/show.txt"
grep -q 'Good signature' "$work/show.txt" || die "the newest commit has no good signature"
ostree --repo="$work/new" show --print-metadata-key=ostree.ref-binding "$head" | grep -qF "'$APP_REF'" \
    || die "the newest commit is not bound to $APP_REF"
ostree --repo="$work/new" cat "$head" "/files/share/metainfo/$APP_ID.metainfo.xml" >"$work/metainfo.xml"
[ "$(python3 -I "$tools/check-bundle.py" metainfo-version "$work/metainfo.xml")" = "$version" ] \
    || die "the newest commit is not version $version"
echo "::endgroup::"

echo "::group::4. Older commits and their deltas"
fetch "$SITE_URL/releases.json" "$work/releases.json"
[ "$(jq -r '.releases[-1] | "\(.version) \(.commit)"' "$work/releases.json")" = "$version $head" ] \
    || die "releases.json does not end with $version $head"
mapfile -t older < <(jq -r '.releases[:-1][].commit' "$work/releases.json")
ostree --repo="$work/new" remote summary "$REMOTE_NAME" >"$work/summary.txt"
grep -qF "'$head'" "$work/summary.txt" || die "the summary lists no from-empty delta to $head"
for commit in "${older[@]}"; do
    [[ "$commit" =~ ^[0-9a-f]{64}$ ]] || die "releases.json lists a malformed commit"
    [ "$commit" != "$head" ] || continue
    ostree --repo="$work/probe" pull --commit-metadata-only "$REMOTE_NAME" "$commit" >/dev/null \
        || die "the older commit $commit is missing or not signed"
    grep -qF "'$commit-$head'" "$work/summary.txt" || die "the summary lists no delta from $commit"
done
if [ "${#older[@]}" -gt 0 ]; then
    previous="${older[-1]}"
    new_ostree_repo "$work/update"
    ostree --repo="$work/update" pull "$REMOTE_NAME" "$previous"
    ostree --repo="$work/update" refs --create="$REMOTE_NAME:$APP_REF" "$previous"
    ostree --repo="$work/update" pull --require-static-deltas "$REMOTE_NAME" "$APP_REF"
    [ "$(ostree --repo="$work/update" rev-parse "$REMOTE_NAME:$APP_REF")" = "$head" ] \
        || die "updating from the previous release did not give $head"
fi
echo "::endgroup::"

echo "::group::5. Flatpak"
export FLATPAK_USER_DIR="$work/flatpak"
flatpak remote-add --user --from "$REMOTE_NAME" "$work/kontofux.flatpakrepo"
[ "$(flatpak remote-info --user --show-commit "$REMOTE_NAME" "$APP_REF")" = "$head" ] \
    || die "Flatpak does not see $head on $APP_REF"
flatpak remote-info --user --show-metadata "$REMOTE_NAME" "$APP_REF" >"$work/metadata"
grep -qx "name=$APP_ID" "$work/metadata" || die "the app's metadata does not name $APP_ID"
grep -q '^runtime=' "$work/metadata" || die "the app's metadata names no runtime"
flatpak update --user --appstream "$REMOTE_NAME"
appstream="$FLATPAK_USER_DIR/appstream/$REMOTE_NAME/$APP_ARCH/active/appstream.xml"
[ -f "$appstream" ] || die "Flatpak got no appstream data"
grep -qF "$APP_ID" "$appstream" || die "the appstream data does not name $APP_ID"
grep -qF "version=\"$version\"" "$appstream" || die "the appstream data does not name version $version"
echo "::endgroup::"

echo "The live site serves $version ($head), signed and complete."
