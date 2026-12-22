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

To publish GitHub's generated release notes, which list the merged pull requests, instead of keeping a changelog, set `"changelogFormat": "github-release-notes"` in `spr.json` and give the version, as in `spr release minor`. See [GitHub Release Notes](docs/changelog.md#github-release-notes).

For a complete project that releases this way from GitHub Actions, see [ARTiledImageView](https://github.com/dblock/ARTiledImageView): its [release workflow](https://github.com/dblock/ARTiledImageView/blob/master/.github/workflows/release.yml), [`spr.json`](https://github.com/dblock/ARTiledImageView/blob/master/spr.json), and [RELEASING](https://github.com/dblock/ARTiledImageView/blob/master/RELEASING.md).

## Extending the Workflow

To run Swift code around the release steps, make an executable that hands [lifecycle hooks](docs/hooks.md) to the `SwiftPackageRelease` library. To edit other Markdown in them, see [Updating Markdown Sections](docs/markdown.md). To [test your release setup](docs/testing.md) without publishing, use the `SwiftPackageReleaseTesting` library.

## Documentation

- [Commands](docs/commands.md) covers `spr release`, `spr preflight`, `spr containers`, `spr version`, `spr index`, the version argument, and the checks that stop a release.
- [Changelog](docs/changelog.md) covers the Intridea and Keep a Changelog formats, what `spr` rewrites, and GitHub's generated release notes.
- [Configuration](docs/configuration.md) covers `spr.json`: version references, validation commands, release assets and downloads, maintenance branches, container images, the Swift Package Index step, and the other options.
- [Lifecycle Hooks](docs/hooks.md) covers running code around the release steps.
- [Testing Your Release Setup](docs/testing.md) covers releasing a throwaway project from your tests.
- [RELEASING](RELEASING.md) covers releasing from GitHub Actions, with the reusable workflow or the composite action, and recovering a release that stopped part way.
- [Updating Markdown Sections](docs/markdown.md) covers editing one section of a Markdown file from Swift.

## Contributing

See [Contributing](CONTRIBUTING.md), [Design](DESIGN.md), [Releasing](RELEASING.md), [Security](SECURITY.md), [Agent Instructions](AGENTS.md), and the [Changelog](CHANGELOG.md).

## License

Distributed under the [MIT License](LICENSE).
