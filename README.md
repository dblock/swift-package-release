<img src="assets/logo.svg" alt="A parcel with an arrow lifting off, the swift-package-release logo" width="160">

# Swift Package Release

[![Test](https://github.com/dblock/swift-package-release/actions/workflows/test.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/test.yml) [![Lint](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml) [![Package](https://github.com/dblock/swift-package-release/actions/workflows/package.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/package.yml) [![Coverage Status](https://coveralls.io/repos/github/dblock/swift-package-release/badge.svg?branch=master)](https://coveralls.io/github/dblock/swift-package-release?branch=master)

**Release your Swift package from GitHub Actions without maintaining custom release scripts.**

Implements [Releases as Code](https://code.dblock.org/2026/11/12/releases-as-code.html) for Swift packages. Swift Package Manager has no registry, so a release is a Git tag. From a clean, validated checkout, `spr`:

- dates the changelog and updates version references,
- commits, tags, and pushes,
- creates the GitHub Release,
- verifies the result, and checks that consumers can resolve the tag.

See also [npm-package-release](https://github.com/dblock/npm-package-release), [ruby-gem-release](https://github.com/dblock/ruby-gem-release), [rust-crate-release](https://github.com/dblock/rust-crate-release), [nuget-package-release](https://github.com/dblock/nuget-package-release), and the [shared conventions and feature map](https://github.com/dblock/releases-as-code).

## Installation

There is no prebuilt binary yet. Build `spr` from a checkout with `swift build -c release`, and run `.build/release/spr`. It needs Git, and the [GitHub CLI](https://cli.github.com) for GitHub Releases.

## Usage

From a clean checkout of your default branch, at the tip of its remote, with a `CHANGELOG.md` that starts like this, release in two steps.

```markdown
# Changelog

## 1.3.0 (Next)

- Added a thing.
- Your contribution here.
```

1. Prepare and check the release without publishing it, and print its notes.

   ```sh
   spr release --dry-run
   ```

   ```text
   Releasing 1.3.0 as tag 1.3.0 from master, after 1.2.0.
   Verified push access to master.
   Updated CHANGELOG.md.
   Dry run: nothing was changed.
   - Added a thing.
   ```

2. Release it.

   ```sh
   spr release
   ```

   ```text
   Releasing 1.3.0 as tag 1.3.0 from master, after 1.2.0.
   Verified push access to master.
   Updated CHANGELOG.md.
   Committed 8fed32d and tagged 1.3.0.
   Pushed master and 1.3.0 to origin.
   Created the GitHub Release 1.3.0.
   Started 1.3.1.
   Verified the tag, the branch, and the GitHub Release.
   Released 1.3.0.
   ```

The changelog now has a dated `## 1.3.0` section and an empty `## 1.3.1 (Next)` one, `1.3.0` is tagged and pushed, and a GitHub Release lists the entries.

To publish GitHub's generated release notes instead of keeping a changelog, see [GitHub Release Notes](docs/changelog.md#github-release-notes).

For a complete project that releases this way from GitHub Actions, see [ARTiledImageView](https://github.com/dblock/ARTiledImageView): its [release workflow](https://github.com/dblock/ARTiledImageView/blob/master/.github/workflows/release.yml), [`spr.json`](https://github.com/dblock/ARTiledImageView/blob/master/spr.json), and [RELEASING](https://github.com/dblock/ARTiledImageView/blob/master/RELEASING.md).

## Features

- [Changelogs](docs/changelog.md) in Keep a Changelog, Intridea, or GitHub release notes format become the notes of the release.
- [Dry Runs](docs/commands.md#dry-run) prepare, validate, and build a release without publishing it. From 0.4.0, a tag-only release or a channel build can [release the commit](RELEASING.md#release-an-earlier-commit) that a dry run checked.
- [Release Approval](RELEASING.md#require-approval-for-a-release) waits for a reviewer. From 0.4.0, it can hold releases but not dry runs.
- [Preflight](docs/commands.md#preflight) runs only the checks of a release, including the [repository rules](docs/commands.md#repository-rules) that would reject its push.
- [Recovery](RELEASING.md#recovery) finishes a release that stopped, and [creates only what is missing](docs/commands.md#safe-rerun).
- [Version and Release References](docs/configuration.md#references) keep the version in other files current. From 0.4.0, a glob such as `**/package.json` can name many files.
- [Markdown Section Editing](docs/markdown.md) changes one section of a Markdown file from Swift, and leaves the rest alone.
- [Next Development Version](docs/changelog.md#what-changes-in-a-release) starts after a release, unless you [disable it](docs/configuration.md#other-options).
- [Releases Through Tags and Pull Requests](docs/configuration.md#releases-through-pull-requests) do not push to the release branch. From 0.4.0, a release can open a pull request with its version and changelog, or push [only its tag](docs/configuration.md#tag-only-releases), also [on the source commit](docs/configuration.md#tag-on-the-source-commit).
- [Floating Tags](docs/commands.md#floating-tags), such as `v1` and `v1.2`, follow the latest release.
- [Semantic Releases](docs/configuration.md#semantic-workflow) choose versions from commit messages.
- [Maintenance Branches](docs/configuration.md#maintenance-branches) release [patches of older versions](RELEASING.md#releasing-a-patch-from-a-maintenance-branch).
- [Prerelease Versions](docs/commands.md#prereleases), such as `1.3.0-rc.1`, reach only consumers that ask for one.
- [Prerelease Channels](docs/commands.md#prerelease-channels) publish a build of each commit, by hand or [after CI passes](RELEASING.md#prerelease-channels), and consumers can [follow them](docs/commands.md#using-prerelease-builds).
- [GitHub-Only Releases](docs/configuration.md#destinations) are the default, with a Git tag and a GitHub Release.
- [Swift Package Index](docs/configuration.md#swift-package-index) listing is checked at the end of a release if you choose, and [requested](docs/commands.md#index) when there is none.
- [Release Assets](docs/configuration.md#release-assets), such as an XCFramework archive or command line binaries, are built, checked, and attached to the GitHub Release.
- [Files Built Elsewhere](docs/configuration.md#downloads), in [other jobs](RELEASING.md#releasing-files-built-by-other-jobs), in earlier releases, or on the web, become release assets too.
- [Container Images](docs/configuration.md#container-images) publish to registries with a release, or [after it](docs/commands.md#containers) when a registry failed.
- [Build Provenance](RELEASING.md#attesting-release-assets-and-images) signs release assets, and container images from 0.4.0.
- [SBOMs](docs/configuration.md#sbom) list what is in a release. From 0.4.0, `spr` attaches [your own](docs/configuration.md#sbom-of-the-project) to the GitHub Release, and can [sign it](RELEASING.md#attesting-an-sbom) for every asset and image. With Swift 6.4 or later, it can also [generate one](docs/configuration.md#generated-sbom) of the Swift packages, the [container images](docs/configuration.md#images-in-a-generated-sbom), and the packages of their operating system, and [include files of yours](docs/configuration.md#include-your-own-files) for the rest, such as npm packages.
- [Verification](docs/hooks.md#steps-and-order) checks the tag, the branch, and the GitHub Release at the end of a release. The GitHub CLI [checks the signatures](RELEASING.md#attesting-release-assets-and-images).
- [Hooks and Project Commands](docs/hooks.md) run your Swift code around the release steps, your [validation](docs/configuration.md#validation) before the release commit, and [callbacks](docs/configuration.md#callbacks) after success or failure.
- [Testing a Release](docs/testing.md) runs your release setup on a throwaway project, and publishes nothing.
- [Pinned Runners and Containers](RELEASING.md#running-in-a-container) replace the default runner of the [reusable workflow](RELEASING.md#releasing-another-package).
- [Custom Jobs](RELEASING.md#using-the-composite-action) release with the composite action, after steps of your own.

## Documentation

- [Commands](docs/commands.md): releasing, dry runs, reruns, prereleases, and the other `spr` commands.
- [Configuration](docs/configuration.md): every `spr.json` key.
- SBOMs, from 0.4.0: [attach your own or generate one](docs/configuration.md#sbom), [sign it](RELEASING.md#attesting-an-sbom), and [verify it](RELEASING.md#attesting-an-sbom).
- [Changelog](docs/changelog.md): the changelog formats and GitHub's generated notes.
- [Releasing](RELEASING.md): releasing from GitHub Actions, and recovering a release that stopped.
- [Lifecycle Hooks](docs/hooks.md): running code around the release steps.
- [Testing Your Release Setup](docs/testing.md): releasing a throwaway project from your tests.
- [Updating Markdown Sections](docs/markdown.md): editing one section of a Markdown file from Swift.
- [Upgrading](UPGRADING.md): changes needed to move to a new release.

## Contributing

See [Contributing](CONTRIBUTING.md), [Design](DESIGN.md), [Releasing](RELEASING.md), [Upgrading](UPGRADING.md), [Security](SECURITY.md), [Agent Instructions](AGENTS.md), and the [Changelog](CHANGELOG.md).

## License

Distributed under the [MIT License](LICENSE).
