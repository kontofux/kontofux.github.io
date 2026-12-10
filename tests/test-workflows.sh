#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Checks that CI's tests run where the Publish jobs do: every container job
# in the workflows uses the same image, pinned by digest, and installs the
# packages of tools/install-packages.sh.

set -euo pipefail

workflows="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.github/workflows" && pwd)"
failures=0

ok() { echo "ok: $*"; }
not_ok() {
    echo "FAIL: $*"
    failures=$((failures + 1))
}

images="$({ grep -h '^ *image:' "$workflows"/*.yml || true; } | sed 's/^ *image: *//; s/ *#.*$//')"
image_count="$(printf '%s\n' "$images" | grep -c . || true)"
distinct="$(printf '%s\n' "$images" | sort -u)"
installs="$({ grep -h -c '^ *run: tools/install-packages\.sh$' "$workflows"/*.yml || true; } | awk '{ n += $1 } END { print n + 0 }')"

if [ "$image_count" -ge 3 ]; then
    ok "build, verify and the tests run in containers ($image_count)"
else
    not_ok "only $image_count container jobs; build, verify and the tests each need one"
fi
if [ "$(printf '%s\n' "$distinct" | grep -c .)" -eq 1 ]; then
    ok "all container jobs use the same image"
else
    not_ok "the container jobs use different images:"$'\n'"$distinct"
fi
if [[ "$distinct" =~ ^debian:trixie-slim@sha256:[0-9a-f]{64}$ ]]; then
    ok "the image is pinned by digest"
else
    not_ok "the image is not pinned by digest: $distinct"
fi
if [ "$installs" -eq "$image_count" ]; then
    ok "every container job runs tools/install-packages.sh"
else
    not_ok "$image_count container jobs, but $installs run tools/install-packages.sh"
fi

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "PASS: workflows"
