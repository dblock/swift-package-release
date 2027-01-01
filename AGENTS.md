# Working on swift-package-release

Read [CONTRIBUTING](CONTRIBUTING.md), [DESIGN](DESIGN.md), and the [common design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md) before changing anything.

## Purpose and Non-goals

`spr` releases a Swift package: changelog, version references, commit, project-built release assets, tag, push, GitHub Release, verification. It is not a package registry client, a build system, or a CocoaPods publisher. Its one registry client pushes container images that the project built, through the OCI distribution API, for the `container` destination. See DESIGN for the full list of non-goals.

## Layout

- `Sources/SwiftPackageRelease` is the library with all behavior, and `Sources/spr` is a thin command line wrapper.
- `Sources/SwiftPackageReleaseTesting` holds the simulated services for consumers' tests, and uses only the public API.
- `Tests/SwiftPackageReleaseTests` holds Swift Testing tests that run real Git against temporary repositories, and `ExecutableTests` run the built `spr` from `.build/debug`.
- `spr.json` configures releases of this repository itself. `scripts/validate-package` builds the release binary and releases a throwaway package with it.
- Supported toolchains are Swift 6.0 and newer on macOS and Linux. Use only Foundation, Git, the GitHub CLI, `unzip` for artifact downloads, `gzip` to read compressed container images, and `swift package` to generate an SBOM; do not add third-party dependencies without discussing it.

## Documentation

README holds installation and the smallest working release. The pages in `docs/` describe behavior users must predict, and must match the code. Change them with the behavior. Keep DESIGN to what differs from the common design and why.

## Invariants

- Release side effects happen only after every check has passed, in the order [DESIGN](DESIGN.md#release-sequence) documents, and never from a dry run, which prepares the release in a temporary worktree that it removes. `failure-command` is the exception: it runs when a check fails too. The tool never moves a tag, except the floating tags that `floating-tags` lists, which only move forward and are pushed with a lease. It deletes one only for a channel's `keep`, which removes old builds of that prerelease channel, and for a tag of its own that no push sent to the remote. A rerun finishes a pushed release from what exists, and saves no state.
- Follow the common [public parameter rules](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#public-parameters): no true/false switches in workflow inputs, `spr.json` keys, `spr` flags, or documented outputs, except `dry-run`.
- Registry credentials go only to the registry and its HTTPS token service, and never into errors or output. A published version tag is never replaced, and `latest` and `major.minor` never move to an older version.
- Keep Swift 6.0 compatibility. Do not use the value that `#expect(throws:)` returns in Swift 6.1 and later; use `thrownError` from the test support file.
- Git and the GitHub CLI are called through the injectable command runner, never directly with `Process` elsewhere.
- Tests never leave the machine or touch the real GitHub, a registry, or the checkout under test. Use temporary repositories, a local bare remote, and the loopback HTTP server in the tests.
- Never tag, push a tag, create a GitHub Release, or change the version of this repository without the maintainer's authorization.
- Follow the [GitHub Actions](https://github.com/dblock/releases-as-code/blob/master/CONVENTIONS.md#github-actions) convention: workflows name each action by its full version tag, and `.github/workflows/actions.lock` locks it to a commit. `action.yml` keeps a full commit SHA with a trailing version comment. A workflow runs this repository's action as `$/`, never `./`, so the lockfile covers the actions it uses. Run `gh actions-lock` after adding a workflow or an action, and never edit the lockfile by hand.

## Releases

`.github/workflows/release.yml` is the reusable release workflow and `self-release.yml` releases this package with it. The workflow releases the branch it was dispatched on, and `spr` allows only the default branch unless `branches` in `spr.json` lists others. This repository lists none, so its releases run on `master` and push to it directly. Do not dispatch, tag, or create a release without the maintainer's authorization. Do not store a personal access token for the Swift Package Index step. Swift has no trusted publishing, and `spr` prints a prefilled link for the one-time listing instead. See [RELEASING](RELEASING.md).

## Benchmarks

`Benchmarks/` is a separate package so the library stays free of dependencies. Keep it building when the public API changes, keep each benchmark's result check, and report measured before and after numbers for performance changes. See CONTRIBUTING.

## Artwork

Edit `scripts/generate-logo.swift` and regenerate `assets/logo.svg` instead of editing the SVG by hand. See DESIGN.

## Validation

Run `swift test` and `npm run lint`, and `swift build -c release` when packaging changes. Add behavior tests for every change, including errors and edge cases, and inspect coverage with `swift test --enable-code-coverage`.

## Workflow

Follow the branch, stacked PR, rebase-merge, force-with-lease, and changelog rules in CONTRIBUTING. `master` has no pull request requirement so that release automation can push to it; ordinary development still uses PRs.

## Prohibited Shortcuts

- No skipped or weakened tests to make CI pass, and no broad suppressions of lint or spelling.
- No hand-edited release tags, and no real registry or release in tests.

## Sibling Projects

This is one of several [Releases as Code](https://code.dblock.org/2026/11/12/releases-as-code.html) libraries, whose features we keep uniform. Before you add, change or remove a feature, or fix a bug the others may share, read and follow <https://raw.githubusercontent.com/dblock/releases-as-code/master/CONVENTIONS.md>. If you cannot read it, tell the user.
