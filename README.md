# kontofux.github.io

This repository publishes the signed Flatpak repository of
[Kontofux](https://github.com/kontofux/kontofux) at
**<https://kontofux.github.io/flatpak/>**, built from the app's GitHub
releases. Kontofux is not on Flathub: it is distributed through this
repository and as a `.flatpak` file on each release. Only its runtime
(GNOME) comes from Flathub.

Nothing built here is committed to Git: every publish builds the
repository from the release files and deploys it with GitHub Pages.

## Installing Kontofux

See the [install page](https://kontofux.github.io/flatpak/). In short:
open [`io.github.kontofux.Kontofux.flatpakref`](https://kontofux.github.io/flatpak/io.github.kontofux.Kontofux.flatpakref)
with GNOME Software, or

```sh
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --user --if-not-exists kontofux https://kontofux.github.io/flatpak/kontofux.flatpakrepo
flatpak install --user kontofux io.github.kontofux.Kontofux
```

Updates come through GNOME Software or `flatpak update`, also for an app
installed from a release's `.flatpak` file.

## Publishing

1. A tag `vX.Y.Z` in kontofux/kontofux makes a draft release
   (`.github/workflows/release.yml` there); the maintainer reviews and
   publishes it.
2. The maintainer starts the **Publish** workflow here (Actions → Publish →
   Run workflow) and approves its `build` job (environment
   `flatpak-signing`).

The workflow ([`publish.yml`](.github/workflows/publish.yml)) runs four jobs,
each with only the permissions it needs; a second publish waits for the
first:

- **fetch** (no secrets): picks the newest three published releases (not
  drafts or prereleases, tags `vX.Y.Z`, ordered by version) from the public
  API, downloads their bundles and `SHA256SUMS`, checks the checksums and
  verifies each bundle's build-provenance attestation with
  `gh attestation verify`: signed for exactly the tag's run of
  kontofux/kontofux's `release.yml`, on a GitHub-hosted runner. Any failure
  stops the publish. If the site already serves these releases, it stops
  here, unless the input *rebuild* is set (for a change to this repository
  or a new signing key).
- **build** (environment `flatpak-signing`): checks each bundle against
  the contract below, builds the repository from scratch
  ([`tools/build-repo.sh`](tools/build-repo.sh)) and signs it with the
  signing subkey from the environment's secret, in a temporary GnuPG home
  that is deleted at the end of the job. Then it writes the site
  ([`tools/build-site.sh`](tools/build-site.sh)) and uploads it as the Pages
  artifact.
- **deploy** (environment `github-pages`): `actions/deploy-pages` switches
  the site atomically.
- **verify**: checks the live site in a fresh container, with only the
  committed public key as trust anchor
  ([`tools/verify-site.sh`](tools/verify-site.sh)): the key in the
  `.flatpakrepo` and `.flatpakref`, the summary's signature, `stable` at the
  newest release's commit, the complete download and signature of that
  commit, the older commits and the deltas from them (updating from the
  previous release through its delta), and what Flatpak and its appstream
  data report. It doesn't install the app: that would download the GNOME
  runtime and test Flathub and the runner more than this site.

### What the repository holds

- The ref `app/io.github.kontofux.Kontofux/x86_64/stable` at the newest
  release's commit; the default branch is `stable`. No collection ID.
- The bundles' own commits, unchanged and signed: an app installed from a
  release's `.flatpak` file is exactly the repository's version, and
  publishing again gives the same commits, so users never see an update
  that isn't one.
- The two previous releases' commits, with static deltas from them (and
  from empty) to the newest, so an update downloads only what changed. As
  the releases are built separately, their commits have no common history:
  `flatpak remote-info --log` shows only the newest. The install page lists
  the commits; `flatpak update --commit=COMMIT io.github.kontofux.Kontofux`
  goes back to one.
- Appstream data for GNOME Software, a title, and the public key in the
  summary (`xa.gpg-keys`), which is how a new key reaches existing users
  (see [the signing key](docs/signing-key.md)).

Pages caches files for up to 10 minutes. A client that fetched the old
summary just before a deploy may fail once to find a delta that is gone and
succeed on its next try.

## The release contract

What kontofux/kontofux's `.github/workflows/release.yml` must produce for a
release to be published here. The publishing workflow checks every point
and refuses a release that misses one.

1. **Tag and release**: tag `vX.Y.Z` (three numbers without leading zeros,
   no suffix); the GitHub release for it published (not draft, not
   prerelease).
2. **Build**: the app's ref is `app/io.github.kontofux.Kontofux/x86_64/stable`,
   i.e. `flatpak-builder` runs with `--default-branch=stable` (the manifest
   names no branch). The repository it exports to has no collection ID and
   is not signed (signing happens only here).
3. **Bundle**: release asset `io.github.kontofux.Kontofux-X.Y.Z-x86_64.flatpak`,
   made with

   ```sh
   flatpak build-bundle \
     --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
     --repo-url=https://kontofux.github.io/flatpak/repo/ \
     --gpg-keys=PATH/TO/kontofux.gpg \
     REPO io.github.kontofux.Kontofux-X.Y.Z-x86_64.flatpak io.github.kontofux.Kontofux stable
   ```

   - `--repo-url` is the address of the OSTree repository itself (the
     directory holding `config`, `summary` and `objects/`), **not** a
     `.flatpakrepo` file; only `--runtime-repo` takes a `.flatpakrepo` file.
     In every flatpak version so far (checked: 1.16 and the current
     development branch's source), `build-bundle` stores `--repo-url` as the
     bundle's `origin`, and installing the bundle adds a remote
     (`kontofux-origin`) with exactly that URL, from which the app then
     updates.
   - `--gpg-keys` is mandatory: a byte-identical copy of this repository's
     [`flatpak/kontofux.gpg`](flatpak/kontofux.gpg), committed in the app
     repository. Without it Flatpak adds that remote with signature checks
     **switched off**.
   - The bundle itself is unsigned; its integrity comes from the checksum
     and the attestation.
4. **Version**: the newest `<release version="X.Y.Z">` in the bundle's
   `share/metainfo/io.github.kontofux.Kontofux.metainfo.xml` is the tag's
   version.
5. **Checksums**: release asset `SHA256SUMS` in `sha256sum` format with a
   line for the bundle (more files may be listed).
6. **Attestation**: a build-provenance attestation of the bundle, made in a
   job of `.github/workflows/release.yml` itself (not in a workflow it
   calls) that runs for the tag push on a GitHub-hosted runner, e.g.

   ```yaml
   permissions:
     id-token: write          # Sigstore certificate
     attestations: write      # store the attestation
     artifact-metadata: write # artifact metadata of the attestation
   steps:
     - uses: actions/attest@<full commit SHA> # v4.x
       with:
         subject-path: assets/io.github.kontofux.Kontofux-${{ env.VERSION }}-x86_64.flatpak
   ```

   It is verified with

   ```sh
   gh attestation verify io.github.kontofux.Kontofux-X.Y.Z-x86_64.flatpak \
     --repo kontofux/kontofux \
     --cert-identity https://github.com/kontofux/kontofux/.github/workflows/release.yml@refs/tags/vX.Y.Z \
     --source-ref refs/tags/vX.Y.Z --deny-self-hosted-runners
   ```

## GitHub limits

GitHub's documented limits ([Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits),
[Pages artifact](https://github.com/actions/upload-pages-artifact),
[Actions](https://docs.github.com/en/actions/reference/limits),
[artifacts](https://github.com/actions/upload-artifact)), as of December 2026:

- A published site may be at most **1 GB**; `build-site.sh` refuses a
  larger one and warns above 800 MB.
- Soft bandwidth limit **100 GB per month**; rate limits may answer with
  HTTP 429.
- A deployment times out after **10 minutes**; the build limit of 10 per
  hour doesn't apply to Actions-deployed sites.
- The Pages artifact is one tar file, officially at most 1 GB, without
  symbolic or hard links (an OSTree archive repository has none).
- Artifact storage of the organisation's Free plan: 500 MB in total (the
  documentation doesn't exempt public repositories). Both artifacts of a run
  (the three bundles, the site) are kept for one day.
- A job may run for 6 hours.

Three versions mean three copies of the app's files (where they differ)
plus three deltas: for an app of tens of megabytes some hundred megabytes in
all, well within 1 GB. The bandwidth is the limit to watch: 100 GB is about
2,000 full installations or many more delta updates a month. Should
Kontofux outgrow it, `KEEP_RELEASES` in [`tools/common.sh`](tools/common.sh)
can drop to 2, or the repository can move to other hosting.

## Moving to another address

Every installation knows the repository's URL: the `.flatpakrepo`,
`.flatpakref` and bundles all embed `https://kontofux.github.io/flatpak/repo/`.
With a custom domain for this Pages site, GitHub redirects the old
addresses to it, so existing installations keep working. To move existing
remotes to a new URL for good, `flatpak build-update-repo --redirect-url`
publishes the new address in the summary; Flatpak takes it over on the next
update. Change `SITE_URL` in [`tools/common.sh`](tools/common.sh) and the
release contract together.

## Repository layout

- [`.github/workflows/publish.yml`](.github/workflows/publish.yml): publishing,
  [`ci.yml`](.github/workflows/ci.yml): checks for pull requests and `main`.
- [`tools/`](tools): the scripts the workflows run, and
  [`generate-signing-key.sh`](tools/generate-signing-key.sh), which the
  maintainer runs once.
- [`site/`](site): the pages' templates.
- [`flatpak/kontofux.gpg`](flatpak/kontofux.gpg): the repository's public
  key, the trust anchor of every check.
- [`tests/`](tests): `tests/run.sh` runs them (needs the packages
  [`tools/install-packages.sh`](tools/install-packages.sh) installs: GnuPG,
  Flatpak, OSTree, jq and PyGObject; no network, no Flatpak installation).
  CI runs them in the container image of the Publish jobs, with the same
  packages.
- [`docs/setup.md`](docs/setup.md): one-time GitHub settings;
  [`docs/signing-key.md`](docs/signing-key.md): the signing key.

## Checks

CI runs `actionlint`, `zizmor`, `shellcheck`, `reuse lint` and the tests;
the status check `CI OK` is required on `main`. The scripts are licensed
under GPL-3.0-or-later, the site's text under CC0-1.0 (see
[`REUSE.toml`](REUSE.toml)). Security problems: see
[`SECURITY.md`](SECURITY.md).
