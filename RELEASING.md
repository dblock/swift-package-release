# Releasing

Nothing in this repository authorizes publishing. Releasing, tagging, and creating a GitHub Release need the maintainer's explicit authorization each time.

## Releasing This Package

This package releases itself with `spr`. The version lives in the git tag, in `toolVersion` in `Sources/SwiftPackageRelease/ToolVersion.swift`, and in the `## <version> (Next)` heading of the [CHANGELOG](CHANGELOG.md), and `spr.json` keeps them in step.

1. Check that `master` is green and the changelog lists everything that changed, with the version that should be released in the heading.
2. Run the `Release This Package` workflow from the Actions tab on `master`, or `gh workflow run self-release.yml`. Give `bump` as `major`, `minor`, `patch`, or an exact version only to override the heading.
3. The workflow builds `spr` from the commit it runs on, then follows the sequence in [DESIGN](DESIGN.md): it dates the changelog, runs `scripts/validate-package`, commits "Release X.Y.Z", tags it, pushes the branch and the tag together, creates the GitHub Release, and starts the next patch version.
4. Check that the tag exists on GitHub and points at the release commit, that the GitHub Release lists the changelog entries, that `master` ends with the "Preparing next development iteration" commit, and that a package that depends on the tag resolves it.

The workflow pushes straight to `master`. The branch ruleset forbids force pushes and deletion, and has no pull request requirement for this reason, so every writer can push directly. Ordinary development still goes through pull requests.

To try a release without changing anything, run `swift run spr release --dry-run` from a clean checkout of `master` at the tip of `origin`.

## Workflow Setup

The `release` job runs in the `release` environment. Limit that environment to the default branch in the repository's settings, without required reviewers unless wanted. `spr` needs no secrets, since Swift Package Manager has no registry, and the job uses the workflow's `GITHUB_TOKEN` with `contents: write`. Setting up the environment is a repository setting that needs the maintainer's authorization.

## Releasing Another Package

Call the reusable workflow from a manually dispatched workflow in the package, and add a `spr.json` if other files carry the version, as README describes.

```yaml
name: Release
on:
  workflow_dispatch:
    inputs:
      bump:
        description: major, minor, patch, or an exact version. Empty uses the version in the changelog heading.
        default: ''
permissions:
  contents: write
jobs:
  release:
    uses: dblock/swift-package-release/.github/workflows/release.yml@master
    with:
      bump: ${{ inputs.bump }}
      spr-ref: master
```

Pin both the workflow and `spr-ref` to a release tag of this repository once one exists. The job refuses to run unless it was dispatched on the default branch.

## Recovery

`spr` never moves or deletes a tag. If a release stops after the push, read the last line it printed, check what exists on the remote, and finish only the missing steps by hand.

- **No tag on the remote.** Nothing was published. Fix the cause and run the release again. If the release commit was made locally but not pushed, reset to `origin/master` first.
- **Tag pushed, no GitHub Release.** Create it with `gh release create <tag> --verify-tag --notes-file <notes>`, using the dated changelog entries for the notes.
- **Release created, no next development commit.** Add the next `## <version> (Next)` section with a `- Your contribution here.` line, set the version references, and push.
