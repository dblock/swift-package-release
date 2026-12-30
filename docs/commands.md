# Commands

## Release

```sh
spr release                 # the version in the changelog heading
spr release minor           # bump the latest final release
spr release 1.3.0-rc.1      # exactly this version
spr release next            # the next build of a prerelease channel
spr release --dry-run       # rehearse, and publish nothing
```

`spr release [major|minor|patch|X.Y.Z|CHANNEL] [--dry-run] [--date YYYY/MM/DD] [--commit SHA] [--root PATH] [--attestations KINDS --attestation-directory PATH [--attestation-signer OWNER/NAME]]`

| Option | Meaning |
| ------ | ------- |
| `--dry-run` | [Rehearse](#dry-run) the release. |
| `--date` | The date in the changelog. Default: today in the [`timezone`](configuration.md#other-options), UTC. |
| `--commit` | From 0.4.0, the full SHA of the checked out commit, for a [tag-only release](configuration.md#tag-only-releases) or a [channel build](configuration.md#prerelease-channels) of an earlier commit. Any other release refuses it. The [`commit` input](../RELEASING.md#release-an-earlier-commit) sets it. |
| `--root` | The package directory. Default: the current one. |
| `--attestations` | [Attest the release assets and container images](#attestations). |

The exit status is 0 on success, 1 when a check or a step failed, and 64 for a usage error. Errors go to standard error.

### The Version

- Without an argument, the version is the one in the changelog heading, such as `## 1.3.0 (Next)`. An argument overrides it.
- Give an argument with a plain `## Next` or `## [Unreleased]` heading, and with [GitHub Release Notes](changelog.md#github-release-notes).
- With the [semantic workflow](configuration.md#semantic-workflow), the commits choose the version unless you give one.
- The latest release is the highest `MAJOR.MINOR.PATCH` or `MAJOR.MINOR.PATCH-PRERELEASE` tag, after the `tag-prefix`, in [SemVer](https://semver.org) order. Other tags, including ones with build metadata, are ignored. For a release, only tags in the history of the checked out branch count, so that a [maintenance branch](configuration.md#maintenance-branches) can release an older line. A shallow clone is refused.
- The first release needs an exact version, except with the semantic workflow, which releases `1.0.0`.
- A [tag-only release](configuration.md#tag-only-releases) needs an exact version, except with the semantic workflow. It counts as a release of the branch that has the commit it was made from.

### Checks

`spr release` stops before it changes anything unless all of these hold.

- The changelog has an unreleased section with at least one entry besides the placeholder, or a dated section of the version for a [tag-only release](configuration.md#tag-only-releases). With GitHub Release Notes, the generated notes have at least one entry. With the semantic workflow, a commit since the last release calls for a release, or you give the version.
- The checkout has no uncommitted or untracked files. `spr` lists them. For `.build/`, `.swiftpm/`, and `Package.resolved`, it also names the lines to add to the `.gitignore` at the root of the repository, such as `/.build/`.
- The checkout is on the release branch, which is the remote's default branch unless `default-branch` says otherwise, or on a branch listed in `branches`, and at the tip of that branch on the remote. A [rerun](#safe-rerun) from the source commit of a release is an exception, and a [tag-only release](configuration.md#tag-only-releases) only needs a commit in the history of the branch.
- The new version is greater than every release in the history of the branch, and its tag does not exist locally or on the remote.
- Every reference pattern in `spr.json` matches its file, or a file of its glob, and none in `.github/workflows`, unless it is a tag-only release and the file has the version already.
- The remote accepts a push, checked with `git push --dry-run`, which sends nothing. A read-only token fails here.
- On GitHub Actions with the `github` destination, no [repository rule](#repository-rules) rejects the push.

### Attestations

`--attestations` needs a workflow step that signs the attestations, so use the `attestations` input of the [reusable workflow or action](../RELEASING.md#attesting-release-assets-and-images). It needs `assets` in `spr.json`. It covers the assets, their inventory, and each [container image](configuration.md#container-images) that the release publishes.

| Kind | What It Says |
| --- | --- |
| `build-provenance` | Which workflow run published the file or image. |
| `sbom` | Which [SBOM](configuration.md#sbom) describes the file or image. Needs `sbom` in `spr.json`. |

Separate kinds with commas or spaces. `sbom` alone signs only the SBOM, and `build-provenance,sbom` signs both.

To write such a step yourself, also pass `--attestation-directory PATH`, an existing directory without the files below, relative to the current directory.

1. After checking the assets and the registries, `spr` writes the subjects to `subjects` and the kinds to `kinds`, creates `ready`, and waits up to 30 minutes for `attested` or `failed`.
2. After `attested`, it checks each kind for each file and image with `gh attestation verify <file> --repo <owner/name>`, and `--predicate-type` for an SBOM, using `GITHUB_REPOSITORY` or the remote, then tags. `--attestation-signer OWNER/NAME` adds `--signer-repo`, for attestations that a reusable workflow in another repository signs.
3. After `failed`, a failed check, or the wait, it undoes the release commit and publishes nothing.

`subjects` has one `<sha256>  <name>` line for each file and image, as `actions/attest` takes in `subject-checksums`, and at most 1024 of them. An image is named `<registry>/<repository>`, and its checksum is the digest of its index, which is the digest that the registry reports. `spr` computes it from the assets it keeps, before it pushes anything.

`kinds` has one kind on each line. Create `attested` only after signing all of them. For the `sbom` kind, `sbom` has the path of the copy that `spr` attaches, for `sbom-path` of `actions/attest`, which signs one kind in a step. With an empty `sbom-path` it signs build provenance instead, so do not run the step then.

### Dry Run

```sh
spr release --dry-run
```

A dry run does everything up to the tag in a temporary Git worktree of the checked out commit, which it removes. It prepares the changelog and references, runs `validation`, `download`, `package-command`, and `artifact-check-command`, and checks container images against each registry. It prints what a release would still do, such as attesting, and the notes. It does not tag, push, attest, publish, or run `success-command` or `failure-command`. See [Dry Run](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#dry-run) for what libraries share.

- The worktree has only committed files. Commands build from scratch and do not see ignored files.
- Commands must be safe to run without a release.
- The release commit in the worktree is not signed and runs no Git hooks.
- An interrupted dry run leaves the worktree. Find it with `git worktree list` and remove it with `git worktree remove --force <path>`.

With the reusable workflow or the action, set the `dry-run` input. To release the commit that it checked after the branch moved, use the [`commit` input](../RELEASING.md#release-an-earlier-commit). With `publish-containers`, it checks the images without writing to a registry. Required reviewers of the `release` environment approve dry runs too, unless releases [use another environment](../RELEASING.md#require-approval-for-a-release).

```yaml
with:
  dry-run: true
```

### Safe Rerun

If a release stops after its tag is pushed, run it again. `spr` creates only what is missing: the GitHub Release with the notes of the tag, tried up to six times, five seconds apart, while GitHub does not see the pushed tag yet, the assets rebuilt from the tagged commit, floating tags, and the next version. It also corrects a GitHub Release that is wrongly marked, or not marked, as a prerelease or as the latest release. It keeps the notes of a GitHub Release that exists, also when someone edited them. It does not run `validation` again. With the `container` destination, rebuilt assets are published as images, and otherwise the output names `spr containers <version>`. A dry run names what is missing.

Which release it finishes:

- Without a version, or with `major`, `minor`, or `patch`: an unfinished release at the checked out commit, or just below it when the checkout is the next development commit.
- With the version of the tag: that release, wherever it is in the history of the branch.
- From the commit that the release was made from, once its release commit is pushed, without a version, with `major`, `minor`, or `patch`, or with the version of the tag: that release, and nothing else. `spr` fast-forwards the branch first. It refuses when a submodule changed on the branch since. Without assets, it names the command to run on the branch. With assets, make what the release lacks by hand. A preflight or dry run changes nothing. A release with nothing left is verified, and runs `success-command` again, so make that command safe to run twice. Container registries are not checked then, and the output names `spr containers <version>`.
- With releases [through pull requests](configuration.md#releases-through-pull-requests): the release of the given version, or the one made from the checked out commit. The branch can have moved on. `spr` opens the pull request when it is missing, and leaves one that is open, merged, or closed as it is.
- With [tag-only releases](configuration.md#tag-only-releases): the release of the given version. With the semantic workflow and no version, the highest stable release made from the checked out commit. The branch can have moved on.
- With `major`, `minor`, `patch`, or a different version, wrong flags alone neither take over the run nor stop it.
- With a different version: it stops until the unfinished release is done, unless other commits have landed since. Then it releases as usual and leaves the unfinished one as it is.

The next version is also started on top of later commits when nothing there has moved on from the release. Only an annotated tag made by `spr` counts. See [Recovery](../RELEASING.md#recovery) for each way a release can stop.

## Floating Tags

Floating tags move to each release, for consumers that name a tag instead of a version range, such as users of a GitHub Action or a `.revision("v1")` dependency.

```json
{ "floating-tags": ["major", "minor"] }
```

- `major` moves `v1` and `minor` moves `v1.2`, whatever `tag-prefix` is. They move after the GitHub Release is created.
- Tags only move forward. A patch to an older line moves its `v1.2` and leaves `v1` alone. Prereleases and channel builds never move them.
- `spr` stops before releasing when a floating tag points at a commit without a release tag of its line.
- No tag ruleset may restrict creating or updating these tags or require signatures, which `spr` checks on GitHub Actions.
- Changing to only `major` leaves the `v1.2` tags where they are.
- Swift Package Manager ignores `v1`, but reads `v1.2` as version 1.2.0. So `spr` moves `v1.2` only when release 1.2.0 exists and `tag-prefix` is empty or `v`, and warns otherwise.

## Preflight

```sh
spr preflight [major|minor|patch|X.Y.Z|CHANNEL] [--date YYYY/MM/DD] [--root PATH]
spr release [major|minor|patch|X.Y.Z|CHANNEL] --phase preflight
```

Preflight runs the [checks](#checks) of a release, then stops. It changes nothing, and runs no project command, Git `pre-push` hook, `success-command`, or `failure-command`. Use it before a release, or in CI. With the `container` destination, it also stops when a login variable is not set, or when a registry already has the version tag. A release compares the images it built, and stops before its tag when that tag holds another image.

`spr release --phase preflight` runs the same checks as the first step of a release, and runs [`failure-command`](configuration.md#callbacks) when one fails, since that release has failed. With `--dry-run` it runs no callback. The reusable workflow and the action run it as a step before the release.

### Repository Rules

On GitHub Actions, `spr` reads the repository's [rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) with the GitHub CLI.

| Push | Rules That Stop the Release |
| ---- | --------------------------- |
| Release branch, when a commit is pushed to it | Require pull requests, status checks, signed commits, deployments, or a merge queue, or restrict updates. |
| `release/` branch of a [release pull request](configuration.md#releases-through-pull-requests) | Restrict creation, or require signed commits, deployments, or status checks also on creation. |
| Release tag | Restrict creation or require signatures. |

A rule that the token can always bypass is fine, but not one that it can bypass only with a pull request. When a branch rule stops the release, the error says whether [a pull request](configuration.md#releases-through-pull-requests) would satisfy it, and also offers a [tag-only release](configuration.md#tag-only-releases). `spr` never changes the setting by itself. Signature rules pass when Git is configured to sign commits, or tags. Other rules, such as commit message or author email rules, are not checked. Classic branch protection needs admin access to read, so it only warns, with the same advice. A dry run cannot confirm that the token may push to such a branch. The commit and the tag are pushed together, so a refused push releases nothing. A channel build and a [tag-only release](configuration.md#tag-only-releases) push only their tag, so they skip the branch rules.

With a release pull request, `spr` also stops when it cannot read pull requests, or when Actions may not create them. A token that cannot read that setting only gets a warning.

## Prereleases

A version such as `1.3.0-rc.1`, in the changelog heading or as the argument, is a [prerelease](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#prereleases).

```sh
spr release 1.3.0-rc.1
```

- Swift Package Manager picks it only for a requirement that names a prerelease, so `from: "1.2.0"` does not.
- The next version is the next prerelease, `1.3.0-rc.2`. Release `1.3.0` by naming it in the heading or the argument.
- `major`, `minor`, and `patch` bump the highest final release, so `minor` after `1.2.0` and `1.3.0-rc.1` is `1.3.0`. The result must still be greater than every release, prereleases included, so `patch` there, `1.2.1`, stops. Release such a patch from a [maintenance branch](configuration.md#maintenance-branches).
- The [semantic workflow](configuration.md#semantic-workflow) refuses prereleases.

## Prerelease Channels

A channel publishes a build of each commit, such as `1.3.0-next.14`, without a release. Declare it in [`spr.json`](configuration.md#prerelease-channels), then run this after each green CI run, or [automate it](../RELEASING.md#prerelease-channels).

```sh
spr release next
```

See [Prerelease Channels](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#prerelease-channels) for how builds are numbered and tagged. In Swift:

- The version is `<next release>-<channel>.<n>`, and the tag adds the `tag-prefix`, such as `v1.3.0-next.14`.
- The next release is the version in the changelog heading (its final version for a prerelease heading), or the one the Conventional Commits choose with the semantic workflow, or else the next patch after the latest final release. Before the first release, name it in the heading. With `branch-updates` set to `none`, it can also be the next patch after the latest final release. [Tag-only Releases](configuration.md#tag-only-releases) says when.
- Without version references, the tag points at the checked out commit. With them, a commit on no branch sets them, and gets the tag, unless [`tag-updates`](configuration.md#tag-on-the-source-commit) refuses that. The changelog and release references do not change.
- `validation`, assets, downloads, and attestations run as for a release. A channel build publishes no container image, so it attests none. The channel's `destinations` default to `github`, and `swift-package-index` runs the index step.
- The notes are the entries of the changelog section that names the version, or the unreleased ones, the Conventional Commits since the latest final release, or GitHub's generated notes since the previous tag of any kind, an earlier build included.
- The checkout is clean and on the release branch or a [maintenance branch](configuration.md#maintenance-branches), and its commit is in that branch's history on the remote. It may be behind the tip.
- The next release must be higher than every stable release tagged on that branch, so a build of a commit older than such a release stops, unless the commit leads to a higher version. With `branch-updates` set to `none`, it stops [even then](configuration.md#tag-only-releases). Prereleases, such as `1.3.0-rc.1`, do not count.
- `spr release` and `spr version` ignore the tags of declared channels.
- The exact version of a build, such as `spr release 1.3.0-next.14`, releases that build, with the settings of its channel. It must be the next build, or the one that the commit already has. With `branch-updates` set to `none`, a version that an earlier job chose stays valid when a stable release is published in between. A prerelease of no declared channel, such as `1.3.0-rc.1`, is an [ordinary prerelease](#prereleases).
- If another build pushes the same tag first, the push fails. Run one channel's builds one at a time, in a concurrency group.
- A rerun for a commit that already has a build of the channel finishes it, also after a newer release, with the same tag and notes, without running `validation`, and marks its GitHub Release as a prerelease that is not the latest. It keeps edited notes of the GitHub Release. A hosted asset with the same SHA-256 is kept, and one that differs stops the build.
- With [`keep`](configuration.md#prerelease-channels), older builds are deleted last. A dry run names them. If that fails, the build is still released, the command fails, `failure-command` runs and `success-command` does not, and the next build deletes the rest.

### Using Prerelease Builds

Swift Package Manager never picks a prerelease from a plain requirement such as `from: "0.1.0"`. Name a build in one of these ways.

```swift
// Exactly this build.
.package(url: "https://github.com/owner/name.git", exact: "0.2.0-next.14"),
// This build or any newer version below 1.0.0, prereleases included. `swift package update` picks up newer builds.
.package(url: "https://github.com/owner/name.git", from: "0.2.0-next.14"),
```

The range admits other prereleases too. `0.2.0-rc.1` sorts after `0.2.0-next.14`, and the final `0.2.0` after both. Builds of `1.0.0`, such as `1.0.0-next.1`, are outside the range, since its upper bound has no prerelease identifiers.

With `keep`, a package pinned to a deleted build, with `exact:` or in `Package.resolved`, stops resolving. Prefer a `from:` range.

GitHub's latest release skips prereleases. To find the newest build by version, list the tags, replacing `next` with the channel.

```sh
git ls-remote --tags --refs https://github.com/owner/name.git '*-next.*' | sed 's|.*refs/tags/||' | sort -V | tail -1
```

To find the newest build by creation date, use the GitHub CLI.

```sh
gh release list --repo owner/name --limit 100 --json tagName,isPrerelease --jq '[.[] | select(.isPrerelease and (.tagName | test("-next\\.[0-9]+$")))] | first // empty | .tagName'
```

## Channel

`spr channel next` and `spr channel 1.3.0-next.14` print `next` when `spr.json` declares that [channel](#prerelease-channels). They fail for anything else, such as `1.3.0`. The release workflow and the action check `version` this way after CI.

## Version

`spr version` prints the latest released version, a prerelease when it is the highest, or `No releases yet.`. It skips builds of declared channels.

## Containers

```sh
spr containers 1.3.0
spr containers 1.3.0 --dry-run    # check the images and version tags, and write nothing
spr containers 1.3.0 --attestations build-provenance    # publish only images that have the attestation
```

This publishes the [container images](configuration.md#container-images) of a released version to the registries that lack them, such as after a registry failed. It reads the assets from the GitHub Release, and publishes only files that match its inventory, which must name the commit of the version's tag. It changes nothing in the checkout. It needs the GitHub CLI and `GH_TOKEN` or a `gh` login.

With `--attestations`, it checks the attestations of the release's inventory, and of each image by its digest, before it pushes any, and signs nothing. For the `sbom` kind, it downloads the SBOM that `spr.json` names at the tag, which the inventory must list. It does not matter if `sbom` changed since. An inventory or image without an attestation stops the command, such as one of an entry added to `containers` since the release, or of a release made without attestations. `--attestation-signer OWNER/NAME` is as for [`spr release`](#attestations).

## Index

```sh
spr index
spr index --dry-run    # only report
```

This shows where the package stands on the [Swift Package Index](https://swiftpackageindex.com) and requests a listing when there is none. It needs a GitHub remote and the GitHub CLI. It does not need the `swift-package-index` [destination](configuration.md#swift-package-index), which only makes a release do the same.

## Options

- `--version` prints the version of `spr`.
- `--help` prints the usage.
