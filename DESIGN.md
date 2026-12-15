# Design

## Purpose and Scope

`spr` releases a Swift package from a clean checkout. It is the Swift sibling of [ruby-gem-release](https://github.com/dblock/ruby-gem-release) and [npm-package-release](https://github.com/dblock/npm-package-release), and follows the release sequence of the latter.

Swift Package Manager resolves versions from Git tags and has no registry, so there is nothing to upload. A release is a changelog edit, a commit, a tag, a push, and a GitHub Release, with an optional binary artifact. CocoaPods trunk is read-only, so `spr` never pushes a podspec; a podspec is only a file whose version `spr` keeps in step.

## Non-goals

- Publishing to CocoaPods trunk or any registry.
- Pre-release versions, build metadata, and per-package versions in one repository.
- Signing and notarization of binaries.
- Replacing a build system. `spr` runs the build commands a project configures.

## Planned Shape

- A Swift library, `SwiftPackageRelease`, with the release steps, and a command line tool, `spr`, over it.
- No third-party dependencies, only Foundation, Git, and the GitHub CLI.
- A data-only `spr.json` for the changelog path, version references, and build commands.
- The same workflow locally and in a reusable GitHub Actions workflow.
