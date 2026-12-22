# Commands

## Release

`spr release [major|minor|patch|X.Y.Z|CHANNEL] [--dry-run] [--date YYYY/MM/DD] [--directory PATH] [--attestations build-provenance --attestation-directory PATH [--attestation-signer OWNER/NAME]]`

Without a version argument, the release is the version in the changelog heading, such as `## 1.3.0 (Next)`. With a plain `## Next` or `## [Unreleased]` heading, or with [GitHub Release Notes](changelog.md#github-release-notes) instead of a changelog, give an argument. `major`, `minor`, and `patch` bump the latest final release, and `X.Y.Z` or `X.Y.Z-PRERELEASE` is exact. An argument overrides the heading. With the [Semantic Workflow](configuration.md#semantic-workflow), the commits since the last release choose the version, and an argument overrides them.

The latest released version is the highest `MAJOR.MINOR.PATCH` or `MAJOR.MINOR.PATCH-PRERELEASE` tag, after the `tagPrefix`, in [SemVer](https://semver.org) order. Tags that do not look like that, including ones with build metadata, are ignored. On a [maintenance branch](configuration.md#maintenance-branches), only the tags in the history of that branch count. The first release of a package with no tags needs an exact version, except with the semantic workflow, which releases `1.0.0`.

`spr release` stops before it changes anything unless all of these hold.

- The changelog has an unreleased section with at least one entry besides the placeholder. With GitHub Release Notes, GitHub generates notes with at least one entry instead, which `spr` asks for after the other checks. With the semantic workflow, a commit since the last release calls for a release instead, unless an argument gives the version.
- The checkout has no uncommitted or untracked files. Otherwise `spr` lists them. For what Swift Package Manager writes, which is `.build/`, `.swiftpm/`, and `Package.resolved`, it also names the lines to add to the `.gitignore` at the root of the repository, such as `/.build/`.
- It is on the release branch, which is the remote's default branch unless `branch` says otherwise, or on a branch listed in `branches`, and at the tip of that branch on the remote.
- The new version is greater than the latest released version, and its tag does not exist locally or on the remote.
- Every reference pattern in `spr.json` matches its file.
- The remote accepts a push, checked with `git push --dry-run`, which sends nothing. A read-only token fails here.
- On GitHub Actions with the `github` destination, no [repository rule](#repository-rules) would reject the push.

`--dry-run` goes on as [Dry Run](#dry-run) describes, and publishes nothing. `--date` sets the date in the changelog, today in the configured [`timezone`](configuration.md) by default, and `--directory` sets the package directory, the current one by default.

`--attestations build-provenance` has a workflow step attest the [release assets](configuration.md#release-assets) and their inventory with build provenance before the tag. Kinds are separated by commas or spaces, and `build-provenance` is the only one. It needs `--attestation-directory PATH`, the handoff with the workflow step. `PATH` is an existing directory without the files below, relative to the current directory. After the assets are checked, `spr` writes their paths to `subjects`, one per line, creates `ready`, and waits up to 30 minutes for `attested` or `failed`. After `attested`, it checks each file with `gh attestation verify <file> --repo <owner/name>`, with `GITHUB_REPOSITORY` or the remote as the repository, and goes on to the tag. `--attestation-signer` adds `--signer-repo`, for attestations that a reusable workflow in another repository signs. After `failed`, a failed check, or the wait, it undoes the release commit and publishes nothing. It needs `assets` in `spr.json`. The reusable workflow does all of this with its `attestations` input, see [RELEASING](../RELEASING.md#attesting-release-assets).

The exit status is 0 on success, 1 when a check or a step failed, and 64 for a usage error. Errors go to standard error.

### Dry Run

`spr release --dry-run` does everything a release does up to the tag, in a temporary Git worktree of the checked out commit, which it removes afterwards. It dates the changelog section and sets the references, runs the `validate` commands, makes the release commit without signing it or running Git hooks, runs the `download` entries, the `packageCommand`, and the `artifactCheckCommand`, and checks the container images against each registry. Then it prints what a release would still do, and the notes. It tags, pushes, attests, and publishes nothing, and runs neither the `success` nor the `failure` command. It fails where the release would fail before the tag. A build of a prerelease channel is rehearsed the same way.

The worktree has only committed files, so the commands build from scratch there, and do not see ignored files of the checkout. They must be safe to run without a release. An interrupted dry run leaves the worktree, which `git worktree remove --force <path>` removes, with the path from `git worktree list`.

With the reusable workflow, set the `dry-run` input. With `publish-containers`, it checks the images without writing to a registry.

```yaml
with:
  dry-run: true
```

### Safe Rerun

A release that stops after its tag is pushed is finished by running it again. `spr` saves no state. It reads the remote tags, the GitHub Release and its assets, and the files, and makes only what is missing: the GitHub Release with the notes of the tag, the assets rebuilt from the tagged commit, and the next version. The tag never moves. The `validate` commands are not run again, since the tagged commit passed them. With the `container` destination, rebuilt assets are published as images, and otherwise the output names `spr containers <version>`.

Without a version, or with `major`, `minor`, or `patch`, `spr` picks up an unfinished release only at the checked out commit, or below it when the checkout is the next development commit. With the version of the tag, it finishes that release wherever it is in the history of the branch. Naming a different version there stops until the unfinished release is done. After other commits, a different version releases as usual and leaves the unfinished one as it is. The next version is also started on top of later commits when nothing there has moved on from the release. Only an annotated tag made by `spr` counts. A dry run names what is missing and changes nothing.

## Floating Tags

`floatingTags` in `spr.json` lists tags that move to each release, for consumers that name a tag rather than a version range, such as users of a GitHub Action or a `.revision("v1")` dependency. `major` moves `v1` and `minor` moves `v1.2`, whatever `tagPrefix` is. A release creates a missing tag and moves an existing one after it creates the GitHub Release.

```json
{ "floatingTags": ["major", "minor"] }
```

The tags only move forward: a patch to an older line moves its `v1.2`, and leaves `v1` at the later release. Prereleases and channel builds never move them. The push names the object each tag had, so a concurrent change fails it rather than being overwritten. `spr` stops before releasing when a floating tag points at a commit without a release tag of its line. No tag ruleset may restrict creating or updating these tags or require them to be signed, which `spr` checks on GitHub Actions. Changing to only `major` leaves the `v1.2` tags where they are.

Swift Package Manager ignores a tag such as `v1`, but reads `v1.2` as version 1.2.0. A release tag `1.2.0` or `v1.2.0` wins over it, so `spr` moves `v1.2` only when release 1.2.0 exists and `tagPrefix` is empty or `v`, and warns otherwise.

## Preflight

`spr preflight [major|minor|patch|X.Y.Z|CHANNEL] [--date YYYY/MM/DD] [--directory PATH]` runs the checks that `spr release` makes before it prepares anything, and stops. It also reads the container registries for an existing version tag. It changes nothing, runs no project command or Git `pre-push` hook, and runs neither the `success` nor the `failure` command. Run it before a release, or in CI to learn that a release is ready.

### Repository Rules

On GitHub Actions, `spr` reads the [rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) of the repository with the GitHub CLI. Branch rules that require pull requests, status checks, signed commits, deployments, or a merge queue, or that restrict updates, fail the check for the release branch, which is checked only when the release pushes a commit to it. So do tag rules that restrict creation or require signatures, for the tag. A channel build pushes only its tag, so it skips the branch rules. A rule that the token can always bypass is fine. Signature rules pass when Git is configured to sign commits, or tags. Other rule types, such as commit message or author email rules, are not checked. Classic branch protection needs admin access to read, so a protected branch only adds a warning.

## Prereleases

A version such as `1.3.0-rc.1`, in the changelog heading or as the argument, is a prerelease. Swift Package Manager resolves prerelease tags, but only for a requirement that names one, so a package that depends on `from: "1.2.0"` does not pick up `1.3.0-rc.1`.

- The tag is the version, such as `1.3.0-rc.1`, and the GitHub Release is created with `--prerelease` and `--latest=false`, so it never replaces the latest release.
- The release gets its own changelog section, and the next version is the next prerelease, `1.3.0-rc.2`, which increments the last number or adds `.1`. Version references follow it, and release references keep pointing at the latest final release. Give the final version, `1.3.0`, in the heading or as the argument, to release it.
- `major`, `minor`, and `patch` bump the highest final release, so `minor` after `1.2.0` and `1.3.0-rc.1` is `1.3.0`. The new version must still be greater than every release, prereleases included, so `patch` there, `1.2.1`, stops the release. Release such a patch from a [maintenance branch](configuration.md#maintenance-branches).
- The [semantic workflow](configuration.md#semantic-workflow) releases final versions only. It refuses a prerelease argument, and the commits since the highest final release choose the version.
- The [Swift Package Index](configuration.md#swift-package-index) step runs as for any release.

### Prerelease Channels

`spr release next` releases the next build of the `next` prerelease channel instead of a release. Run it after each green CI run on the default branch. The version argument names the channel, which must be declared in [`channels`](configuration.md#prerelease-channels) in `spr.json`. An undeclared name stops with the list of declared channels. The reusable workflow runs it with `bump: next`, see [RELEASING](../RELEASING.md#prerelease-channels).

- The version is `<next release>-<channel>.<n>`, such as `1.3.0-next.14`, and the tag adds the `tagPrefix`, such as `v1.3.0-next.14`. The next release is the version the next release would have: the version in the changelog heading, or its final version for a prerelease heading, the version from the Conventional Commits with the semantic workflow, or else the next patch after the latest final release. With the semantic workflow, commits that call for no release still get a build of the next patch. Before the first release, name the version in the heading.
- `<n>` is one more than the highest `<next release>-<channel>.<n>` tag on the remote, or 1. Gaps, builds of other releases, other channels, and other prereleases do not change it.
- Without version references, the tag points at the checked out commit. With version references, they are set to the build's version in a commit on no branch, which gets the tag. Nothing is pushed to a branch, the changelog does not change, and release references stay at the latest final release.
- The `validate` commands, the assets, the downloads, and the attestations run as for a release, on the tagged commit. Only the tag is pushed. The channel's `destinations` say where else the build goes, `github` by default. The GitHub Release is created with `--prerelease` and `--latest=false`, and gets the assets. With `swift-package-index`, the index step runs as for a release.
- The notes are the unreleased entries of the changelog, the Conventional Commits since the latest final release, or GitHub's generated notes since the previous tag of any kind, an earlier build included.
- The checkout must be clean and on the release branch, or a listed [maintenance branch](configuration.md#maintenance-branches), and its commit must be in the history of that branch on the remote. It may be behind the tip, since CI can finish after newer commits are pushed. It may not be older than the latest release in the history of that branch, since its build would claim to follow that release.
- Builds never become the latest release: `spr release` and `spr version` ignore the tags of every declared channel. A manual prerelease named like a build of a channel, such as `1.3.0-next.2`, is taken for one, so leave the channel's name to its builds.
- Each build gets a new tag, and no tag ever moves. If another build pushes the same tag first, the push fails and says so. Run the builds of a channel one at a time, in a concurrency group, as RELEASING shows.
- With [`keep`](configuration.md#prerelease-channels), older builds of the channel are deleted last, after each build. A dry run names them. A failure there says the build is released, fails the command, and leaves the rest for the next build. The `failure` command runs then, and `success` does not.
- A rerun for a commit that already has a build of the same release finishes that build instead of making another: it reuses the tag and its notes, skips the `validate` commands, creates the GitHub Release if it is missing, and rebuilds the assets from the tagged commit. A hosted asset with the same SHA-256 is kept, and one that differs stops the build and is never replaced.

#### Using Prerelease Builds

Swift Package Manager never picks a prerelease from a plain requirement such as `from: "0.1.0"`. A range admits prereleases only when one of its bounds has prerelease identifiers. So depend on a build in one of these ways.

```swift
// Exactly this build.
.package(url: "https://github.com/owner/name.git", exact: "0.2.0-next.14"),
// This build or any newer version below 1.0.0, prereleases included. `swift package update` picks up newer builds.
.package(url: "https://github.com/owner/name.git", from: "0.2.0-next.14"),
```

The range admits other prereleases too. `0.2.0-rc.1` sorts after `0.2.0-next.14`, and the final `0.2.0` sorts after both. Builds of `1.0.0`, such as `1.0.0-next.1`, are outside the range, since its upper bound has no prerelease identifiers.

A channel with `keep` deletes old builds and their tags, so a package pinned to one, with `exact:` or in `Package.resolved`, stops resolving once its build is deleted. Pins to builds are short-lived, so prefer a `from:` range and run `swift package update`.

GitHub's latest release skips prereleases. To find the newest build of the channel by version, list its tags, replacing `next` with the channel.

```sh
git ls-remote --tags --refs https://github.com/owner/name.git '*-next.*' | sed 's|.*refs/tags/||' | sort -V | tail -1
```

With the GitHub CLI, `gh release list --repo owner/name --limit 100 --json tagName,isPrerelease --jq '[.[] | select(.isPrerelease and (.tagName | test("-next\\.[0-9]+$")))] | first // empty | .tagName'` gives the newest build by creation date.

## Version

`spr version` prints the latest released version, a prerelease when it is the highest, or `No releases yet.`. Builds of the declared [prerelease channels](#prerelease-channels) are not releases, so it skips them.

## Containers

`spr containers <version> [--dry-run]` publishes the [container images](configuration.md#container-images) of a released version to the registries that lack them, such as after a registry failed. It reads the assets and their inventory from the GitHub Release, and publishes only files that match the inventory, which must name the commit of the version's tag. It releases nothing and changes nothing in the checkout, and it uploads only what a registry does not have. `--dry-run` checks the images and the version tags without writing. It needs the GitHub CLI and `GH_TOKEN` or a `gh` login to read the release.

## Index

`spr index [--dry-run]` shows where the package stands on the [Swift Package Index](https://swiftpackageindex.com) and opens a request to list it when it is not listed. `--dry-run` only reports. It needs a GitHub remote and the GitHub CLI, and does not need the `swift-package-index` destination in `spr.json`, which only controls whether a release does the same afterwards. See [Configuration](configuration.md).

## Options

- `--version` prints the version of `spr`.
- `--help` prints the usage.
