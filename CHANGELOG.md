# Changelog

## 0.4.0 (Next)

- [#51](https://github.com/dblock/swift-package-release/pull/51): Attestations also cover each container image, by its index digest, before the tag and before anything is pushed. `spr containers` takes `--attestations`, to publish only images that have them, from an inventory that has them - [@dblock](https://github.com/dblock).
- [#52](https://github.com/dblock/swift-package-release/pull/52): `sbom` in `spr.json` attaches the SBOM that the project builds to the release, and the `sbom` kind of `--attestations` attests it for every release asset and container image - [@dblock](https://github.com/dblock).
- Your contribution here.

## 0.3.0 (2026/12/22)

- [#26](https://github.com/dblock/swift-package-release/pull/26): Added the `container` destination and `containers`, to push images the build attached to the release to OCI registries, logging in with the GitHub token only to `ghcr.io`, and `spr containers` to publish what a registry lacks - [@dblock](https://github.com/dblock).
- [#27](https://github.com/dblock/swift-package-release/pull/27): Give the README the same layout as the other Releases as Code libraries and link to them, and point agents to the conventions they share - [@dblock](https://github.com/dblock).
- [#28](https://github.com/dblock/swift-package-release/pull/28): Added the Keep a Changelog format, and made `automatic`, which detects it or Intridea from the headings, the default `changelog-format`. A changelog with headings of both formats now needs `changelog-format`. - [@dblock](https://github.com/dblock).
- [#29](https://github.com/dblock/swift-package-release/pull/29): Running a release again after it failed past its tag now finishes it, and a push that sends nothing undoes its tag and release commit. `ReleaseHost` has a new `assetNames(tag:)`, which a custom host with assets must implement. - [@dblock](https://github.com/dblock).
- [#30](https://github.com/dblock/swift-package-release/pull/30): Added `spr preflight`. It and every release check push access and, on GitHub Actions, the repository rules before anything changes. Releases and dry runs now need push access, and on GitHub Actions a `GH_TOKEN`. - [@dblock](https://github.com/dblock).
- [#32](https://github.com/dblock/swift-package-release/pull/32): A dry run now runs the `validation` and package commands on an unsigned release commit in a temporary worktree, and the reusable workflow has a `dry-run` input. - [@dblock](https://github.com/dblock).
- [#33](https://github.com/dblock/swift-package-release/pull/33): A release waits for the Swift Package Index to show it, bounded by `verification-attempts` and `verification-delay-seconds`, and tells `success-command` in `SPR_VERIFICATION`. - [@dblock](https://github.com/dblock).
- [#34](https://github.com/dblock/swift-package-release/pull/34): `MarkdownSection` edits one section of a Markdown file from Swift. - [@dblock](https://github.com/dblock).
- [#35](https://github.com/dblock/swift-package-release/pull/35): The release date is today in UTC, no longer in the local time zone, and `timezone` in `spr.json` chooses another zone. - [@dblock](https://github.com/dblock).
- [#36](https://github.com/dblock/swift-package-release/pull/36): The `git-user-name` and `git-user-email` inputs of the reusable workflow set who authors the release commits and tags. - [@dblock](https://github.com/dblock).
- [#37](https://github.com/dblock/swift-package-release/pull/37): `"next-version": "disabled"` in `spr.json` leaves the package at the released version, without a next development commit. - [@dblock](https://github.com/dblock).
- [#38](https://github.com/dblock/swift-package-release/pull/38): `floating-tags` in `spr.json` moves tags such as `v1` and `v1.2` to each release - [@dblock](https://github.com/dblock).
- [#39](https://github.com/dblock/swift-package-release/pull/39): The repository is a composite action too, to release from a job of your own, with a `dry-run` input - [@dblock](https://github.com/dblock).
- [#40](https://github.com/dblock/swift-package-release/pull/40): `LifecycleHooks` runs Swift code around the release steps, from an executable that calls `CLI.run` - [@dblock](https://github.com/dblock).
- [#41](https://github.com/dblock/swift-package-release/pull/41): The `SwiftPackageReleaseTesting` library releases a throwaway project with simulated services, to test a release setup - [@dblock](https://github.com/dblock).
- [#42](https://github.com/dblock/swift-package-release/pull/42): Simplify the documentation, and keep only what is particular to Swift in DESIGN - [@dblock](https://github.com/dblock).
- [#43](https://github.com/dblock/swift-package-release/pull/43): Breaking: renamed inputs, the `--directory` flag, `spr.json` keys, environment variables, the `standard` workflow, `Configuration` properties, and Swift types to the common names of the Releases as Code libraries. See [Upgrading](UPGRADING.md). - [@dblock](https://github.com/dblock).
- [#45](https://github.com/dblock/swift-package-release/pull/45): Running a release again now corrects a GitHub Release that is wrongly marked as a prerelease or as the latest release. `success-command` and `failure-command` get `SPR_NEXT_VERSION` and `SPR_CHANNEL`, and build and package commands get `SOURCE_DATE_EPOCH`. The reusable workflow and the action run `spr preflight` first. A new version is now compared with the releases in the history of the branch, and the semantic workflow no longer starts a next version by default. See [Upgrading](UPGRADING.md). - [@dblock](https://github.com/dblock).
- [#46](https://github.com/dblock/swift-package-release/pull/46): A release that the separate `spr preflight` step of the reusable workflow or the action stops now runs `failure-command`, once. Added `spr release --phase preflight` - [@dblock](https://github.com/dblock).
- [#47](https://github.com/dblock/swift-package-release/pull/47): A build of a prerelease channel is now compared with the stable releases of its branch only, so a manual prerelease no longer blocks it, and an older commit builds when its next release is higher. The check also sees a release tagged after the checkout fetched its tags. See [Upgrading](UPGRADING.md). - [@dblock](https://github.com/dblock).
- [#49](https://github.com/dblock/swift-package-release/pull/49): `spr` no longer waits tens of milliseconds after each command on macOS, and CI runs faster - [@dblock](https://github.com/dblock).
- [#50](https://github.com/dblock/swift-package-release/pull/50): Retry GitHub Release creation while GitHub does not see the pushed tag, and let a rerun from the source commit finish a release whose release commit is pushed - [@dblock](https://github.com/dblock).

## 0.2.0 (2026/12/19)

- [#9](https://github.com/dblock/swift-package-release/pull/9): Added the `branches` option, to release patches from maintenance branches - [@dblock](https://github.com/dblock).
- [#11](https://github.com/dblock/swift-package-release/pull/11): Added `"changelogFormat": "github-release-notes"`, to publish GitHub's generated release notes instead of a changelog - [@dblock](https://github.com/dblock).
- [#12](https://github.com/dblock/swift-package-release/pull/12): Added `assets`, `packageCommand`, and `artifactCheckCommand`, to attach files the project builds to the GitHub Release - [@dblock](https://github.com/dblock).
- [#13](https://github.com/dblock/swift-package-release/pull/13): Added `download`, to attach files built by other jobs, earlier releases, or pinned URLs as release assets. Breaking: the reusable workflow now asks for `actions: read`, so add it next to `contents: write` in the calling workflow - [@dblock](https://github.com/dblock).
- [#15](https://github.com/dblock/swift-package-release/pull/15): Added the `container` and `system-setup-command` inputs to the reusable workflow, to release in a container on a Linux runner - [@dblock](https://github.com/dblock).
- [#16](https://github.com/dblock/swift-package-release/pull/16): Added the `success` and `failure` commands, which run when a release ends - [@dblock](https://github.com/dblock).
- [#17](https://github.com/dblock/swift-package-release/pull/17): Listed the changes of a checkout that is not clean, named the `.gitignore` lines for Swift Package Manager output such as `.build/`, and checked the checkout again after `validate`. Breaking: `validate` commands that write files Git does not ignore now stop the release - [@dblock](https://github.com/dblock).
- [#18](https://github.com/dblock/swift-package-release/pull/18): Made the release tag an annotated tag that keeps the release notes, including generated notes, so a release that stops after the push can be finished with the same notes - [@dblock](https://github.com/dblock).
- [#19](https://github.com/dblock/swift-package-release/pull/19): Added `"workflow": "semantic"`, which chooses the version and writes the notes from Conventional Commits - [@dblock](https://github.com/dblock).
- [#20](https://github.com/dblock/swift-package-release/pull/20): Added `spr release --attestations build-provenance` and the `attestations` input of the reusable workflow, to attest the release assets and their inventory with build provenance before the tag. Breaking: the reusable workflow no longer caps its permissions at `contents: write` and `actions: read`, so its job has exactly what the caller grants, and callers should grant only what RELEASING lists - [@dblock](https://github.com/dblock).
- [#21](https://github.com/dblock/swift-package-release/pull/21): Added SemVer prerelease versions, such as `1.3.0-rc.1`, released as GitHub prereleases that are not the latest. Breaking: prerelease tags now count as releases, and `ReleaseHost.createRelease` takes `prerelease` - [@dblock](https://github.com/dblock).
- [#22](https://github.com/dblock/swift-package-release/pull/22): Added prerelease channels: with `"channels": { "next": {} }` in `spr.json`, `spr release next` and `bump: next` in the reusable workflow release a build such as `1.3.0-next.14` as a GitHub prerelease, without committing to a branch - [@dblock](https://github.com/dblock).
- [#23](https://github.com/dblock/swift-package-release/pull/23): Added `keep` to prerelease channels, to delete the GitHub Releases and tags of older builds after each build - [@dblock](https://github.com/dblock).
- [#24](https://github.com/dblock/swift-package-release/pull/24): Recorded in AGENTS that public parameters take values, not booleans - [@dblock](https://github.com/dblock).

## 0.1.0 (2026/12/15)

- [#2](https://github.com/dblock/swift-package-release/pull/2): Added `spr release` and `spr version` - [@dblock](https://github.com/dblock).
- [#3](https://github.com/dblock/swift-package-release/pull/3): Added a reusable release workflow and released this package with it - [@dblock](https://github.com/dblock).
- [#4](https://github.com/dblock/swift-package-release/pull/4): Split the user documentation into commands, changelog, and configuration pages - [@dblock](https://github.com/dblock).
- [#6](https://github.com/dblock/swift-package-release/pull/6): Added benchmarks for the changelog, tag, reference, and release check phases - [@dblock](https://github.com/dblock).
- [#7](https://github.com/dblock/swift-package-release/pull/7): Added a logo - [@dblock](https://github.com/dblock).
- [#8](https://github.com/dblock/swift-package-release/pull/8): Added the `destinations` option, with the `github` and `swift-package-index` destinations, and `spr index` - [@dblock](https://github.com/dblock).
