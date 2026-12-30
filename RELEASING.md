# Releasing

Nothing in this repository authorizes publishing. Releasing, tagging, and creating a GitHub Release need the maintainer's explicit authorization each time.

A release is a Git tag and a GitHub Release. Nothing in this repository authorizes publishing: releasing, tagging, and creating a GitHub Release need the maintainer's explicit authorization each time.

## Releasing This Package

This package releases itself with `spr`, and `spr.json` keeps `toolVersion` in `Sources/SwiftPackageRelease/ToolVersion.swift` in step with the tag.

1. Check that `master` is green, and that the [CHANGELOG](CHANGELOG.md) lists everything that changed under the version to release.
2. Run the `Release This Package` workflow on `master`, from the Actions tab or with `gh workflow run self-release.yml`. Give `version` only to override the heading.
3. Check that the tag points at the release commit, that the GitHub Release lists the entries, that `master` ends with the "Preparing next development iteration" commit, and that a package that depends on the tag resolves it.

The workflow builds `spr` from the commit it runs on, runs `scripts/validate-package`, and pushes straight to `master`, whose ruleset forbids force pushes and deletion but requires no pull request. Ordinary development still goes through pull requests.

To try a release without changing anything, run `swift run spr release --dry-run` from a clean checkout of `master` at the tip of `origin`.

## Workflow Setup

Create a `release` environment in the repository's settings, limited to the default branch and any maintenance branches that may release, with required reviewers if you want them. Changing it needs the maintainer's authorization.

No secrets are needed. The job uses `GITHUB_TOKEN` with `contents: write`, which the reusable workflow sets as `GH_TOKEN`. Do not add a personal access token for the Swift Package Index: [listing](docs/configuration.md#swift-package-index) is needed only once, with a prefilled link or `spr index`.

## Releasing Another Package

Call the reusable workflow from a manually dispatched workflow in the package. Add a [`spr.json`](docs/configuration.md) if other files carry the version.

```yaml
name: Release
on:
  workflow_dispatch:
    inputs:
      version:
        description: major, minor, patch, or an exact version. Empty uses the version in the changelog heading.
        default: ''
permissions:
  contents: write
  actions: read
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: ${{ inputs.version }}
      tool-ref: master
```

The reusable workflow declares no permissions, so grant only these on the calling job.

| Permission | Needed For |
| ---------- | ---------- |
| `contents: write` | Pushing and creating the GitHub Release. |
| `pull-requests: write` | [Releasing through a pull request](#releasing-through-a-pull-request). |
| `actions: read` | [Artifact downloads](docs/configuration.md#downloads). |
| `packages: write` | [Container images](#publishing-container-images) on `ghcr.io`. |
| `id-token: write`, `attestations: write` | [Attestations](#attesting-release-assets-and-images). |

Pin both the workflow and `tool-ref` to a release tag of this repository. The job releases the branch it was dispatched on, and `spr` allows only the default branch unless [`branches`](docs/configuration.md#maintenance-branches) lists it.

The workflow has one output, `pull-request`, the URL of the release pull request if there is one.

### Releasing Through a Pull Request

With [`branch-updates`](docs/configuration.md#releases-through-pull-requests) as `pull-request` in `spr.json`, the workflow pushes only the tag, and opens a pull request for the changelog.

1. Grant `pull-requests: write` on the calling job, beside the other permissions.
2. In **Settings > Actions > General**, turn on **Allow GitHub Actions to create and approve pull requests**. An organization can forbid it.
3. Run the workflow as usual, then review and merge the pull request `Release X.Y.Z`.

Your rules must still allow the workflow to create the tag and `release/` branches. When a rule requires status checks on `release/` branches, turn on **Do not require status checks on creation** in it.

**GitHub holds the CI of this pull request**, because the job's token opens it, until someone approves its runs.

If your organization does not let Actions create pull requests, use a [tag-only release](docs/configuration.md#tag-only-releases), which needs neither the permission nor the setting.

### Workflow Inputs

| Input | Default | Meaning |
| ----- | ------- | ------- |
| `version` | empty | `major`, `minor`, `patch`, a version, or a [channel](#prerelease-channels). The exact version of a channel's build releases that build. Empty uses the changelog heading, or the commits with the semantic workflow. A [tag-only release](docs/configuration.md#tag-only-releases) without the semantic workflow needs the exact version. |
| `commit` | empty | An [earlier commit](#release-an-earlier-commit) of the branch to release, from 0.4.0. Empty releases the head of the branch. |
| `root` | `.` | The directory that holds the package. |
| `dry-run` | `false` | [Rehearse](docs/commands.md#dry-run) the release. |
| `attestations` | empty | [Attest the assets and images](#attesting-release-assets-and-images), with `build-provenance`, `sbom`, or both. |
| `publish-containers` | empty | Publish the [images](#publishing-container-images) of a released version instead of releasing. |
| `git-user-name`, `git-user-email` | `github-actions[bot]` | Author of release commits and tags. The job's token still pushes, and commits are not signed. |
| `runs-on` | `macos-26` | The runner. |
| `container` | empty | [Container image](#running-in-a-container) for the job. |
| `system-setup-command` | empty | JSON argv run first, to set up a container. |
| `environment` | `release` | The [GitHub environment](#require-approval-for-a-release) of the job, from 0.4.0. Empty is `release` too. |
| `tool-repository`, `tool-ref` | this repository, `master` | What `spr` is built from. |

The secrets `container-username` and `container-token` are for other registries. Releases queue and never cancel each other, and the job times out after 60 minutes.

### Require Approval for a Release

The job runs in the `release` environment. Required reviewers on it hold every run, including [dry runs](docs/commands.md#dry-run) and [channel builds](#prerelease-channels). From 0.4.0, the `environment` input chooses another environment. In this workflow, every run waits except a dry run. The example leaves out `permissions`, so keep the ones that your workflow already grants.

```yaml
on:
  workflow_dispatch:
    inputs:
      dry-run:
        description: Rehearse the release without publishing it.
        type: boolean
        default: false

jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      tool-ref: master
      dry-run: ${{ inputs.dry-run }}
      environment: ${{ inputs.dry-run && 'release' || 'versioned-release' }}
```

**Create the environment before you name it.** GitHub creates a missing environment without any protection, and `spr` does not check it, so a release would run without approval. On the Free, Pro and Team plans, GitHub offers required reviewers only for public repositories.

1. In **Settings > Environments**, which needs admin access, create `versioned-release`.
2. Add the required reviewers, and turn on **Prevent self-review**.
3. Turn off **Allow administrators to bypass configured protection rules**.
4. Allow deployments from your release branches only, here and in `release`.
5. Leave `release` without required reviewers.

Check the settings, and check them again before a release if others can change them:

```sh
gh api repos/acme/widget/environments/versioned-release \
  --jq '{can_admins_bypass, deployment_branch_policy, protection_rules}'
```

`can_admins_bypass` must be `false`, and `protection_rules` must have a `required_reviewers` rule with your reviewers and `prevent_self_review` set to `true`.

The job waits before its first step, so nothing is built or checked before the approval. Do a dry run first.

While a release waits:

- Do not merge to its branch. The job checks out the branch after the approval, so it would release what you merged. A tag-only release or a channel build can name [the commit](#release-an-earlier-commit) instead.
- Other releases of the repository wait too, but not dry runs, or channel builds after CI.

GitHub compares accounts, not people. The approval also guards only this job. Someone with write access can still push a tag, or run an edited workflow that names another environment.

### Release an Earlier Commit

From 0.4.0, the `commit` input releases an earlier commit of the branch, such as the one of your last [dry run](docs/commands.md#dry-run), after the branch moved. This example leaves out `permissions`, so keep the ones that your workflow already grants.

```yaml
on:
  workflow_dispatch:
    inputs:
      version:
        description: Version or channel to release.
        type: string
        required: true
      commit:
        description: Full SHA of an earlier commit to release. Empty releases the newest.
        type: string
        default: ''

jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: ${{ inputs.version }}
      commit: ${{ inputs.commit }}
```

- Give the full 40-character SHA of a commit in the history of the branch that you dispatch. For any other value, the release stops before it runs code of your project, and `failure-command` does not run.
- The release needs [`branch-updates`](docs/configuration.md#tag-only-releases) set to `none`, or a [channel](#prerelease-channels) as its version. Any other release starts at the head of its branch, so `spr` refuses the commit.
- A version that is already released from another commit is refused. To finish a tag-only release, give the commit that it was made from, or no commit. If `branch-updates` had another value at that commit, give no commit.
- A channel build of a commit older than the latest stable release of the branch stops, unless the commit leads to a higher version. With `branch-updates` set to `none`, it stops even then. [Prerelease Channels](docs/commands.md#prerelease-channels) has the details.
- A commit older than the newest build gets the next build number. A commit that already has a build of the channel finishes that build.
- The workflow files come from the head of the branch. `spr.json` and the project come from the commit.
- Jobs that [build the release files](#releasing-files-built-by-other-jobs) must check out the same commit.
- Jobs and steps that you add before the release run before this check. Check there that the commit is in the history of the branch before you run its code. Do it at the root of the checkout, because in a subdirectory the files of the commit could pose as the repository.
- `GITHUB_SHA` is still the head of the branch, and so is the commit that [attestations](#attesting-release-assets-and-images) name. The tag is on the released commit, or on the release commit that `spr` adds on top of it.
- Only a manual dispatch of a branch takes `commit`. A build after CI already releases the tested commit.
- `publish-containers` takes no `commit`, because it publishes the images of a version that is already released.

### Using the Composite Action

The repository is also an action, for a job of your own, such as one that sets up tools or restores caches before the release. It builds `spr` from its own ref, so there is no `tool-ref`. The job needs Swift 6.0 or later, checks out the branch with all its history, and sets its own permissions, `environment`, and `concurrency`.

```yaml
jobs:
  release:
    runs-on: macos-26
    environment: release
    concurrency:
      group: release
      cancel-in-progress: false
    permissions:
      contents: write
      actions: read
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
      - uses: dblock/swift-package-release@master
        with:
          version: ${{ inputs.version }}
```

Its inputs are `version`, `commit`, `root`, `attestations`, `publish-containers`, `dry-run`, `git-user-name`, `git-user-email`, `container-username`, `container-token`, and `github-token`, which defaults to the job's token. After `workflow_run`, it runs only a channel build, by name or exact version, of a successful push to the repository, and your job must check out the tested commit on a branch of its name. To [release an earlier commit](#release-an-earlier-commit), give the same SHA to the checkout as `ref` and to the action as `commit`. Your workflow signs the attestations, so `gh attestation verify` needs no `--signer-repo`. Pin a release tag of this repository.

### Publishing Container Images

With the `container` [destination](docs/configuration.md#container-images), grant `packages: write`. The workflow gives `spr` the workflow token for `ghcr.io`. For another registry, set `"auth": "variables"`, `"username-variable": "SPR_CONTAINER_USERNAME"`, and `"token-variable": "SPR_CONTAINER_TOKEN"` in the entry, and pass the login as secrets.

```yaml
permissions:
  contents: write
  actions: read
  packages: write
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: ${{ inputs.version }}
      publish-containers: ${{ inputs.publish-containers }}
    secrets:
      container-username: ${{ secrets.REGISTRY_USERNAME }}
      container-token: ${{ secrets.REGISTRY_TOKEN }}
```

`publish-containers` is a released version, such as `1.3.0`, and runs [`spr containers`](docs/commands.md#containers). Declare it as an input of your dispatched workflow, with an empty default. The `validation` and `package-command` commands of the package can read the secrets, as they can read the workflow token. With the composite action, pass `container-username` and `container-token` as inputs.

### Running in a Container

To release in the same environment as your CI, set `runs-on` to a Linux runner and `container` to a Swift image, pinned by digest.

The [Swift images](https://hub.docker.com/_/swift) have Git and `unzip`, but not the GitHub CLI, which the GitHub Release needs, or `curl`, which `swift-package-index` needs. Install them with `system-setup-command`. It runs first, before checkout, as the image's user, without the token, the inputs, or the `ACTIONS_*` credentials, and cannot call a file from your package. See [Setup Commands](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#setup-commands).

```yaml
    with:
      version: ${{ inputs.version }}
      tool-ref: master
      runs-on: ubuntu-24.04
      container: swift:6.4@sha256:<digest>
      system-setup-command: '["sh", "-c", "apt-get update && apt-get install -y --no-install-recommends gh curl"]'
```

The image must use glibc, for GitHub's JavaScript actions. Steps run as the image's user, which is root in the Swift images, so `validation` commands run as root too.

### Attesting Release Assets and Images

With `attestations: build-provenance`, the reusable workflow attests the [release assets](docs/configuration.md#release-assets), their inventory, and the [container images](docs/configuration.md#container-images) with [build provenance](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations), after `spr` has checked them and before it tags or pushes anything. A failed attestation publishes nothing. It is off by default, so callers that do not grant the extra permissions keep working.

```yaml
permissions:
  contents: write
  actions: read
  id-token: write
  attestations: write
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: ${{ inputs.version }}
      tool-ref: master
      attestations: build-provenance
```

- The workflow passes `--attestations` to `spr`, runs `actions/attest`, and `spr` checks each file and image before it tags. See [Attestations](docs/commands.md#attestations).
- Only the attestation steps can request an OIDC token. `spr` and your commands never can.
- The workflow checks with `--signer-repo` set to `tool-repository`, so keep that the repository of the reusable workflow.
- It needs `assets` in `spr.json`. Swift Package Manager builds from the tag, so the source is not attested.
- Attestations need a public repository, or GitHub Enterprise Cloud for a private one.
- Provenance says which workflow run made a file, not how. For files [built by other jobs](#releasing-files-built-by-other-jobs), it names the release run, not the job that built them. It names the head of the branch as the commit, also when you [release an earlier one](#release-an-earlier-commit).
- An image is attested by the digest of its index, which the registry reports too. Prereleases and channel builds publish no image, so they attest none.
- With `publish-containers`, `attestations` signs nothing. It publishes only images that the release attested, and it checks the inventory of the release too, so leave it empty for a release made without attestations.
- Attestations are stored on GitHub, not in the registry.

Check an asset or an image with the GitHub CLI. For a private image, log in to its registry first, such as with `docker login`.

```sh
gh attestation verify <file> --repo <owner>/<name> --signer-repo dblock/swift-package-release
gh attestation verify oci://ghcr.io/<owner>/<image>:1.3.0 --repo <owner>/<name> --signer-repo dblock/swift-package-release
```

#### Attesting an SBOM

Set [`sbom` in `spr.json`](docs/configuration.md#sbom) to the path of the SBOM that your project builds, or to `{ "generate": "cyclonedx" }` for one that lists the Swift packages, and add the kind.

```yaml
attestations: build-provenance sbom
```

- `sbom` alone signs only the SBOM, without build provenance.
- One SBOM is signed for every file and image of the release, and the inventory. It should describe all of them, including the operating system packages of the images. `spr` cannot tell when they are missing from one that you build. A [generated SBOM](docs/configuration.md#generated-sbom) lists them, and can [include](docs/configuration.md#include-your-own-files) what it does not find. It needs Swift 6.4 or later, which the default `macos-26` runner does not have.
- Without `sbom` in `spr.json`, the release stops before it changes anything.
- With `publish-containers`, the inventory and each image need an attestation of every kind in `attestations`. `spr` uses the `sbom` of `spr.json` at the released tag, so you can rename or remove it later.

`gh attestation verify` checks build provenance by default, so name the type of the SBOM: `https://spdx.dev/Document/v2.3` for SPDX 2.3, or `https://cyclonedx.org/bom` for CycloneDX.

```sh
gh attestation verify <file> --repo <owner>/<name> --signer-repo dblock/swift-package-release --predicate-type https://spdx.dev/Document/v2.3
gh attestation verify oci://ghcr.io/<owner>/<image>:1.3.0 --repo <owner>/<name> --signer-repo dblock/swift-package-release --predicate-type https://spdx.dev/Document/v2.3
```

## Releasing Files Built by Other Jobs

To attach binaries built on several runners, build them in earlier jobs of the release workflow, upload each as an artifact, and list the artifacts in [`download`](docs/configuration.md#downloads).

```yaml
jobs:
  build:
    permissions:
      contents: read
    strategy:
      matrix:
        entry:
          - { os: macos-26, name: macos }
          - { os: ubuntu-latest, name: linux }
    runs-on: ${{ matrix.entry.os }}
    steps:
      - uses: actions/checkout@v7
      - run: scripts/build-binary .build/binary/tool-${{ matrix.entry.name }}
      - uses: actions/upload-artifact@v7
        with:
          name: binary-${{ matrix.entry.name }}
          path: .build/binary
          overwrite: true
  release:
    needs: build
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: ${{ inputs.version }}
      tool-ref: master
```

```json
{
  "artifact-check-command": ["scripts/check-binaries", "{artifact-directory}"],
  "assets": [".build/release-assets/**"],
  "download": [{ "artifact": "binary-*", "into": ".build/release-assets" }]
}
```

- The release job is part of the same run, so it sees the earlier artifacts. It uploads none of its own.
- Every artifact is extracted into the same `into`, and assets need distinct names, so name the files after the platform.
- Upload with `overwrite: true`, so that re-running all jobs keeps one artifact per name instead of failing on two.
- Artifacts are ZIP files and drop executable bits. Restore them in a `package-command`, or archive the binaries with `tar` before uploading them.
- The earlier jobs build the dispatched commit, or must check out the [`commit` input](#release-an-earlier-commit), before `spr`'s release commit, so their files must not depend on what `spr` edits, such as the changelog. `spr` checks and attaches the files, but cannot prove which source an earlier job built them from.

## Releasing a Patch From a Maintenance Branch

To patch an older version, such as 1.2 after 2.0 is out, release from a maintenance branch.

1. Create the branch from the last tag of that version, as in `git switch -c 1-2-stable 1.2.3`.
2. On that branch, add its name to `branches` in `spr.json`, as in `{ "branches": ["master", "1-2-stable"] }`. See [Configuration](docs/configuration.md#maintenance-branches).
3. Make the fixes on that branch, with their changelog entries under a heading such as `## 1.2.4 (Next)`, and push.
4. Allow the branch in the `release` environment, next to the default branch, and in [any other](#require-approval-for-a-release) that you release in.
5. Dispatch the workflow on that branch, as in `gh workflow run release.yml --ref 1-2-stable`.

See [Maintenance Branches](docs/configuration.md#maintenance-branches) for what differs.

## Prerelease Channels

To publish each green commit on the default branch as a prerelease, such as `1.3.0-next.14`, set `"channels": { "next": {} }` in `spr.json`, and add this workflow. See [Prerelease Channels](docs/commands.md#prerelease-channels) for versions and notes, and [Using Prerelease Builds](docs/commands.md#using-prerelease-builds) for consumers.

```yaml
name: Prerelease
on:
  workflow_run:
    workflows: [Test]
    types: [completed]
    branches: [master]
concurrency:
  group: prerelease-next
  cancel-in-progress: false
jobs:
  prerelease:
    if: ${{ github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'push' }}
    permissions:
      contents: write
      actions: read
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      version: next
      tool-ref: master
```

- `workflows` names your CI workflow. Keep the `branches` filter, or a push elsewhere starts a build that fails. GitHub runs a `workflow_run` workflow only from the default branch, with that branch's file.
- A build runs only for a successful run of a push to the same repository, on the commit that CI tested. `version` must name a channel or be the exact version of its build, such as `1.3.0-next.14`, so CI never makes a release. An earlier job can choose that version. With `branch-updates` set to `none`, a version chosen earlier is accepted even when a newer stable release exists, so the job that chooses it should choose a current one. You can also dispatch the workflow with `version: next` to build the tip of the branch.
- Keep the concurrency group. GitHub keeps one waiting run per group, so a newer waiting build replaces an older one, and that commit gets no build. Builds after CI of all channels also share one queue, so with several channels, run their jobs one after another with `needs`. A release and a build can run at once. If two builds race, the second fails to push its tag.
- Grant [the permissions above](#releasing-another-package). With `keep`, `contents: write` also deletes old builds.
- Nothing is pushed to a branch, so a build does not trigger CI. To retry, rerun the workflow.

## Recovery

Read the last line `spr` printed, fix the cause, and run it again. [Safe Rerun](docs/commands.md#safe-rerun) says which release it finishes.

- **No tag on the remote.** Nothing was published, so run the release again. A killed process can leave a local tag and release commit: delete the tag and reset to the branch on the remote, such as `origin/master`.
- **Tag pushed, release not finished.** Run `spr release`, or the workflow with the same inputs.
- **Commits landed after the failed release.** Run `spr release <version>` with the tag's version, or the workflow with it as `version`. This also finishes a [tag-only release](docs/configuration.md#tag-only-releases). If its first run gave a [`commit`](#release-an-earlier-commit), give the same one, or none.
- **An asset differs.** A package command that does not give the same bytes each time cannot complete a release with some assets attached. Compare `gh release view <tag> --json assets` to the inventory in the directory named after "The retained assets are in". In CI that directory is gone with the job, so run the command on a machine to get it. Upload only missing files with `gh release upload <tag> <file>...`, without `--clobber`, and the inventory last. Never replace an asset that differs, since someone may have downloaded it.
- **Released, but container publication failed.** Read the registry tags it names, fix the cause, and run `spr containers <version>`, or the workflow with `publish-containers`. This also works if the release stopped after all assets were attached but before the images.
- **Released, but its pull request cannot be opened.** Change the [permission or setting](#releasing-through-a-pull-request) that the error names, then run the release again with the same version. A `release/<tag>` branch with exactly the commits of the release is reused. `spr` stops if it has anything else, so look at the branch, delete it, and run again.
- **The last release has an open pull request.** Merge it, then release again.
- **Channel build stopped after its tag.** Rerun the workflow, or `spr release <channel>` on the same commit.
