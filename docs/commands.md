# Commands

## Release

`spr release [major|minor|patch|X.Y.Z] [--dry-run] [--date YYYY/MM/DD] [--directory PATH] [--attestations build-provenance --attestation-directory PATH [--attestation-signer OWNER/NAME]]`

Without a version argument, the release is the version in the changelog heading, such as `## 1.3.0 (Next)`. With a plain `## Next` heading, or with [GitHub Release Notes](changelog.md#github-release-notes) instead of a changelog, give an argument. `major`, `minor`, and `patch` bump the latest final release, and `X.Y.Z` or `X.Y.Z-PRERELEASE` is exact. An argument overrides the heading. With the [Semantic Workflow](configuration.md#semantic-workflow), the commits since the last release choose the version, and an argument overrides them.

The latest released version is the highest `MAJOR.MINOR.PATCH` or `MAJOR.MINOR.PATCH-PRERELEASE` tag, after the `tagPrefix`, in [SemVer](https://semver.org) order. Tags that do not look like that, including ones with build metadata, are ignored. On a [maintenance branch](configuration.md#maintenance-branches), only the tags in the history of that branch count. The first release of a package with no tags needs an exact version, except with the semantic workflow, which releases `1.0.0`.

`spr release` stops before it changes anything unless all of these hold.

- The changelog has an unreleased section with at least one entry besides the placeholder. With GitHub Release Notes, GitHub generates notes with at least one entry instead, which `spr` asks for after the other checks. With the semantic workflow, a commit since the last release calls for a release instead, unless an argument gives the version.
- The checkout has no uncommitted or untracked files. Otherwise `spr` lists them. For what Swift Package Manager writes, which is `.build/`, `.swiftpm/`, and `Package.resolved`, it also names the lines to add to the `.gitignore` at the root of the repository, such as `/.build/`.
- It is on the release branch, which is the remote's default branch unless `branch` says otherwise, or on a branch listed in `branches`, and at the tip of that branch on the remote.
- The new version is greater than the latest released version, and its tag does not exist locally or on the remote.
- Every reference pattern in `spr.json` matches its file.

`--dry-run` stops after those checks and prints the release notes. `--date` sets the date in the changelog, today by default, and `--directory` sets the package directory, the current one by default.

`--attestations build-provenance` has a workflow step attest the [release assets](configuration.md#release-assets) and their inventory with build provenance before the tag. Kinds are separated by commas or spaces, and `build-provenance` is the only one. It needs `--attestation-directory PATH`, the handoff with the workflow step. `PATH` is an existing directory without the files below, relative to the current directory. After the assets are checked, `spr` writes their paths to `subjects`, one per line, creates `ready`, and waits up to 30 minutes for `attested` or `failed`. After `attested`, it checks each file with `gh attestation verify <file> --repo <owner/name>`, with `GITHUB_REPOSITORY` or the remote as the repository, and goes on to the tag. `--attestation-signer` adds `--signer-repo`, for attestations that a reusable workflow in another repository signs. After `failed`, a failed check, or the wait, it undoes the release commit and publishes nothing. It needs `assets` in `spr.json`. The reusable workflow does all of this with its `attestations` input, see [RELEASING](../RELEASING.md#attesting-release-assets).

The exit status is 0 on success, 1 when a check or a step failed, and 64 for a usage error. Errors go to standard error.

### Prereleases

A version such as `1.3.0-rc.1`, in the changelog heading or as the argument, is a prerelease. Swift Package Manager resolves prerelease tags, but only for a requirement that names one, so a package that depends on `from: "1.2.0"` does not pick up `1.3.0-rc.1`.

- The tag is the version, such as `1.3.0-rc.1`, and the GitHub Release is created with `--prerelease` and `--latest=false`, so it never replaces the latest release.
- The release gets its own changelog section, and the next version is the next prerelease, `1.3.0-rc.2`, which increments the last number or adds `.1`. Version references follow it, and release references keep pointing at the latest final release. Give the final version, `1.3.0`, in the heading or as the argument, to release it.
- `major`, `minor`, and `patch` bump the highest final release, so `minor` after `1.2.0` and `1.3.0-rc.1` is `1.3.0`. The new version must still be greater than every release, prereleases included, so `patch` there, `1.2.1`, stops the release. Release such a patch from a [maintenance branch](configuration.md#maintenance-branches).
- The [semantic workflow](configuration.md#semantic-workflow) releases final versions only. It refuses a prerelease argument, and the commits since the highest final release choose the version.
- The [Swift Package Index](configuration.md#swift-package-index) step runs as for any release.

## Version

`spr version` prints the latest released version, a prerelease when it is the highest, or `No releases yet.`.

## Index

`spr index [--dry-run]` shows where the package stands on the [Swift Package Index](https://swiftpackageindex.com) and opens a request to list it when it is not listed. `--dry-run` only reports. It needs a GitHub remote and the GitHub CLI, and does not need the `swift-package-index` destination in `spr.json`, which only controls whether a release does the same afterwards. See [Configuration](configuration.md).

## Options

- `--version` prints the version of `spr`.
- `--help` prints the usage.
