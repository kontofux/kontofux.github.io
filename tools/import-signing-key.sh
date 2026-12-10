#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Imports the CI signing key from the environment variable
# FLATPAK_SIGNING_KEY (base64 of the armored signing subkey, see
# docs/signing-key.md) into a new GnuPG home, checks it, and prints the
# signing subkey's fingerprint. The key never appears on a command line or
# in a file other than the GnuPG home's own key store.
#
#   tools/import-signing-key.sh GNUPGHOME PUBLIC-KEY
#
# Checks: the secret holds no usable primary secret key, exactly one
# signing subkey, belongs to the committed public key PUBLIC-KEY, in which
# the subkey is neither revoked nor expired, and signs without a
# passphrase, verifiably against PUBLIC-KEY.

set -euo pipefail
umask 077

# shellcheck source=tools/common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
require_commands gpg gpg-agent gpgconf gpgv awk base64 realpath

[ $# -eq 2 ] || die "usage: $0 GNUPGHOME PUBLIC-KEY"
home="$1"
public_key="$2"
[ -n "${FLATPAK_SIGNING_KEY:-}" ] || die "FLATPAK_SIGNING_KEY is empty (is the environment's secret set?)"
[ -s "$public_key" ] || die "$public_key is missing: commit the public key first (docs/signing-key.md)"
[ ! -e "$home" ] || die "$home already exists"
mkdir -m 700 -- "$home"

g() {
    gpg --homedir "$home" --batch --no-tty "$@"
}

# printf is a shell builtin: the secret goes through a pipe, not argv.
printf '%s' "$FLATPAK_SIGNING_KEY" | base64 -d | g --import 2>/dev/null \
    || die "FLATPAK_SIGNING_KEY is not a base64-encoded OpenPGP key"
unset FLATPAK_SIGNING_KEY

listing="$(g --with-colons --list-secret-keys)"
[ "$(printf '%s\n' "$listing" | awk -F: '$1 == "sec" { n++ } END { print n + 0 }')" -eq 1 ] \
    || die "the secret must hold exactly one key"
printf '%s\n' "$listing" | awk -F: '$1 == "sec" && $15 == "#" { ok = 1 } END { exit !ok }' \
    || die "the secret contains the primary secret key; it must hold the signing subkey only"
primary="$(printf '%s\n' "$listing" | awk -F: '$1 == "fpr" { print $10; exit }')"
[ "$primary" = "$(primary_fingerprint "$public_key")" ] \
    || die "the secret does not belong to the public key $public_key"
subkeys="$(printf '%s\n' "$listing" | awk -F: '
    $1 == "ssb" { candidate = ($12 ~ /s/ && $15 == "+" && $2 != "r" && $2 != "e") ; next }
    $1 == "fpr" && candidate { print $10; candidate = 0 }')"
[ "$(printf '%s\n' "$subkeys" | grep -c .)" -eq 1 ] \
    || die "the secret must hold exactly one usable signing subkey"

check="$(mktemp -d)"
trap 'gpgconf --homedir "$check/home" --kill all 2>/dev/null || true; gpgconf --homedir "$check/home" --remove-socketdir 2>/dev/null || true; rm -rf -- "$check"' EXIT
mkdir -m 700 "$check/home"

# gpgv accepts a signature of a revoked subkey with a mere warning; OSTree
# clients that know the revocation reject it.
validity="$(gpg --homedir "$check/home" --batch --no-tty --with-colons --show-keys -- "$public_key" 2>/dev/null \
    | awk -F: -v want="$subkeys" '$1 == "sub" { validity = $2 } $1 == "fpr" && $10 == want { print validity }')"
[ -n "$validity" ] || die "the signing subkey is not in $public_key"
case "$validity" in
    r | e) die "the signing subkey is revoked or expired in $public_key" ;;
esac

printf 'kontofux signing check\n' >"$check/data"
g --pinentry-mode error --local-user "$subkeys!" --detach-sign --output "$check/data.sig" "$check/data" 2>/dev/null \
    || die "the signing subkey cannot sign without a passphrase"
gpgv --homedir "$check/home" --keyring "$(realpath -- "$public_key")" "$check/data.sig" "$check/data" 2>/dev/null \
    || die "a signature of the subkey does not verify against $public_key"

printf '%s\n' "$subkeys"
