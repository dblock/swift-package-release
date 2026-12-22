# Releasing

Nothing in this repository authorizes publishing. Releasing, tagging, and creating a GitHub Release need the maintainer's explicit authorization each time.

## Where a Release Goes

A release of a Swift package is a Git tag and a GitHub Release. Swift Package Manager resolves versions from tags, and there is no registry to upload to. The [Swift Package Index](https://swiftpackageindex.com) is a discovery site, not a registry. It lists a repository once and then finds new tags by itself, so only the first publication needs an extra step.

## First Publication

Do this once for 0.1.0, in order. Every step that publishes needs the maintainer's explicit authorization.

1. Check the requirements of the index: the repository is public, `Package.swift` is in its root, at least one product can be used from other packages, and the package builds with the latest toolchain. `spr.json` lists `swift-package-index` in `destinations`, and the changelog heading names the version, as in `## 0.1.0 (Next)`.
2. Merge the pull requests that make up the release, and check that `master` is green.
3. Create the `release` environment, limited to the default branch. See Workflow Setup.
4. Run the `Release This Package` workflow on `master`, from the Actions tab or with `gh workflow run self-release.yml`. It makes the release commit, the `0.1.0` tag, and the GitHub Release, and ends with the index step.
5. List the package on the index, which needs the tag from step 4. The workflow's `GITHUB_TOKEN` cannot open an issue on another project's repository, so its log warns and prints a link that opens the index's form with this package filled in. Open it and submit, or run `spr index` once on a machine where `gh` is signed in.
6. The index's automated check replies on the issue, validates the package, and opens a pull request that adds it to the package list. Check that the reply arrives. A failed check says what to fix.
7. After the pull request is merged, the index builds the package. Check that `https://swiftpackageindex.com/dblock/swift-package-release` loads, which can take a few hours, and that a new package can depend on the tag.

```swift
.package(url: "https://github.com/dblock/swift-package-release.git", from: "0.1.0")
```

Optionally, add the index's compatibility badges to the README once the page exists, and a `.spi.yml` to have it build the documentation.

## Publishing With Trusted Publishing

Trusted publishing lets a registry accept a release from a workflow's short-lived OIDC token, so no long-lived secret exists. It is how the Ruby and npm release tools publish to RubyGems and npm. Swift Package Manager has no such registry, and the Swift Package Index accepts requests to list a package but no uploads, so there is nothing to set up.

The automated release is already free of stored credentials.

- The tag, the commits, and the GitHub Release use the workflow's `GITHUB_TOKEN` with `contents: write`, which GitHub creates for each run.
- The index finds later releases from their tags, so releases after the first need no request and no token.
- Only the first listing needs a credential that the workflow does not have, and `spr` replaces it with a prefilled link or a one-time `spr index`, instead of a stored personal access token.

If a public Swift package registry that accepts workflow identity appears, publishing to it would be one more step after the tag, and this document would describe its trusted publisher setup. Do not add a personal access token to the `release` environment for the index.

## Releasing This Package

This package releases itself with `spr`. The version lives in the git tag, in `toolVersion` in `Sources/SwiftPackageRelease/ToolVersion.swift`, and in the `## <version> (Next)` heading of the [CHANGELOG](CHANGELOG.md), and `spr.json` keeps them in step.

1. Check that `master` is green and the changelog lists everything that changed, with the version that should be released in the heading.
2. Run the `Release This Package` workflow from the Actions tab on `master`, or `gh workflow run self-release.yml`. Give `bump` as `major`, `minor`, `patch`, or an exact version only to override the heading.
3. The workflow builds `spr` from the commit it runs on, then follows the sequence in [DESIGN](DESIGN.md): it dates the changelog, runs `scripts/validate-package`, commits "Release X.Y.Z", tags it, pushes the branch and the tag together, creates the GitHub Release, starts the next patch version, and checks the package on the Swift Package Index.
4. Check that the tag exists on GitHub and points at the release commit, that the GitHub Release lists the changelog entries, that `master` ends with the "Preparing next development iteration" commit, and that a package that depends on the tag resolves it.

The workflow pushes straight to `master`. The branch ruleset forbids force pushes and deletion, and has no pull request requirement for this reason, so every writer can push directly. Ordinary development still goes through pull requests.

To try a release without changing anything, run `swift run spr release --dry-run` from a clean checkout of `master` at the tip of `origin`.

## Workflow Setup

The `release` job runs in the `release` environment. Limit that environment to the default branch in the repository's settings, and to the maintenance branches that may release, without required reviewers unless wanted. `spr` needs no secrets, since Swift Package Manager has no registry, and the job uses the workflow's `GITHUB_TOKEN` with `contents: write`. The reusable workflow sets it as `GH_TOKEN` for the whole job, so it reaches the release step in every configuration, from the first checks on, which is when [GitHub Release Notes](docs/changelog.md#github-release-notes) are generated. Setting up the environment is a repository setting that needs the maintainer's authorization.

## Releasing Another Package

Call the reusable workflow from a manually dispatched workflow in the package, and add a `spr.json` if other files carry the version, as README describes.

```yaml
name: Release
on:
  workflow_dispatch:
    inputs:
      bump:
        description: major, minor, patch, or an exact version. Empty uses the version in the changelog heading.
        default: ''
permissions:
  contents: write
  actions: read
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      bump: ${{ inputs.bump }}
      spr-ref: master
```

The reusable workflow has no permissions block of its own, so the release job has exactly what the caller grants, and grant nothing else. Grant `contents: write`, to push and create the GitHub Release, and `actions: read`, for [artifact downloads](docs/configuration.md#downloads). With [container images](#publishing-container-images), grant `packages: write` too. With [attestations](#attesting-release-assets), grant `id-token: write` and `attestations: write` too. Pin both the workflow and `spr-ref` to a release tag of this repository once one exists. The job checks out the branch it was dispatched on, and `spr` refuses to release from a branch other than the default branch unless `branches` in `spr.json` lists it.

The release commits and tags are authored by `github-actions[bot]`. Set the `git-user-name` and `git-user-email` inputs to use another identity, such as a team's. They do not change who pushes, which is the token of the job, and the commits are not signed.

### Using the Composite Action

The repository is also an action, for a job of your own, such as one that sets up tools or restores caches before the release. It builds `spr` from its own ref, so there is no `spr-ref`. The job needs Swift 6.0 or later, checks out the branch with all its history, and sets its own permissions, `environment`, and `concurrency`.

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
          bump: ${{ inputs.bump }}
```

Its inputs are those of the reusable workflow that do not describe the job: `bump`, `directory`, `attestations`, `publish-containers`, `dry-run`, `git-user-name`, `git-user-email`, `container-username`, and `container-token`, plus `github-token`, the token of the job by default. After `workflow_run`, only a channel build of the successful run of a push to the repository runs, and the job must check out the tested commit on a branch of its name. Attestations are signed by your workflow, so `gh attestation verify` needs no `--signer-repo`. Pin a release tag of this repository once one exists.

### Publishing Container Images

With the `container` [destination](docs/configuration.md#container-images), grant `packages: write`. The workflow gives `spr` the workflow token for `ghcr.io`. For another registry, set `"auth": "variables"`, `"usernameVariable": "SPR_CONTAINER_USERNAME"`, and `"tokenVariable": "SPR_CONTAINER_TOKEN"` in the entry, and pass the login as secrets.

```yaml
permissions:
  contents: write
  actions: read
  packages: write
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      bump: ${{ inputs.bump }}
      publish-containers: ${{ inputs.publish-containers }}
    secrets:
      container-username: ${{ secrets.REGISTRY_USERNAME }}
      container-token: ${{ secrets.REGISTRY_TOKEN }}
```

`publish-containers` is a released version, such as `1.3.0`. It runs `spr containers` instead of a release. Declare it as an input of the dispatched workflow, with an empty default. The secrets reach the step that releases, so the `validate` and `packageCommand` commands of the package can read them, as they can read the workflow token. In a workflow of your own, set the variables in the `env` of the job.

### Running in a Container

The release job runs on `macos-26` by default. To release on the same environment as the package's CI, set `runs-on` to another GitHub-hosted runner label, and `container` to a Swift image, which needs a Linux runner. Pin the image by digest. An empty `container`, the default, runs the job on the runner itself.

The [Swift images](https://hub.docker.com/_/swift) have Git and `unzip`, but not the GitHub CLI, which `spr` uses for the GitHub Release, or `curl`, which the `swift-package-index` destination uses. Install them with `system-setup-command`, JSON argv that runs first in the job, before anything is checked out, as the image's user. It gets no token, no action inputs, and no `ACTIONS_*` runner credentials, and it cannot call a file from the package, which is not checked out yet.

```yaml
    with:
      bump: ${{ inputs.bump }}
      spr-ref: master
      runs-on: ubuntu-24.04
      container: swift:6.4@sha256:<digest>
      system-setup-command: '["sh", "-c", "apt-get update && apt-get install -y --no-install-recommends gh curl"]'
```

The image must use glibc, because GitHub runs JavaScript actions, such as checkout and the system setup step, with its own Node.js inside the container. When an image defines no `PATH`, the job keeps the search path the container starts with. The workspace belongs to the runner's user, so the job marks it as a Git `safe.directory` for the image's user. Steps run as the image's user, which is root in the Swift images, so `validate` commands run as root too.

### Attesting Release Assets

With `attestations: build-provenance`, the reusable workflow attests the [release assets](docs/configuration.md#release-assets) and their inventory with [build provenance](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations), after `spr` has checked them and before it tags and pushes. A failed attestation publishes nothing. It is off by default, so callers that do not grant the extra permissions keep working.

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
      bump: ${{ inputs.bump }}
      spr-ref: master
      attestations: build-provenance
```

- GitHub creates attestations only from a workflow step, with an OIDC token. The workflow runs `spr release --attestations build-provenance` in the background, `actions/attest-build-provenance` attests the files that `spr` lists, and `spr` checks each one with `gh attestation verify` before the tag. See [Commands](docs/commands.md#release).
- `spr` and the project's commands run without the OIDC request variables, with or without `attestations`, so only the attestation step can request a token.
- The reusable workflow signs the attestations, so `spr` checks them with `--signer-repo` set to `spr-repository`. Keep `spr-repository` the repository of the reusable workflow, as it is by default.
- The release needs `assets` in `spr.json`. Swift Package Manager resolves a release from its Git tag, and has no package archive, so the source of a release is covered by the tag and the release commit, not by an attestation.
- Attestations need a public repository, or GitHub Enterprise Cloud for a private one.
- Check an asset with `gh attestation verify <file> --repo <owner>/<name> --signer-repo dblock/swift-package-release`.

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
      bump: ${{ inputs.bump }}
      spr-ref: master
```

```json
{
  "artifactCheckCommand": ["scripts/check-binaries", "{artifact-directory}"],
  "assets": [".build/release-assets/**"],
  "download": [{ "artifact": "binary-*", "into": ".build/release-assets" }]
}
```

- The release job of the reusable workflow is part of the same run, so it sees the artifacts of the earlier jobs.
- Every artifact is extracted into the same `into`, and assets need distinct names, so name the files after the platform.
- Upload with `overwrite: true`, so that re-running all jobs keeps one artifact per name instead of failing on two.
- Artifacts are ZIP files and drop executable bits. Restore them in a `packageCommand`, or archive the binaries with `tar` before uploading them.
- The earlier jobs build the dispatched commit, before `spr`'s release commit, so their files must not depend on what `spr` edits, such as the changelog. `spr` checks and attaches the files, but cannot prove which source an earlier job built them from.
- The reusable workflow uploads no artifacts of its own, so no artifact name is reserved.

## Releasing a Patch From a Maintenance Branch

To patch an older version, such as 1.2 after 2.0 is out, release from a maintenance branch.

1. Create the branch from the last tag of that version, as in `git switch -c 1-2-stable 1.2.3`.
2. On that branch, add its name to `branches` in `spr.json`, as in `{ "branches": ["master", "1-2-stable"] }`. See [Configuration](docs/configuration.md#maintenance-branches).
3. Make the fixes on that branch, with their changelog entries under a heading such as `## 1.2.4 (Next)`, and push.
4. Allow the branch in the `release` environment, next to the default branch.
5. Dispatch the workflow on that branch, as in `gh workflow run release.yml --ref 1-2-stable`.

The release commit, the tag, and the next version go to the maintenance branch, and the default branch is not touched. The GitHub Release is not marked as the latest.

## Prerelease Channels

To publish a build of each green commit on the default branch as a GitHub prerelease, such as `1.3.0-next.14`, declare the channel with `"channels": { "next": {} }` in `spr.json`, and call the reusable workflow with `bump: next` from a workflow that runs when CI completes. [Commands](docs/commands.md#prerelease-channels) describes the versions, the tags, and the notes. [Using Prerelease Builds](docs/commands.md#using-prerelease-builds) shows how packages depend on a build and find the newest one.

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
      bump: next
      spr-ref: master
```

- `workflows` names the CI workflow, and `branches` the default branch. Keep the `branches` filter. Without it, a push to any other branch or a tag would start a build that `spr` refuses, and the job would fail. GitHub runs a `workflow_run` workflow only from the default branch, with that branch's file.
- The reusable workflow runs a build only for a successful `workflow_run` of a push to the same repository. It checks out the commit that CI tested, `head_sha`, on its branch, so a commit pushed meanwhile gets its own build after its own CI run. After CI, `bump` must name a channel, so a CI run never makes a release. The release job also runs when the workflow is dispatched, so a dispatch with `bump: next` builds the tip of the branch.
- The concurrency group runs one build at a time. The reusable workflow also puts builds after CI in a group per channel, apart from releases, so a queued build never replaces a queued release. A dispatched build shares the release group instead. GitHub keeps one waiting run per group, so a newer waiting build replaces an older one, and that commit gets no build. A release and a build can run at the same time. If two builds still race, the second fails to push its tag, and the next green commit builds again.
- Grant on the job `contents: write`, to push the tag and create the GitHub Release. With `keep`, it also deletes old builds and their tags. Grant `actions: read` for [artifact downloads](docs/configuration.md#downloads). With `attestations`, grant `id-token: write` and `attestations: write` too. The job runs in the `release` environment, and a `workflow_run` runs on the default branch, which the environment allows.
- Nothing is pushed to a branch, so a build does not trigger CI again. To rerun a build that stopped, rerun the workflow. It finishes the build that already has a tag for the commit.

## Recovery

`spr` never moves a tag, and deletes tags only for a channel's `keep`. When a release stops, read the last line it printed, fix the cause, and run it again.

- **No tag on the remote.** Nothing was published, so run the release again. When the push sends nothing, `spr` undoes its tag and release commit. A process that was killed in between can leave them in a local checkout, so delete the tag and reset to the release branch on the remote first, such as `origin/master`.
- **Tag pushed, release not finished.** Run `spr release` again, or the workflow with the same inputs. It builds nothing new for what already exists. It creates the GitHub Release if it is missing, with the notes kept in the tag. It rebuilds the assets from the tagged commit and attaches the missing ones, never replacing one that differs. It starts the next version. The [Safe Rerun](docs/commands.md#safe-rerun) rules say which release it picks up.
- **Commits landed after the failed release.** Run `spr release <version>` with the version of the tag, or the workflow with it as `bump`. When nothing has moved on from the release, the next version is started on top of the later commits.
- **An asset differs.** A package command that does not give the same bytes each time cannot complete a release with some assets attached. Compare `gh release view <tag> --json assets` to the inventory in the directory that the output names after "The retained assets are in". In CI that directory is gone with the job, so run the command on a machine to get it. Upload only missing files with `gh release upload <tag> <file>...`, without `--clobber`, and the inventory last. Never replace an asset that differs, since someone may have downloaded it.
- **Released, container publication failed.** The release is complete and published. Read the tags of the registries it names, fix the cause, and run `spr containers <version>`, or the workflow with `publish-containers`. It uploads only what a registry lacks, and never replaces a version tag. If the release stopped between the GitHub Release and the images, the same command publishes them once every asset is attached.
- **Build of a prerelease channel stopped after its tag.** Rerun the workflow, or `spr release <channel>` on the same commit. It finds the tag, reuses its notes, creates the GitHub Release if it is missing, and attaches the missing assets, rebuilt from the tagged commit, never replacing one that differs.
