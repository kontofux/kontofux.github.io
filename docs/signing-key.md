# The signing key

Flatpak checks every commit and the summary of the repository against the
public key a user received at installation (from the `.flatpakrepo`, the
`.flatpakref` or a release's `.flatpak` file). The key's security is the
security of every Kontofux installation: whoever can sign and serve files
at the repository's address can install software on users' machines.

## Structure

- **Primary key** (RSA 4096): only certifies. It signs nothing published;
  it exists to add, revoke and replace subkeys. It is kept offline,
  protected by a passphrase.
- **Signing subkey** (RSA 4096): signs commits and the summary. It is the
  only secret CI holds, without a passphrase: a passphrase kept in the same
  secret store would add nothing, and reusing the primary key's passphrase
  would expose the offline key.
- User ID `Kontofux Flatpak repository`, without an e-mail address.
- **No expiry**, on either key. Flatpak keeps the key a user got at
  installation and never fetches a new one on its own; an expired key's
  signatures are invalid, so every installation would silently stop
  updating. (A key can be replaced deliberately, see below.)

## Generating the key

On your own machine, in a terminal, with GnuPG 2.2 or later:

```sh
tools/generate-signing-key.sh ~/kontofux-signing-key
```

The script creates the key in temporary GnuPG homes in `$XDG_RUNTIME_DIR`
(a RAM file system on systemd-based systems; it warns if not), never in
`~/.gnupg`, and deletes them at the end. It asks once for the primary key's
passphrase (pinentry, entered twice) and maybe again when exporting the
offline copy. It then checks the CI secret as CI will: it imports into a
fresh keyring, holds no primary secret key, signs without a passphrase, and
the signature verifies against the public key.

The output directory (owner-only) holds:

| File | What it is | Where it goes |
|---|---|---|
| `kontofux.gpg` | public key (binary) | commit as `flatpak/kontofux.gpg`; copy into the app repository for the bundles |
| `fingerprint.txt` | fingerprints of the key and the subkey | anywhere; the install page shows the key's fingerprint |
| `offline-secret-key.asc` | full secret key, protected by the passphrase | offline, two copies, e.g. on two encrypted USB sticks kept in different places |
| `revocation-certificate.asc` | revokes the whole key, even without its secret | offline and apart from the secret key, e.g. in your password manager and printed |
| `ci-signing-subkey.base64` | the signing subkey alone, no passphrase, base64 on one line | the environment secret, then delete the file |

The passphrase belongs in your password manager, not next to the offline
copies. After setting the secret, delete the output directory's copies that
aren't needed there (`ci-signing-subkey.base64` in any case; it can be
exported again from the offline key).

## Setting the CI secret

Settings → Environments → `flatpak-signing` → Environment secrets → Add
secret, name `FLATPAK_SIGNING_KEY`, value: the content of
`ci-signing-subkey.base64` (one line). Or with the GitHub CLI, which reads
the value from standard input, not from the command line:

```sh
gh secret set FLATPAK_SIGNING_KEY --env flatpak-signing \
  --repo kontofux/kontofux.github.io < ~/kontofux-signing-key/ci-signing-subkey.base64
```

The publish workflow refuses a secret that contains the primary key's
secret, more than one signing subkey, a subkey of another key than
`flatpak/kontofux.gpg`, a revoked or expired subkey, or one that needs a
passphrase ([`tools/import-signing-key.sh`](../tools/import-signing-key.sh)).

## How a new key reaches existing users

Flatpak trusts the keys it got at installation. The only way it receives
others is the repository summary: `flatpak build-update-repo --gpg-import`
puts a public keyring into it (`xa.gpg-keys`), and on the next update
Flatpak adds those keys to the remote's keyring, provided the summary
verifies against the keys it already has. Every publish includes
`flatpak/kontofux.gpg` that way, so changing the committed public key and
publishing (with *rebuild*) is how a new subkey, or a revocation, gets to
users. Two facts decide the procedures below:

- A signature counts if at least one valid signature by a trusted key is
  there. A revoked or expired key's signature is invalid, but only once
  the user's keyring knows of the revocation.
- A user whose Flatpak doesn't update while the summary is signed by a key
  it knows can't take part in the change. It then refuses all updates
  (unverifiable signatures are never accepted) until the user imports the
  new key by hand:

  ```sh
  curl -fsSLO https://kontofux.github.io/flatpak/kontofux.gpg
  # compare: gpg --show-keys kontofux.gpg  (fingerprint as published)
  flatpak remote-modify --gpg-import=kontofux.gpg kontofux
  ```

  (`kontofux` is the remote added from the `.flatpakrepo` or `.flatpakref`;
  `kontofux-origin` the one a release's `.flatpak` file added; `flatpak
  remotes` lists them.) Reinstalling from the install page also works.

All the commands below work on a temporary copy of the offline key in a
RAM file system; afterwards that copy is deleted:

```sh
umask 077
export GNUPGHOME="$(mktemp -d "$XDG_RUNTIME_DIR/kontofux-key.XXXXXXXXXX")"
gpg --import offline-secret-key.asc
FPR=...   # the primary key's fingerprint, from fingerprint.txt
# … steps …
gpgconf --kill all; gpgconf --remove-socketdir; rm -rf "$GNUPGHOME"; unset GNUPGHOME
```

Rehearse a procedure with a throwaway key before doing it with the real one.

## If the CI secret leaks

The leaked subkey alone can't harm users: an attacker must also serve
files at the repository's address (control of this GitHub organisation or
of GitHub Pages, or a broken TLS connection). But the subkey stays trusted
by every installation until a revocation reaches it, so replace it in two
phases.

1. **Right away**: rotate everything that may have exposed it (who had
   access to the environment, the runner logs); check the repository's
   recent workflow runs and deployments. Keep the secret in place for
   phase 1 (it is the one key all users trust; removing it would stop
   publishing), or remove it until you are ready.
2. **Phase 1, new subkey**: in the temporary home, remove the passphrase
   of the copy (`gpg --passwd $FPR`: enter the passphrase, then leave the
   new one empty and confirm), add a subkey (`gpg --quick-add-key $FPR
   rsa4096 sign never`), export its CI secret (`gpg --armor
   --export-secret-subkeys NEWSUBKEY! | base64 -w 0 > new-ci-signing-subkey.base64`),
   export the public key (`gpg --export $FPR > kontofux.gpg`), set a
   passphrase again (`gpg --passwd $FPR`) and export the new offline copy
   (`gpg --armor --export-secret-keys $FPR > offline-secret-key.asc`).
   Commit `kontofux.gpg` (both subkeys, the old one not yet revoked),
   leave the old subkey as `FLATPAK_SIGNING_KEY`, and publish with
   *rebuild*. Every installation that updates now gets the new subkey.
3. **Wait**, as long as you can afford: each user's Flatpak must update
   once in this phase (GNOME Software checks daily). There is no way to
   know who did; a few weeks is a reasonable compromise.
4. **Phase 2, revoke**: in the temporary home, revoke the old subkey
   (`gpg --edit-key $FPR`, `key N` for the old subkey, `revkey`, reason
   "Key has been compromised", `save`), export the public key and the
   offline copy as above, commit `kontofux.gpg`, set
   `FLATPAK_SIGNING_KEY` to `new-ci-signing-subkey.base64`, and publish
   with *rebuild*. Installations that took part in phase 1 now verify the
   new subkey and learn the revocation; the others need the manual step
   above.
5. Copy the new `kontofux.gpg` into the app repository for its bundles.

## If the primary key is lost

Lost means the offline copies or the passphrase are gone. Nothing breaks
at first: the signing subkey doesn't expire and keeps working. But the key
can no longer get a new subkey, so a leak of the subkey could not be
answered as above. Replace the whole key while the subkey still works:

1. Generate a new key with the script.
2. Phase 1: commit as `flatpak/kontofux.gpg` the old public key followed by
   the new one (`cat old.gpg new.gpg > kontofux.gpg`; the key CI signs with
   must come first), keep the old CI secret, publish with *rebuild*.
3. After the transition period, phase 2: revoke the old key with its
   revocation certificate (`gpg --import old.gpg`, remove the leading `:`
   in the certificate's `-----BEGIN` line, `gpg --import
   revocation-certificate.asc`, `gpg --export OLDFPR > old-revoked.gpg`),
   commit `new.gpg` followed by `old-revoked.gpg`, set the new CI secret,
   publish with *rebuild*.

If the revocation certificate is lost too, the old key can't be revoked:
installations keep trusting it. That is acceptable only while its subkey is
safe. If the primary key is lost **and** the CI secret is compromised,
existing users can only be moved by the manual step above; announce it on
the release page and in the app's repository.
