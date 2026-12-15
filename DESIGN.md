# Design

## Purpose and Scope

`spr` releases a Swift package from a clean checkout. It is the Swift sibling of [ruby-gem-release](https://github.com/dblock/ruby-gem-release) and [npm-package-release](https://github.com/dblock/npm-package-release), and follows the release sequence of the latter. README and the pages in `docs/` describe how to use it, the changelog styles, and `spr.json`.

Swift Package Manager resolves versions from Git tags and has no registry, so there is nothing to upload. A release is a changelog edit, a commit, a tag, a push, and a GitHub Release. CocoaPods trunk is read-only, so `spr` never pushes a podspec. A podspec is a file whose version a reference keeps in step.

## Non-goals

- Publishing to CocoaPods trunk or any registry.
- Pre-release versions, build metadata, and per-package versions in one repository.
- Building or signing binary artifacts. Run those in a `validate` command or a workflow.
- Replacing a build system.

## Shape

- A Swift library, `SwiftPackageRelease`, holds all behavior, and the `spr` executable only passes the arguments and the output streams to it.
- No third-party dependencies, only Foundation, Git, and the GitHub CLI. The command line is small enough not to need an argument parser.
- Git and `gh` run through one injectable command runner, so tests substitute a failing or recording runner and everything else runs real Git against a local bare remote.
- The GitHub Release goes through a `ReleaseHost` protocol, so another host could be added without touching the workflow.

## Benchmarks

Benchmarks use [package-benchmark](https://github.com/ordo-one/package-benchmark) in a nested `Benchmarks/` package, instead of timers in the tests, so the library keeps no dependencies and the results carry allocation counts and percentiles. They measure the pure phases separately, the changelog rewrite, the tag scan, and the reference update, and the release checks end to end against a real checkout, because the checks run several Git commands and dominate a real release.

## Release Sequence

1. **Plan.** Without side effects, check that the changelog has entries, the checkout is clean, it is on the release branch at the tip of the remote, the tag is free locally and remotely, the version is greater than every version tag, and every reference pattern matches. A dry run stops here.
2. **Prepare.** Date the changelog section, set the references, and run the `validate` commands. If anything fails, restore the files, since nothing has been committed.
3. **Commit and tag.** Commit only the files `spr` changed as "Release X.Y.Z", and tag that commit.
4. **Push.** Push the branch and the tag in one atomic push, so the remote has both or neither.
5. **Announce.** Create the GitHub Release with the changelog entries as its notes. The tag is already on the remote, so `gh release create --verify-tag` never creates one.
6. **Start the next version.** Add a new unreleased section, set the version references to the next patch version, commit, and push.
7. **Verify.** Check that the remote tag points at the release commit, the remote branch is at the next development commit, and the GitHub Release exists.

Failures after the push say so and point to RELEASING, since the release is public and the tool never moves or deletes a tag.

## Choices

- **The latest release is the highest semantic version tag**, not the newest tag or a version in a file, because tags are what Swift Package Manager resolves. Tags that are not exactly `MAJOR.MINOR.PATCH` after the prefix are ignored.
- **The changelog heading may name the version.** `## 1.3.0 (Next)` records the intended version as contributors work, and `## Next` leaves it to the release command. Both keep a `- Your contribution here.` placeholder, which is removed from the release and restored in the next section.
- **References are regular expressions with one capture group**, not templates, so a podspec, a README snippet, and a Swift constant are handled the same way, and a pattern that matches nothing is an error instead of a silent skip.
- **The next version is always a patch.** `spr` does not guess whether the next release is a feature, so a contributor who adds one renames the heading.
- **Dates are written `YYYY/MM/DD`** in the local time zone of the machine that runs the release.
