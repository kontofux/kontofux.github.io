#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tests what the Publish job build runs: tools/import-signing-key.sh (the
# gate the CI secret passes), tools/build-repo.sh (with bundles made the way
# the release contract asks) and tools/build-site.sh, with throwaway keys
# made of the same parts as the real one: a certify-only primary key with a
# signing subkey. Ed25519 instead of RSA 4096 only to be fast. Everything
# lives in one temporary directory, Flatpak's installations too (only its
# build commands run).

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
export FLATPAK_USER_DIR="$tmp/flatpak-user" FLATPAK_SYSTEM_DIR="$tmp/flatpak-system"

ok() { echo "ok: $*"; }
not_ok() {
    echo "FAIL: $*"
    failures=$((failures + 1))
}

# Runs a check (the arguments) and reports it under NAME.
check() {
    local name="$1"
    shift
    if "$@"; then ok "$name"; else not_ok "$name"; fi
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

# Without gpgv, as in a slim Debian image without recommended packages: a
# PATH with every command but gpgv.
no_gpgv="$tmp/no-gpgv"
mkdir "$no_gpgv"
IFS=: read -ra path_dirs <<<"$PATH"
for dir in "${path_dirs[@]}"; do
    for file in "$dir"/*; do
        name="${file##*/}"
        if [ "$name" != gpgv ] && [ -x "$file" ] && [ ! -e "$no_gpgv/$name" ]; then
            ln -s -- "$file" "$no_gpgv/$name"
        fi
    done
done
if out="$(PATH="$no_gpgv" import no-gpgv env FLATPAK_SIGNING_KEY="$(cat "$tmp/key.ci")" 2>&1)"; then
    not_ok "the import succeeds without gpgv"
elif [ "$out" = "import-signing-key.sh: error: gpgv is missing; install it first" ]; then
    ok "without gpgv the import names it as missing"
else
    not_ok "without gpgv: $out"
fi

# --- build-repo.sh ----------------------------------------------------------------
# Two releases made as the release contract asks (README.md): exported to a
# repository without signatures, then bundled. $tmp/bundles is laid out as
# fetch-releases.sh writes it.
app_ref="app/io.github.kontofux.Kontofux/x86_64/stable"
bundles="$tmp/bundles"
mkdir "$bundles"
ostree --repo="$tmp/app-repo" init --mode=archive
make_bundle() {
    local version="$1" app="$tmp/app-$1" file="v$1/io.github.kontofux.Kontofux-$1-x86_64.flatpak"
    mkdir -p "$app/files/share/metainfo" "$bundles/v$version"
    printf '[Application]\nname=io.github.kontofux.Kontofux\nruntime=org.gnome.Platform/x86_64/49\nsdk=org.gnome.Sdk/x86_64/49\n' \
        >"$app/metadata"
    cat >"$app/files/share/metainfo/io.github.kontofux.Kontofux.metainfo.xml" <<METAINFO
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>io.github.kontofux.Kontofux</id>
  <name>Kontofux</name>
  <summary>Test</summary>
  <metadata_license>CC0-1.0</metadata_license>
  <releases><release version="$version" date="2026-01-01"/></releases>
</component>
METAINFO
    flatpak build-finish --command=kontofux "$app" >/dev/null
    flatpak build-export --disable-sandbox "$tmp/app-repo" "$app" stable >/dev/null
    flatpak build-bundle --repo-url=https://kontofux.github.io/flatpak/repo/ \
        --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo --gpg-keys="$tmp/key.pub" \
        "$tmp/app-repo" "$bundles/$file" io.github.kontofux.Kontofux stable
    printf 'v%s\t%s\t%s\t%s\n' "$version" "$version" "$file" "$(sha256sum "$bundles/$file" | cut -d ' ' -f 1)" \
        >>"$bundles/manifest.tsv"
}
make_bundle 1.0.0
old_commit="$(ostree --repo="$tmp/app-repo" rev-parse "$app_ref")"
make_bundle 1.1.0
new_commit="$(ostree --repo="$tmp/app-repo" rev-parse "$app_ref")"

repo="$tmp/repo"
if "$tools/build-repo.sh" "$repo" "$tmp/import-good" "$subkey" "$tmp/key.pub" "$bundles" "$tmp/repo-commits.tsv" >/dev/null; then
    ok "build-repo.sh runs"
else
    not_ok "build-repo.sh failed"
fi

# A client that trusts only the public key, as verify-site.sh checks the
# live site.
client="$tmp/client"
ostree --repo="$client" init --mode=bare-user-only
ostree --repo="$client" remote add --set=gpg-verify=true --set=gpg-verify-summary=true \
    --gpg-import="$tmp/key.pub" test "file://$repo" >/dev/null
commits_listed() {
    [ "$(cat "$tmp/repo-commits.tsv")" = "$(printf 'v1.0.0\t1.0.0\t%s\nv1.1.0\t1.1.0\t%s' "$old_commit" "$new_commit")" ]
}
newest_through_delta() {
    ostree --repo="$client" pull --require-static-deltas test "$app_ref" >/dev/null 2>&1 \
        && [ "$(ostree --repo="$client" rev-parse "test:$app_ref")" = "$new_commit" ]
}
signed() {
    ostree --repo="$client" pull --commit-metadata-only test "$1" >/dev/null 2>&1 \
        && ostree --repo="$client" show --gpg-verify-remote=test "$1" 2>/dev/null | grep -q 'Good signature'
}
delta_listed() {
    ostree --repo="$client" remote summary test 2>/dev/null | grep -qF "'$old_commit-$new_commit'"
}
check "COMMITS.tsv lists the bundles' commits, oldest first" commits_listed
check "stable is the newest commit, from a signed summary, through its delta" newest_through_delta
check "the newest commit is signed" signed "$new_commit"
check "the older commit is signed" signed "$old_commit"
check "the summary lists the delta from the older commit" delta_listed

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
echo "PASS: import-signing-key.sh, build-repo.sh, build-site.sh"
