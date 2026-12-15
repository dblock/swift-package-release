# swift-package-release

[![Test](https://github.com/dblock/swift-package-release/actions/workflows/test.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/test.yml) [![Lint](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/lint.yml) [![Package](https://github.com/dblock/swift-package-release/actions/workflows/package.yml/badge.svg)](https://github.com/dblock/swift-package-release/actions/workflows/package.yml) [![Coverage Status](https://coveralls.io/repos/github/dblock/swift-package-release/badge.svg?branch=master)](https://coveralls.io/github/dblock/swift-package-release?branch=master)

Release Swift packages from a GitHub workflow. `spr` dates the changelog, updates version references, commits, tags, pushes, creates the GitHub Release, and verifies the result, the same way [ruby-gem-release](https://github.com/dblock/ruby-gem-release) and [npm-package-release](https://github.com/dblock/npm-package-release) do for gems and npm packages.

Swift Package Manager has no registry, so a release is a Git tag. `spr` makes that tag from a clean, validated checkout and checks that consumers can resolve it.

## Installation

Not published yet. Build it from a checkout with `swift build -c release`.

## Usage

Not implemented yet. See [DESIGN](DESIGN.md) for the planned behavior.

## Contributing

See [CONTRIBUTING](CONTRIBUTING.md), [DESIGN](DESIGN.md), [RELEASING](RELEASING.md), [SECURITY](SECURITY.md), and the [CHANGELOG](CHANGELOG.md).

## License

MIT, see [LICENSE](LICENSE).
