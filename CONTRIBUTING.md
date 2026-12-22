# Contributing

## Setup and Validation

Requirements are Swift 6.0 or newer, Git, and Node.js 22.13 or newer for documentation lint. On macOS, install Xcode or the Swift toolchain from [swift.org](https://www.swift.org/install/).

```sh
swift build
swift test
swift test --enable-code-coverage
npm ci
npm run lint
swift build -c release
```

`npm run lint` checks Swift formatting with `swift format lint --strict`, and Markdown structure, links, title-case headings, one-line paragraphs, and spelling with ESLint. Add reviewed words to `.spellcheck.txt`, one per line, instead of disabling the check.

Coverage is reported to Coveralls from the macOS Test job. Aim for close to 100 percent of the library, and report remaining gaps with reasons instead of adding trivial assertions.

## Tests

Tests live in `Tests/SwiftPackageReleaseTests` and use Swift Testing. `ExecutableTests` run the built `.build/debug/spr`, which `swift test` builds. Release tests run real `git` against temporary repositories with a local bare remote, so they exercise commits, tags, and pushes. The GitHub host is replaced by a recording fake, HTTP tests use a server on 127.0.0.1, and no test leaves the machine or uses a real registry. Use `example.com` addresses in fixtures.

## Benchmarks

Benchmarks live in `Benchmarks/`, a separate package that uses [package-benchmark](https://github.com/ordo-one/package-benchmark), so the main package keeps no dependencies. They need Swift 6.3 or newer.

```sh
scripts/benchmark run
SPR_BENCHMARK_QUICK=1 scripts/benchmark run
```

The full run measures changelog rewriting, version tag scanning, reference updates, and the release checks of a real checkout, with 100, 1,000, and 5,000 items each. The quick profile skips 5,000. Inputs are generated from a fixed seed, and every benchmark checks its result in `setup` before it is timed. The `Benchmarks` workflow runs the quick profile on demand and posts it to the job summary without thresholds, since shared runners vary. Report before and after numbers from the same machine for performance changes.

## Pull Requests

- Branch from `master` as `<github-login>/<topic>`, and keep each PR to one coherent commit that describes its own change.
- Stack dependent work: each PR branches from and targets the PR below it, and the stack is registered with `gh stack link`.
- Merge with a rebase merge only, never a squash or merge commit.
- Update history on your own topic branches with `git push --force-with-lease=refs/heads/<branch>:<sha>`, never a plain force and never on `master`.
- After merging, fetch with pruning, remove the merged branches and clean worktrees, and run `git worktree prune`.
- Run `swift test` and `npm run lint` before pushing. Danger is not used here.
- Follow the [common design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md), and record in [DESIGN](DESIGN.md) only where `spr` differs and why.
- Add a [CHANGELOG](CHANGELOG.md) entry for features, improvements, and fixes, linked to the PR and your GitHub account, above the final placeholder line.
- Update README, DESIGN, and the pages in `docs/` when behavior changes.
- `master` has a ruleset that forbids force pushes and deletion but has no pull request requirement, so release automation can push to it. Ordinary development still goes through PRs.
- AI-assisted commits carry a co-author trailer, and AI-authored PR descriptions and comments say that an AI wrote them on behalf of the maintainer.
- PRs that change what a person sees, such as command output, include screenshots or a recording.

See [RELEASING](RELEASING.md) for releases. Publishing, tags, and releases need the maintainer's explicit authorization.
