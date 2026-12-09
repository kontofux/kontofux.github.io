#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tests tools/select-releases.sh with release lists like the GitHub API's.

set -euo pipefail

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
select_releases="$here/../tools/select-releases.sh"
failures=0

# A release object; $2 "complete" gives it both assets, "nobundle" only
# SHA256SUMS. $3 and $4: draft and prerelease.
release() {
    local tag="$1" assets="${2:-complete}" draft="${3:-false}" prerelease="${4:-false}"
    local version="${tag#v}" names
    case "$assets" in
        complete) names="[{\"name\":\"io.github.kontofux.Kontofux-$version-x86_64.flatpak\"},{\"name\":\"SHA256SUMS\"}]" ;;
        nobundle) names='[{"name":"SHA256SUMS"}]' ;;
    esac
    printf '{"tag_name":"%s","draft":%s,"prerelease":%s,"assets":%s}' "$tag" "$draft" "$prerelease" "$names"
}

expect_output() {
    local name="$1" input="$2" expected="$3" actual
    if actual="$(printf '%s' "$input" | "$select_releases" 2>&1)" && [ "$actual" = "$expected" ]; then
        echo "ok: $name"
    else
        printf 'FAIL: %s\n  expected: %q\n  actual:   %q\n' "$name" "$expected" "$actual"
        failures=$((failures + 1))
    fi
}

expect_failure() {
    local name="$1" input="$2"
    if printf '%s' "$input" | "$select_releases" >/dev/null 2>&1; then
        echo "FAIL: $name (succeeded)"
        failures=$((failures + 1))
    else
        echo "ok: $name"
    fi
}

expect_output "newest three, oldest first, sorted by version not by list order" \
    "[$(release v1.10.0),$(release v1.2.0),$(release v1.9.3),$(release v0.9.0)]" \
    $'v1.2.0\t1.2.0\nv1.9.3\t1.9.3\nv1.10.0\t1.10.0'

expect_output "fewer than three" \
    "[$(release v0.1.0)]" \
    $'v0.1.0\t0.1.0'

expect_output "several pages" \
    "[$(release v2.0.0),$(release v1.0.0)] [$(release v3.0.0)] [$(release v0.5.0)]" \
    $'v1.0.0\t1.0.0\nv2.0.0\t2.0.0\nv3.0.0\t3.0.0'

expect_output "drafts, prereleases and other tags are ignored" \
    "[$(release v1.0.0),$(release v9.0.0 complete true),$(release v8.0.0 complete false true),$(release v7.0.0-rc1),$(release 6.0.0),$(release v05.0.0),$(release v1.0)]" \
    $'v1.0.0\t1.0.0'

expect_output "an old release without assets outside the window doesn't matter" \
    "[$(release v1.0.0 nobundle),$(release v1.1.0),$(release v1.2.0),$(release v1.3.0)]" \
    $'v1.1.0\t1.1.0\nv1.2.0\t1.2.0\nv1.3.0\t1.3.0'

expect_failure "a picked release without the bundle" \
    "[$(release v1.0.0),$(release v1.1.0 nobundle)]"

expect_failure "no release at all" "[]"
expect_failure "only drafts" "[$(release v1.0.0 complete true)]"
expect_failure "not JSON" "<html>"
expect_failure "an error object instead of a list" '{"message":"Not Found"}'

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "PASS: select-releases.sh"
