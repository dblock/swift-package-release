# swift-package-release

[![Test](https://github.com/dblock/swift-package-release/actions/workflows/test.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/test.yml) [![Lint](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml) [![Package](https://github.com/dblock/swift-package-release/actions/workflows/package.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/package.yml) [![Coverage Status](https://coveralls.io/repos/github/dblock/swift-package-release/badge.svg?branch=master)](https://coveralls.io/github/dblock/swift-package-release?branch=master)

Release Swift packages from a GitHub workflow. `spr` dates the changelog, updates version references, commits, tags, pushes, creates the GitHub Release, and verifies the result, the same way [ruby-gem-release](https://github.com/dblock/ruby-gem-release) and [npm-package-release](https://github.com/dblock/npm-package-release) do for gems and npm packages.

Swift Package Manager has no registry, so a release is a Git tag. `spr` makes that tag from a clean, validated checkout and checks that consumers can resolve it.

## Installation

Not published yet. Build it from a checkout with `swift build -c release`, and run `.build/release/spr`. It needs Git, and the [GitHub CLI](https://cli.github.com) for GitHub Releases.

## Usage

Keep a `CHANGELOG.md` with an unreleased section at the top. Either style works.

```markdown
# Changelog

## 1.3.0 (Next)

- Added a thing.
- Your contribution here.
```

From a clean checkout of your default branch, at the tip of its remote, check the release and print its notes.

```sh
spr release --dry-run
```

```text
Releasing 1.3.0 as tag 1.3.0 from master, after 1.2.0.
Dry run: nothing was changed.
- Added a thing.
```

Then release it.

```sh
spr release
```

```text
Releasing 1.3.0 as tag 1.3.0 from master, after 1.2.0.
Updated CHANGELOG.md.
Committed 8fed32d and tagged 1.3.0.
Pushed master and 1.3.0 to origin.
Created the GitHub Release 1.3.0.
Started 1.3.1.
Verified the tag, the branch, and the GitHub Release.
Released 1.3.0.
```

The heading names the version. With a plain `## Next` heading, or to override the heading, give `major`, `minor`, `patch`, or an exact version, such as `spr release minor` or `spr release 2.0.0`. `spr version` prints the latest released version, and `--date YYYY/MM/DD` and `--directory PATH` override today and the current directory.

## Configuration

`spr` needs no configuration for a package that keeps its version in Git tags. To keep other files in step, add a `spr.json` to the package root. Every key is optional, and unknown keys are rejected.

```json
{
  "versionReferences": [{ "file": "ARTiledImageView.podspec", "pattern": "s\\.version\\s*=\\s*'([^']+)'" }],
  "releaseReferences": [{ "file": "README.md", "pattern": "from: \"([^\"]+)\"" }],
  "validate": [["swift", "test"]]
}
```

- `versionReferences` are files that hold the current version. They are set to the release version in the release commit and to the next patch version afterwards.
- `releaseReferences` are files that point at the latest release, such as an installation snippet. They are set to the release version only.
- Each reference is a regular expression with exactly one capture group, which is replaced in every match. A pattern that matches nothing stops the release.
- `validate` is a list of commands, each an array of arguments, run after the files are updated and before anything is committed. If one fails, the files are put back.
- `changelog` is the changelog path, `CHANGELOG.md` by default. `tagPrefix` is prepended to the tag, empty by default. `remote` is `origin` by default, and `branch` is the remote's default branch. `githubRelease` is true by default, and creates a GitHub Release with the changelog entries as its notes.

## Releasing From GitHub Actions

Call the reusable workflow from a manually dispatched workflow, so releases run from a clean checkout with a bot identity. See [RELEASING](RELEASING.md) for a complete example and for recovering a release that stopped part way.

## Contributing

See [CONTRIBUTING](CONTRIBUTING.md), [DESIGN](DESIGN.md), [RELEASING](RELEASING.md), [SECURITY](SECURITY.md), and the [CHANGELOG](CHANGELOG.md).

## License

MIT, see [LICENSE](LICENSE).
