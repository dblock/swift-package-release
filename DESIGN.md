# Design

`spr` follows the [design that the Releases as Code libraries share](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md). This page holds only what is particular to Swift packages. README and the pages in `docs/` describe how to use it.

## Purpose and Scope

Swift Package Manager resolves versions from Git tags and has no registry, so there is no package to upload. A release is a changelog edit, a commit, a tag, a push, and a GitHub Release. Files that the project builds, such as an XCFramework archive for a binary target, can be attached to that GitHub Release. CocoaPods trunk is read-only, so `spr` never pushes a podspec. A podspec is a file whose version a reference keeps in step.

## Non-goals

- Publishing to CocoaPods trunk or any package registry. Container images are the one thing pushed to a registry, and only images the project built.
- Building, converting, or running container images.
- Build metadata and per-package versions in one repository.
- Building binary artifacts. The project builds them, in its `package-command` or in other workflow jobs.
- Code signing binary artifacts.
- Replacing a build system.

## Shape

- A Swift library, `SwiftPackageRelease`, holds all behavior, and the `spr` executable only passes the arguments and the output streams to it.
- No third-party dependencies, only Foundation, Git, the GitHub CLI, `unzip` for artifact downloads, `gzip` to read compressed container images, and `swift package` to generate an SBOM. The command line is small enough not to need an argument parser.
- Git and `gh` run through one injectable command runner, so tests substitute a failing or recording runner and everything else runs real Git against a local bare remote.
- A release is a tag plus a list of `destinations`, `github`, `swift-package-index`, and `container`, so a new place to publish is one more name.
- The GitHub Release goes through a `ReleaseHost` protocol, images through `ContainerPublishing`, the index through `PackageIndex`, and downloads through `Fetcher`, so tests and other hosts can replace them.
- Generated notes go through a `ReleaseNotesProvider` protocol, which gets the version, the new tag, the source commit, and the previous tag. The workflow does not know that GitHub writes them, so another generator can be one more provider.

## Release Sequence

This is the Swift form of the [release order](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-order). The tag is the publication, so there is no registry upload and no preserved workflow artifact.

1. **Plan.** Run every check without side effects, including push access and repository rules. Generated notes are asked for here, once in each run. `spr preflight` is this step alone, plus a look for the version tag in each registry of the `container` destination.
2. **Prepare and commit.** Date the changelog, set the references, run `validation`, and commit only the changed files. When nothing changed, the checked out commit is the release commit. When `tag-updates` is `none`, it always is, and a change stops the release.
3. **Assets.** Run `download`, then `package-command`, on the release commit. Copy the matching files with their inventory, check the copies, check the images against each registry, and attest the files and images when asked. A failure here undoes the release commit.
4. **Tag and push.** The assets are checked and attested before the tag exists. The branch and tag go in one atomic push, or only the tag when `branch-updates` is `pull-request` or `none`. A push that sends nothing undoes both.
5. **GitHub Release.** Create it, attach the assets with the inventory last, and move the floating tags.
6. **Next version.** Skipped without a changelog or version reference, or when `next-version` is `disabled`, as it is when `branch-updates` is `none`.
7. **Verify.** Check the remote tag, the remote branch unless only the tag was pushed, and the GitHub Release.
8. **Container images.** Publish them.
9. **Release pull request.** Open it, with `branch-updates` as `pull-request`. The next version is committed but not pushed until then.
10. **Package index.** Runs last, since the release is already public and its problems are only warnings.
11. **Callbacks.** `success-command`, or `failure-command` when any step failed.

A [prerelease channel](docs/commands.md#prerelease-channels) build has no next version, and pushes only its tag. A [dry run](docs/commands.md#dry-run) runs steps 2 and 3, without attesting, in a temporary worktree with an unsigned commit, since Swift projects build from the files of a checkout and nothing there may leak into a later release.

## Where Swift Differs

- **No version file.** The version comes from the argument or the changelog heading, and the latest release is the highest version tag in the history of the branch, because tags are what Swift Package Manager resolves.
- **No trusted publishing and no registry credential.** The [Swift Package Index](docs/configuration.md#swift-package-index) only lists repositories and discovers versions from their tags. The equivalent step is a one-time request to list the package, then a status report. Listing is a public issue on another project's repository, so it is opt-in.
- **No state and no recovery artifacts.** A [rerun](docs/commands.md#safe-rerun) reads the tags, the GitHub Release, and the files, and rebuilds assets from the tagged commit. It creates a missing GitHub Release, and corrects the prerelease and latest flags of an existing one. It never takes the latest mark from another package of the repository, and on a maintenance branch takes it away only for a later release. Every run downloads `download` files again, into empty directories.
- **The tag always keeps the notes.** The annotated tag's message holds them for every release, not only generated ones, so a rerun on another runner publishes the same text.
- **Releases through tags and pull requests.** The version of a tag-only release is always an argument, since there is no version file. The release commit is made on a detached `HEAD`, and `spr` checks out the branch again. The host says whether the pull request of the last release was merged, also after a squash. The base name or the merge commit in the branch tells that it was merged there, since a branch can be renamed or cut later. A new release from an older commit also needs the changelog section of the last release there, so that no entry is published twice. With `push`, the release commit and the tag are pushed together, so a branch rule that preflight could not read stops the release before publication.
- **Queues.** Channel builds after CI queue apart from releases, in one queue for all channels, since a workflow expression cannot read the channel of an exact version, but a dispatched one shares the release queue. CI builds run on any release branch that `spr` accepts.
- **Names.** There is no `prepare` or `verify` command and no `config` input.

## Choices

- **References are regular expressions with one capture group**, not templates, so a podspec, a README snippet, and a Swift constant are handled the same way.
- **Prereleases bump from the highest final release.** `major`, `minor`, and `patch` then lead to the version a prerelease was for, not past it.
- **Channel builds need no version file.** Without version references the tag points at the tested commit itself. With them, a commit on no branch sets them, and the tag keeps it reachable. Releases ignore channel tags, so a build never becomes the version a release must exceed. A build of an older commit is refused when its version would not be higher than a stable release of the branch, since it would claim to lead to a release that is out. With tag-only releases, every new build of a commit without the last stable release is refused, whatever its version, and a section with a date can name the version too, because the changelog has it before the release. `keep` is opt-in, because deleting a tag breaks a package pinned to it.
- **A new version is compared with the history of its branch**, because a patch to 1.2 need not be greater than 2.0. A shallow clone, which lacks that history, is refused.
- **Floating tags are lightweight**, and one on a commit that `spr` did not release stops the release instead of being moved. Swift Package Manager ignores `v1` but reads `v1.2` as version 1.2.0, so `v1.2` moves only once release 1.2.0 exists, which wins.
- **Attestations come from a workflow step.** GitHub signs attestations only for a step with an OIDC token. Instead of a second command that resumes a release, the workflow runs `spr` in the background, and `spr` waits for the step's outcome through files in a directory, then reads the attestations back with `gh attestation verify`. The assets, the inventory, and the images are attested. The source is not, since Swift Package Manager builds from the tag and there is no package archive. A reusable workflow cannot ask for `id-token: write` and `attestations: write` only when they are used, so it declares none.
- **An SBOM is a document to sign.** `spr` checks only that the SBOM of a project is a document that `actions/attest` can sign, and signs the copy that it attaches. `actions/attest` signs one kind in a step and falls back to build provenance without an SBOM, so the SBOM has a step of its own, and `spr` checks each kind by its type before it tags.
- **Swift Package Manager generates the SBOM**, with a command that came in Swift 6.4, while `spr` supports 6.0. So `spr` asks for the help of the command before anything changes, in an empty package, because an older toolchain would look for a plugin and fetch the dependencies. The command runs with another scratch directory and forced resolved versions, which keeps `.build` and `Package.resolved` out of the checkout.
- **`spr` rewrites the generated SBOM.** The command names the package after its directory and its version after the commit, and marks packages that only tests need as required. So `spr` names the package itself, and keeps the packages that products other than tests reach. It drops the entries for products, whose package URLs are not valid, and the commit of the released package, which is there only when a branch is checked out. The command copies the URLs of dependencies as they are, so `spr` removes their users and passwords. It names a package after the end of its URL, so `spr` refuses a URL with a query, which would put a secret in the name. It also refuses one where a password with a raw `/` cannot be told from the path.
- **`spr` reads the packages of an image itself**, from the image files that it already checks and pushes, so it needs no scanner and no Docker. It applies the layers in order, and keeps only the `os-release` file and the `apk` and `dpkg` databases. These are limited in size, one by one and together, since they stay in memory until the last layer is read. The `apk` database of an image with many packages, such as a full TeX Live, is estimated at up to 14 MiB. So one file can have 64 MiB, which leaves room, and all of them 256 MiB. The other databases, such as RPM, need a library to read, so they stop the release, because a partial list looks complete.
- **The SBOM is never an image**, even when a pattern in `images` matches its name, since it is made after the images.
- **A generated SBOM includes files of the project** for what `spr` cannot find itself. It refuses a file with anything but components and dependencies instead of dropping a part of it, and drops only what describes the file or the machine that wrote it.
- **A generated SBOM needs `assets`**, since a release of the source alone has no files to describe.
- **Downloads need `assets`**, since there is no package archive for them to go into.
- **ZIP files are listed in Swift and extracted with `unzip`.** Foundation cannot inflate on Linux. `spr` reads the central directory itself to refuse unsafe entries before extracting, then checks that `unzip` wrote exactly the listed files.
- **Hashing and globs are plain Swift.** Foundation has no SHA-256 on Linux, and `fnmatch` differs across platforms.
- **A dirty checkout names its `.gitignore` lines.** A package that does not ignore `.build/`, `.swiftpm/`, or `Package.resolved` fails as soon as anything builds it, and the fix is one line.
- **Generated notes use the highest release tag in the history of the source commit as the previous tag**, so later merges and tags cannot change them.
- **The semantic workflow is a value of `workflow`**, not of `changelog-format`, because it chooses the version too. It writes no changelog file, and it rejects `branches`.
- **The tag message is passed to Git verbatim from a file**, so the `#` headings of the notes are not taken for comments.
- **Callbacks are commands, hooks are code.** `spr` reads no code from `spr.json`, and Swift cannot load code at run time, so [hooks](docs/hooks.md) need an executable of the project's own.
- **Testing helpers are a library of their own.** `SwiftPackageReleaseTesting` depends only on the public API and imports no test framework, so it works with Swift Testing and `XCTest`.

## Container Images

`spr` speaks the OCI distribution API itself, so the release job needs no Docker or Podman.

The same images must always give the same digests, since a rerun publishes only what a registry lacks and treats another digest under a version tag as an error. Manifests and the index are written with sorted keys. Uncompressed layers are compressed by a small gzip writer in the library, because `gzip` differs between macOS and Linux and between versions. Compressed layers are pushed as they are. Changing the writer changes the digests, so a version published before the change would be refused. Reading is not bound by this, so compressed input goes through `gzip`, with a limit on its size.

The tags are planned before the release tag, before the uploads, and again before they are written, and each is read back. The check before the release tag makes a conflict stop the release while it can still be undone. A registry has no transaction, so a publication running at the same time can still write a tag between the last plan and the write.

`spr containers` publishes a released version from the assets of its GitHub Release, because a released version cannot be released again. It accepts only files that match the inventory of the release, whose commit must be the tag's. When asked for attestations, it only checks them, since it cannot sign and the release already did. The inventory needs one too, since whoever can edit the GitHub Release could replace it to publish an older attested image as this version. An image without one is not pushed: a newer `spr` or a changed `containers` could give a digest that the release never attested.

The `github-token` login is only for `ghcr.io`, so that the default login cannot send the GitHub token to another host by mistake. GitHub Enterprise Server is not a supported host, so its container registry gets no exception. With `variables`, `spr` itself refuses to continue without a login. A registry such as Docker Hub lets anyone read a public repository, so it would refuse only the push, after the tag.

## Benchmarks

Benchmarks use [package-benchmark](https://github.com/ordo-one/package-benchmark) in a nested `Benchmarks/` package, instead of timers in the tests, so the library keeps no dependencies and the results carry allocation counts and percentiles. They measure the pure phases separately, the changelog rewrite, the tag scan, and the reference update, and the release checks end to end against a real checkout, because the checks run several Git commands and dominate a real release.

## Artwork

`assets/logo.svg` is original artwork, a parcel with an arrow lifting off, in the orange tones of Swift's tooling. It is released under the project's MIT license, and uses no third-party artwork or Swift logo. The SVG is generated by `scripts/generate-logo.swift`, so change the script and regenerate instead of editing the SVG.

```sh
swift scripts/generate-logo.swift > assets/logo.svg
```
