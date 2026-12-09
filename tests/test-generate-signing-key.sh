#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# End-to-end test of tools/generate-signing-key.sh with a throwaway key.
# The script asks for the passphrase through pinentry; here a wrapper for
# gpg, first in PATH, answers in loopback mode instead, so the script itself
# runs unchanged. Every check of the results uses the real
# gpg in fresh temporary homes. Everything lives in one temporary directory
# that is removed at the end.

set -euo pipefail
umask 077

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../tools/generate-signing-key.sh"

real_gpg="$(command -v gpg)"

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

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

# Sets $home to a new empty GnuPG home (not in a subshell, so that cleanup
# knows it and removes its agent's socket directory).
new_home() {
    home="$(mktemp -d "$tmp/home.XXXXXX")"
    homes+=("$home")
}

passphrase_file="$tmp/passphrase"
printf 'correct horse battery staple' >"$passphrase_file"

wrappers="$tmp/bin"
mkdir "$wrappers"
# Where the script gives a passphrase itself (the empty one of the new
# keys), the wrapper adds none.
cat >"$wrappers/gpg" <<EOF
#!/bin/sh
for arg; do
    [ "\$arg" = --passphrase ] && exec "$real_gpg" "\$@"
done
exec "$real_gpg" --pinentry-mode loopback --passphrase-file "$passphrase_file" "\$@"
EOF
chmod +x "$wrappers/gpg"

run_dir="$tmp/run"
mkdir "$run_dir"
out="$tmp/out"

echo "Generating a throwaway key …"
PATH="$wrappers:$PATH" XDG_RUNTIME_DIR="$run_dir" "$script" "$out" </dev/null >"$tmp/log" 2>&1 \
    || { cat "$tmp/log" >&2; fail "the script failed"; }

# --- files and permissions --------------------------------------------------
[ "$(stat -c %a "$out")" = 700 ] || fail "output directory is not owner-only"
for file in kontofux.gpg fingerprint.txt offline-secret-key.asc revocation-certificate.asc ci-signing-subkey.base64; do
    [ -s "$out/$file" ] || fail "$file is missing or empty"
    [ "$(stat -c %a "$out/$file")" = 600 ] || fail "$file is not owner-only"
done
[ -z "$(ls -A "$run_dir")" ] || fail "the script left files in its temporary directory"

# --- the public key -----------------------------------------------------------
new_home
listing="$("$real_gpg" --homedir "$home" --batch --with-colons --show-keys "$out/kontofux.gpg" 2>/dev/null)"
primary="$(printf '%s\n' "$listing" | awk -F: '$1 == "fpr" { print $10; exit }')"
subkey="$(printf '%s\n' "$listing" | awk -F: '$1 == "fpr" && ++n == 2 { print $10 }')"
grep -q "$primary" "$out/fingerprint.txt" || fail "fingerprint.txt doesn't name the primary key"
printf '%s\n' "$listing" | awk -F: '$1 == "pub" && $3 == 4096 && $4 == 1 && $7 == "" && $12 ~ /^c[A-Z]*$/ { ok = 1 } END { exit !ok }' \
    || fail "the primary key is not an RSA 4096 certify-only key without expiry"
printf '%s\n' "$listing" | awk -F: '$1 == "sub" { n++; if ($3 == 4096 && $4 == 1 && $7 == "" && $12 == "s") ok++ } END { exit !(n == 1 && ok == 1) }' \
    || fail "there is not exactly one RSA 4096 signing subkey without expiry"
printf '%s\n' "$listing" | awk -F: '$1 == "uid" { n++; if ($10 == "Kontofux Flatpak repository") ok++ } END { exit !(n == 1 && ok == 1) }' \
    || fail "the user ID is not exactly \"Kontofux Flatpak repository\""

# --- the CI secret --------------------------------------------------------------
[ "$(wc -l <"$out/ci-signing-subkey.base64")" -eq 1 ] || fail "the CI secret is not one line"
new_home
ci_home="$home"
base64 -d "$out/ci-signing-subkey.base64" >"$tmp/ci.asc"
head -n 1 "$tmp/ci.asc" | grep -q '^-----BEGIN PGP PRIVATE KEY BLOCK-----$' || fail "the CI secret is not an armored secret key"
"$real_gpg" --homedir "$ci_home" --batch --import "$tmp/ci.asc" 2>/dev/null || fail "the CI secret does not import"
secrets="$("$real_gpg" --homedir "$ci_home" --batch --with-colons --list-secret-keys)"
printf '%s\n' "$secrets" | awk -F: '$1 == "sec" && $15 == "#" { ok = 1 } END { exit !ok }' \
    || fail "the CI secret contains a usable primary secret key"
printf '%s\n' "$secrets" | awk -F: -v want="$subkey" '$1 == "ssb" && $15 == "+" { n++ } $1 == "fpr" && $10 == want { found = 1 } END { exit !(n == 1 && found) }' \
    || fail "the CI secret does not hold exactly the signing subkey"
# The primary's secret is needed to certify; the stub must not allow it.
if "$real_gpg" --homedir "$ci_home" --batch --pinentry-mode error --quick-add-key "$primary" rsa2048 sign never >/dev/null 2>&1; then
    fail "the CI keyring can add subkeys, so it holds the primary secret key"
fi
printf 'payload\n' >"$tmp/payload"
"$real_gpg" --homedir "$ci_home" --batch --pinentry-mode error --detach-sign --output "$tmp/payload.sig" "$tmp/payload" 2>/dev/null \
    || fail "the CI secret cannot sign without a passphrase"
new_home
gpgv --homedir "$home" --keyring "$out/kontofux.gpg" "$tmp/payload.sig" "$tmp/payload" 2>/dev/null \
    || fail "the signature does not verify against the public key"
new_home
"$real_gpg" --homedir "$home" --batch --list-packets "$tmp/payload.sig" 2>/dev/null \
    | grep -q "keyid ${subkey: -16}" || fail "the signature was not made by the signing subkey"

# --- the offline backup -----------------------------------------------------------
new_home
offline_home="$home"
"$real_gpg" --homedir "$offline_home" --batch --import "$out/offline-secret-key.asc" 2>/dev/null \
    || fail "the offline backup does not import"
"$real_gpg" --homedir "$offline_home" --batch --with-colons --list-secret-keys \
    | awk -F: '$1 == "sec" && $15 == "+" { ok = 1 } END { exit !ok }' \
    || fail "the offline backup lacks the primary secret key"
if "$real_gpg" --homedir "$offline_home" --batch --pinentry-mode error --detach-sign --output "$tmp/unprotected.sig" "$tmp/payload" >/dev/null 2>&1; then
    fail "the offline backup is not protected by a passphrase"
fi
"$real_gpg" --homedir "$offline_home" --batch --pinentry-mode loopback --passphrase-file "$passphrase_file" \
    --quick-add-key "$primary" rsa2048 sign never 2>/dev/null \
    || fail "the offline backup cannot add a subkey with the passphrase"

# --- the revocation certificate -------------------------------------------------
new_home
revoke_home="$home"
"$real_gpg" --homedir "$revoke_home" --batch --import "$out/kontofux.gpg" 2>/dev/null
sed 's/^:-----BEGIN/-----BEGIN/' "$out/revocation-certificate.asc" >"$tmp/revoke.asc"
"$real_gpg" --homedir "$revoke_home" --batch --import "$tmp/revoke.asc" 2>/dev/null \
    || fail "the revocation certificate does not import"
"$real_gpg" --homedir "$revoke_home" --batch --with-colons --list-keys "$primary" \
    | awk -F: '$1 == "pub" && $2 == "r" { ok = 1 } END { exit !ok }' \
    || fail "the revocation certificate does not revoke the key"

# --- refusing to overwrite ------------------------------------------------------
if PATH="$wrappers:$PATH" XDG_RUNTIME_DIR="$run_dir" "$script" "$out" </dev/null >/dev/null 2>&1; then
    fail "the script wrote into an existing directory"
fi

# --- a failure after the CI secret was written leaves nothing behind -------------
failing="$tmp/failing-bin"
mkdir "$failing"
cat >"$failing/gpg" <<EOF
#!/bin/sh
for arg; do
    [ "\$arg" = --passwd ] && exit 2
done
exec "$wrappers/gpg" "\$@"
EOF
chmod +x "$failing/gpg"
if PATH="$failing:$PATH" XDG_RUNTIME_DIR="$run_dir" "$script" "$tmp/out-failed" </dev/null >/dev/null 2>&1; then
    fail "the script succeeded without setting a passphrase"
fi
[ ! -e "$tmp/out-failed" ] || fail "a failed run left its output directory"
[ -z "$(ls -A "$run_dir")" ] || fail "a failed run left files in its temporary directory"

echo "PASS: generate-signing-key.sh"
