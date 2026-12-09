#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tests tools/import-signing-key.sh (the gate the CI secret passes) and
# tools/build-site.sh with throwaway keys made of the same parts as the real
# one: a certify-only primary key with a signing subkey. Ed25519 instead of
# RSA 4096 only to be fast. Everything lives in one temporary directory.

set -euo pipefail
umask 077

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tools="$here/../tools"
tmp="$(mktemp -d)"
homes=()
cleanup() {
    local home
    for home in "${homes[@]}"; do
        gpgconf --homedir "$home" --kill all >/dev/null 2>&1 || true
        gpgconf --homedir "$home" --remove-socketdir >/dev/null 2>&1 || true
    done
    rm -rf -- "$tmp"
}
trap cleanup EXIT
failures=0

ok() { echo "ok: $*"; }
not_ok() {
    echo "FAIL: $*"
    failures=$((failures + 1))
}

# Makes a key in home $1; sets $primary and $subkey and writes $1.pub and
# $1.ci (the CI secret: base64 of the armored subkey without passphrase)
# and $1.full (base64 of the armored full secret key).
make_key() {
    local home="$1"
    mkdir -m 700 "$home"
    homes+=("$home")
    gpg --homedir "$home" --batch --passphrase '' --quick-generate-key "Test repository" ed25519 cert never 2>/dev/null
    primary="$(gpg --homedir "$home" --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')"
    gpg --homedir "$home" --batch --passphrase '' --quick-add-key "$primary" ed25519 sign never 2>/dev/null
    subkey="$(gpg --homedir "$home" --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" && ++n == 2 { print $10 }')"
    gpg --homedir "$home" --batch --export "$primary" >"$home.pub"
    gpg --homedir "$home" --batch --armor --export-secret-subkeys "$subkey!" | base64 -w 0 >"$home.ci"
    gpg --homedir "$home" --batch --armor --export-secret-keys "$primary" | base64 -w 0 >"$home.full"
}

make_key "$tmp/other"
# A key whose signing subkey is revoked after its CI secret was exported.
make_key "$tmp/revoked"
printf 'key 1\nrevkey\ny\n1\n\ny\nsave\n' \
    | gpg --homedir "$tmp/revoked" --batch --command-fd 0 --edit-key "$primary" >/dev/null 2>&1
gpg --homedir "$tmp/revoked" --batch --export "$primary" >"$tmp/revoked.pub"
make_key "$tmp/key"

# --- import-signing-key.sh ------------------------------------------------------
# The homes are registered here, outside the subshells import runs in.
for name in good full other revoked empty garbage; do
    homes+=("$tmp/import-$name")
done
import() {
    local name="$1" public_key="${PUBLIC_KEY:-$tmp/key.pub}"
    shift
    "$@" "$tools/import-signing-key.sh" "$tmp/import-$name" "$public_key"
}

if out="$(import good env FLATPAK_SIGNING_KEY="$(cat "$tmp/key.ci")" 2>&1)" && [ "$out" = "$subkey" ]; then
    ok "the CI secret imports and gives the subkey's fingerprint"
else
    not_ok "the CI secret: $out"
fi
if import full env FLATPAK_SIGNING_KEY="$(cat "$tmp/key.full")" >/dev/null 2>&1; then
    not_ok "a secret with the primary key's secret is accepted"
else
    ok "a secret with the primary key's secret is refused"
fi
if import other env FLATPAK_SIGNING_KEY="$(cat "$tmp/other.ci")" >/dev/null 2>&1; then
    not_ok "a subkey of another key is accepted"
else
    ok "a subkey of another key is refused"
fi
if PUBLIC_KEY="$tmp/revoked.pub" import revoked env FLATPAK_SIGNING_KEY="$(cat "$tmp/revoked.ci")" >/dev/null 2>&1; then
    not_ok "a revoked subkey is accepted"
else
    ok "a revoked subkey is refused"
fi
if import empty env FLATPAK_SIGNING_KEY= >/dev/null 2>&1; then
    not_ok "an empty secret is accepted"
else
    ok "an empty secret is refused"
fi
if import garbage env FLATPAK_SIGNING_KEY="bm90IGEga2V5Cg==" >/dev/null 2>&1; then
    not_ok "garbage is accepted"
else
    ok "garbage is refused"
fi

# --- build-site.sh ----------------------------------------------------------------
site="$tmp/site"
mkdir -p "$site/flatpak/repo"
: >"$site/flatpak/repo/summary"
c1="$(printf 'a%.0s' {1..64})"
c2="$(printf 'b%.0s' {1..64})"
printf 'v1.0.0\t1.0.0\t%s\nv1.1.0\t1.1.0\t%s\n' "$c1" "$c2" >"$tmp/commits.tsv"
if "$tools/build-site.sh" "$site" "$tmp/key.pub" "$tmp/commits.tsv" >/dev/null; then
    ok "build-site.sh runs"
else
    not_ok "build-site.sh failed"
fi
flatpak_dir="$site/flatpak"
index="$flatpak_dir/index.html"
ref_file="$flatpak_dir/io.github.kontofux.Kontofux.flatpakref"
grouped="$(printf '%s\n' "$primary" | sed 's/.\{4\}/& /g; s/ $//')"

# Runs a check (the arguments) and reports it under NAME.
check() {
    local name="$1"
    shift
    if "$@"; then ok "$name"; else not_ok "$name"; fi
}
carries_key() { sed -n 's/^GPGKey=//p' "$1" | base64 -d | cmp -s - "$tmp/key.pub"; }
index_filled_in() {
    grep -qF "Newest version: <strong>1.1.0</strong>" "$index" && grep -qF "$grouped" "$index" \
        && grep -qF "<code>$c1</code>" "$index" && ! grep -q '@[A-Z_]*@' "$index"
}
newest_first() {
    [ "$(grep -n "$c2" "$index" | cut -d: -f1)" -lt "$(grep -n "$c1" "$index" | cut -d: -f1)" ]
}
releases_json() {
    [ "$(jq -r '.releases | map("\(.tag) \(.version) \(.commit)") | join(",")' "$flatpak_dir/releases.json")" \
        = "v1.0.0 1.0.0 $c1,v1.1.0 1.1.0 $c2" ]
}

for file in "$flatpak_dir/kontofux.flatpakrepo" "$ref_file"; do
    check "${file##*/} carries the key" carries_key "$file"
    check "${file##*/} names the repository" grep -qx 'Url=https://kontofux.github.io/flatpak/repo/' "$file"
done
check ".flatpakref names Flathub as runtime repository" \
    grep -qx 'RuntimeRepo=https://dl.flathub.org/repo/flathub.flatpakrepo' "$ref_file"
check ".flatpakref names branch stable" grep -qx 'Branch=stable' "$ref_file"
check "kontofux.gpg is the key" cmp -s "$flatpak_dir/kontofux.gpg" "$tmp/key.pub"
check "releases.json lists the releases" releases_json
check "index.html is filled in" index_filled_in
check "index.html lists the newest release first" newest_first
check "the root index.html exists" test -f "$site/index.html"

printf 'v1.0.0\t1.0.0\t<script>\n' >"$tmp/bad.tsv"
if "$tools/build-site.sh" "$site" "$tmp/key.pub" "$tmp/bad.tsv" >/dev/null 2>&1; then
    not_ok "build-site.sh accepts a malformed commit"
else
    ok "build-site.sh refuses a malformed commit"
fi

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "PASS: import-signing-key.sh, build-site.sh"
