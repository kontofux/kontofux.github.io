# One-time setup

The settings the repository needs on GitHub, in this order. Names in
`code` must be entered exactly so: the workflows refer to them.

## 1. Signing key

Generate the key and keep its parts as described in
[signing-key.md](signing-key.md). Commit the public key as
`flatpak/kontofux.gpg` (through a pull request once the ruleset below is
active) and give the app repository a byte-identical copy for its bundles
(release contract in the [README](../README.md#the-release-contract)).

## 2. Repository settings

Settings → General:

- Features: Issues on; Wikis, Projects and Discussions off.
- Pull Requests: allow **squash merging** only (merge commits and rebase
  merging off); "Always suggest updating pull request branches" on;
  "Automatically delete head branches" on.

Settings → Code security:

- **Private vulnerability reporting**: enable (SECURITY.md points to it).
- Dependabot alerts and Dependabot security updates: enable.
- Secret scanning and push protection: enable.

Settings → Actions → General:

- Actions permissions: "Allow kontofux, and select non-kontofux, actions
  and reusable workflows", with "Allow actions created by GitHub" and the
  pattern `fsfe/reuse-action@*`; "Require actions to be pinned to a
  full-length commit SHA" on.
- Fork pull request workflows: require approval for all external
  contributors.
- Workflow permissions: "Read repository contents and packages
  permissions"; "Allow GitHub Actions to create and approve pull requests"
  off.

## 3. GitHub Pages

Settings → Pages → Build and deployment → Source: **GitHub Actions**. No
custom domain (yet); HTTPS is enforced for `*.github.io`.

This creates the environment `github-pages`. Settings → Environments →
`github-pages` → Deployment branches and tags: **Selected branches and
tags**, with the single rule `main` (branch). No reviewers: the approval
happens in `flatpak-signing`, before anything is signed.

## 4. Environment `flatpak-signing`

Settings → Environments → New environment `flatpak-signing`:

- **Required reviewers**: `NHoff95`. "Prevent self-review" off (the
  maintainer starts the workflow and approves it).
- "Allow administrators to bypass configured protection rules": off.
- **Deployment branches and tags**: Selected branches and tags, the single
  rule `main` (branch). Runs from any other branch or a tag can't reach the
  secret.
- **Environment secret** `FLATPAK_SIGNING_KEY`: the content of
  `ci-signing-subkey.base64` ([signing-key.md](signing-key.md#setting-the-ci-secret)).

Don't define the secret as a repository or organisation secret: only the
environment, with its reviewer and branch rule, may hold it.

## 5. Branch ruleset for `main`

Settings → Rules → Rulesets → New branch ruleset, like the other Kontofux
repositories:

- Name `main`, Enforcement status **Active**, no bypass list.
- Target branches: include the default branch.
- Rules:
  - Restrict deletions; Block force pushes.
  - **Require signed commits.**
  - **Require a pull request before merging**, allowed merge methods:
    **Squash** only.
  - **Require status checks to pass**: add `CI OK` (source GitHub Actions);
    "Require branches to be up to date before merging" on.

## 6. First publish

After the first release of kontofux/kontofux that follows the release
contract is published: Actions → **Publish** → Run workflow (branch `main`),
then approve the `build` job when it waits for `flatpak-signing`. The
`verify` job's success means the site works; then try it once by hand:
open <https://kontofux.github.io/flatpak/> and install Kontofux from it on
a test system.
