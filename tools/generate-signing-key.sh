#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Creates the OpenPGP key that signs the Flatpak repository. Run it once, on
# your own machine, in a terminal: GnuPG asks for the primary key's
# passphrase through pinentry. See docs/signing-key.md for what to do with
# the files it writes.
#
#   tools/generate-signing-key.sh OUTPUT-DIR
#
# The key: an RSA 4096 primary key that only certifies, with the user ID
# "Kontofux Flatpak repository" (no e-mail address), and one RSA 4096
# signing subkey. Neither expires: Flatpak keeps the public key a user got
# at installation and never refreshes it on its own, so an expired key would
# silently stop all updates.
#
# OUTPUT-DIR (created, owner-only; it must not exist yet) receives:
#   kontofux.gpg                 public key, binary: commit as flatpak/kontofux.gpg
#   fingerprint.txt              fingerprints of the primary key and the subkey
#   offline-secret-key.asc       full secret key, protected by the passphrase
#   revocation-certificate.asc   revokes the whole key (keep offline)
#   ci-signing-subkey.base64     the signing subkey alone, without passphrase,
#                                base64 on one line: the FLATPAK_SIGNING_KEY secret
#
# Everything else lives in temporary GnuPG homes in $XDG_RUNTIME_DIR (a RAM
# file system on systemd-based systems) that are removed at the end, also on
# errors and interrupts. Your own keyring (~/.gnupg) is never used.

set -euo pipefail
umask 077

# shellcheck source=tools/common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

readonly USER_ID="Kontofux Flatpak repository"

usage() {
    printf 'Usage: %s OUTPUT-DIR\n' "$0" >&2
    exit 2
}

[ $# -eq 1 ] || usage

for tool in gpg gpgv gpg-connect-agent gpgconf base64 realpath; do
    command -v "$tool" >/dev/null || die "$tool is missing (GnuPG 2.2 or later is needed)"
done

out="$(realpath -ms -- "$1")"
[ ! -e "$out" ] && [ ! -L "$out" ] || die "$out already exists; name a new directory"
gpg_version="$(gpg --version | awk 'NR == 1 { print $NF }')"
case "$gpg_version" in
    1.* | 2.0.* | 2.1.*) die "GnuPG $gpg_version is too old; 2.2 or later is needed" ;;
esac

# pinentry in a terminal needs to know which one.
if tty -s; then
    GPG_TTY="$(tty)"
    export GPG_TTY
fi

work_base="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"
if [ "$(stat -f -c %T -- "$work_base")" != tmpfs ]; then
    printf 'Warning: %s is not a RAM file system; the key is briefly unprotected there.\n' "$work_base" >&2
    printf 'Set XDG_RUNTIME_DIR or TMPDIR to a tmpfs directory to avoid that (Ctrl-C to stop).\n' >&2
    sleep 5
fi
work="$(mktemp -d "$work_base/kontofux-signing-key.XXXXXXXXXX")"
primary_home="$work/primary"
ci_home="$work/ci"
check_home="$work/check"
mkdir -m 700 -- "$primary_home" "$ci_home" "$check_home"

# An incomplete output directory (it may hold the CI secret) is removed too.
complete=false
created_out=false
cleanup() {
    local home
    for home in "$primary_home" "$ci_home" "$check_home"; do
        gpgconf --homedir "$home" --kill all >/dev/null 2>&1 || true
        gpgconf --homedir "$home" --remove-socketdir >/dev/null 2>&1 || true
    done
    rm -rf -- "$work"
    if $created_out && ! $complete; then
        rm -rf -- "$out"
        echo "Nothing was kept." >&2
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

g() {
    local home="$1"
    shift
    gpg --homedir "$home" --batch --no-greeting "$@"
}

# The fingerprint of the n-th key (1: primary, 2: first subkey) in a home.
nth_fingerprint() {
    g "$1" --with-colons --list-keys 2>/dev/null | awk -F: -v n="$2" '$1 == "fpr" && ++i == n { print $10; exit }'
}

nth_keygrip() {
    g "$1" --with-colons --with-keygrip --list-keys 2>/dev/null | awk -F: -v n="$2" '$1 == "grp" && ++i == n { print $10; exit }'
}

# The protection of the secret key with this keygrip: P (passphrase), C (none).
protection() {
    gpg-connect-agent --homedir "$1" "KEYINFO $2" /bye | awk '$1 == "S" && $2 == "KEYINFO" { print $8 }'
}

# The keys are created without a passphrase, in a temporary home in RAM,
# and get it only after the subkey has been copied out for CI: removing a
# passphrase from a subkey whose primary key's secret is missing isn't
# possible with gpg's own commands. The unprotected primary key exists for
# these seconds only in the temporary home, readable only by you.
echo "Creating the key (RSA 4096, this takes a moment) …"
g "$primary_home" --passphrase '' --quick-generate-key "$USER_ID" rsa4096 cert never 2>/dev/null \
    || die "could not create the primary key"
primary="$(nth_fingerprint "$primary_home" 1)"
[ -n "$primary" ] || die "could not read the new key's fingerprint"
g "$primary_home" --passphrase '' --quick-add-key "$primary" rsa4096 sign never 2>/dev/null \
    || die "could not create the signing subkey"
subkey="$(nth_fingerprint "$primary_home" 2)"
[ -n "$subkey" ] || die "could not read the subkey's fingerprint"
primary_grip="$(nth_keygrip "$primary_home" 1)"
subkey_grip="$(nth_keygrip "$primary_home" 2)"

# The CI secret: the subkey alone (the primary key only as a stub without
# secret), imported into a second keyring and exported again from there.
mkdir -m 700 -- "$out"
created_out=true
g "$primary_home" --export-secret-subkeys "$subkey!" | g "$ci_home" --import 2>/dev/null \
    || die "could not copy the subkey into the CI keyring"
g "$ci_home" --armor --export-secret-subkeys "$subkey!" | base64 -w 0 >"$out/ci-signing-subkey.base64"
echo >>"$out/ci-signing-subkey.base64"

echo
echo "Now GnuPG asks for the passphrase of the primary key: choose a strong one"
echo "and keep it in your password manager. It protects the offline copy of the"
echo "key; the CI secret has none."
gpg --homedir "$primary_home" --passwd "$primary" || die "the passphrase was not set"
for grip in "$primary_grip" "$subkey_grip"; do
    [ "$(protection "$primary_home" "$grip")" = P ] \
        || die "the key has no passphrase; run the script again and enter one"
done

g "$primary_home" --export "$primary" >"$out/kontofux.gpg"
printf 'primary key:     %s\nsigning subkey:  %s\n' "$primary" "$subkey" >"$out/fingerprint.txt"
cp -- "$primary_home/openpgp-revocs.d/$primary.rev" "$out/revocation-certificate.asc"
echo "Exporting the offline copy (GnuPG may ask for the passphrase again) …"
g "$primary_home" --armor --export-secret-keys "$primary" >"$out/offline-secret-key.asc" \
    || die "could not export the offline copy"

# Check the CI secret the way CI uses it, in a fresh keyring: it imports,
# signs without a passphrase, the signature verifies against the public key,
# and the primary key's secret is not in it.
base64 -d "$out/ci-signing-subkey.base64" | g "$check_home" --import 2>/dev/null \
    || die "the CI secret does not import"
secrets="$(g "$check_home" --with-colons --list-secret-keys)"
printf '%s\n' "$secrets" | awk -F: '$1 == "sec" && $15 == "#" { ok = 1 } END { exit !ok }' \
    || die "the CI secret contains the primary key's secret"
printf '%s\n' "$secrets" | awk -F: '$1 == "ssb" && $12 ~ /s/ && $15 == "+" { n++ } END { exit n != 1 }' \
    || die "the CI secret does not hold exactly one signing subkey"
printf 'kontofux signing check\n' >"$work/check.txt"
g "$check_home" --pinentry-mode error --local-user "$subkey!" \
    --detach-sign --output "$work/check.sig" "$work/check.txt" \
    || die "the CI secret cannot sign without a passphrase"
gpgv --homedir "$check_home" --keyring "$out/kontofux.gpg" "$work/check.sig" "$work/check.txt" 2>/dev/null \
    || die "a signature of the CI secret does not verify against the public key"

complete=true
cat <<EOF

Done. The files are in $out:

  kontofux.gpg                 public key: commit it as flatpak/kontofux.gpg
  fingerprint.txt              $primary
  offline-secret-key.asc       offline only (with the passphrase in your password manager)
  revocation-certificate.asc   offline only, kept apart from the secret key
  ci-signing-subkey.base64     paste into the secret FLATPAK_SIGNING_KEY of the
                               environment flatpak-signing, then delete it

Next: docs/signing-key.md, "After generating the key".
EOF
