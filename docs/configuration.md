# Configuration

`spr` needs no configuration for a package whose version lives only in Git tags. To keep other files in step, or to attach built files to the GitHub Release, add a `spr.json` to the package root. Every key is optional, and unknown keys are rejected.

```json
{
  "versionReferences": [{ "file": "ARTiledImageView.podspec", "pattern": "s\\.version\\s*=\\s*'([^']+)'" }],
  "releaseReferences": [{ "file": "README.md", "pattern": "from: \"([^\"]+)\"" }],
  "validate": [["swift", "test"]]
}
```

## References

A reference is a file and a regular expression with exactly one capture group. The capture group is replaced with the version, in every match. A pattern that matches nothing stops the release, so a renamed file or a reworded line cannot go unnoticed.

- `versionReferences` hold the version of the package itself, such as a podspec or a Swift constant. They are set to the release version in the release commit, and to the next patch version, or the next prerelease after a prerelease, in the commit that starts the next version, unless [`nextVersion`](#other-options) is `disabled`.
- `releaseReferences` point at the latest release, such as an installation snippet in a README. They are set to the release version only, and a prerelease leaves them alone, since it is not the latest release.

To release [prereleases](commands.md#prereleases), the capture group must take the whole version, such as `"([^"]+)"`, not `(\\d+\\.\\d+\\.\\d+)`, which would leave the `-rc.1` behind. A prerelease, or the next prerelease after it, whose version a pattern does not capture in full stops the release before anything changes. Patterns are JSON strings, so a backslash is written twice. Use `^` and `$` to anchor a line, since each line is matched on its own.

## Validation

`validate` is a list of commands, each an array with the program and its arguments. They run in the package directory after the files are updated and before anything is committed, in order, and the first failure stops the release and puts the files back.

The commands must not change the checkout, including the files `spr` updated, so that the release commit has exactly what was validated. Write build output to an ignored directory. When the commands leave other changes or untracked files, `spr` stops, puts its own files back, and lists the changes. When they are what Swift Package Manager writes, such as `.build/` after `swift build`, it also names the lines to add to the `.gitignore` at the root of the repository, or suggests committing `Package.resolved`. The `packageCommand` and the `artifactCheckCommand` list their changes in the same way.

```json
{ "validate": [["swift", "build", "-c", "release"], ["swift", "test"]] }
```

## Destinations

A release is always a Git tag, pushed with the release commit. `destinations` lists where else it is published, after the tag is pushed. It defaults to `["github"]`.

```json
{ "destinations": ["github", "swift-package-index"] }
```

| Destination           | What it does                                                                                                   |
| --------------------- | -------------------------------------------------------------------------------------------------------------- |
| `github`              | Creates a GitHub Release with the changelog entries, or the generated notes, as its notes, using the `gh` CLI. |
| `swift-package-index` | Makes sure the package is on the [Swift Package Index](#swift-package-index), and asks it to list it if not.   |
| `container`           | Publishes the [container images](#container-images) among the release assets, after the GitHub Release.        |

An empty list only tags. An unknown or repeated destination stops `spr` before it does anything.

## Container Images

With the `container` destination, `spr` pushes images that the build attached as [release assets](#release-assets) to one or more OCI registries, such as `ghcr.io`. The build makes each image as a `docker save` or OCI layout archive, one image per file, such as with `docker buildx build --output type=oci,dest=.build/dist/tool-arm64.tar .`. `spr` needs no Docker or Podman to publish it.

```json
{
  "destinations": ["github", "container"],
  "packageCommand": ["make", "images"],
  "artifactCheckCommand": ["make", "check-images"],
  "assets": [".build/dist/*.tar"],
  "containers": [{ "registry": "ghcr.io", "repository": "owner/tool", "images": ["tool-*.tar"] }]
}
```

| Key                | What it is                                                                                                                 |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------- |
| `registry`         | The host of the registry, with a port when needed, without a scheme or a path. It is always reached over HTTPS.            |
| `repository`       | The repository in the registry, in lowercase.                                                                              |
| `images`           | Patterns that match asset file names. Each must match an asset. `*` matches any characters.                                |
| `auth`             | `github-token`, the default and only for `ghcr.io`, or `variables`.                                                                               |
| `usernameVariable` | With `variables`, the environment variable that holds the user name.                                                       |
| `tokenVariable`    | With `variables`, the environment variable that holds the token. Without values in both variables, `spr` sends no login. |

`github-token` sends `GH_TOKEN`, or `GITHUB_TOKEN`, with the user name in `GITHUB_ACTOR`, to `ghcr.io`. A `registry` other than `ghcr.io`, in any case and without a port, needs `"auth": "variables"`, or `spr.json` is invalid. The `container` destination needs the `github` destination, `assets`, and at least one entry, and two entries cannot name the same registry and repository.

The files of one entry make one image index with an entry for each platform, taken from the image configuration, so two files cannot be for the same platform. A stable release gets the tags of its version, such as `1.3.0`, `1.3`, and `latest`. `1.3` and `latest` move only when no newer version is published under them. A version tag that holds another image is never replaced, and stops the release before its tag. A prerelease gets no tag and no image, though its files are still checked. A dry run builds and checks the images in the same way, without writing to a registry.

Images are limited to 2 GiB unpacked. Layers compressed with gzip are pushed as they are, and zstd is refused. When a registry fails after the release, run `spr containers <version>`, which [publishes what is missing](commands.md#containers). Keep the `images` of an entry as they were at the release tag, or `spr containers` refuses. It downloads each asset whole and accepts up to 1 GiB.

`ghcr.io` creates a package on the first push. Link it to the repository and set its visibility in the settings of the package. If `ghcr.io` answers 401 or 403 when `spr` lists the tags of a package that does not exist yet, `spr` stops, so push the first image by hand or check the permissions of the token.

## Release Assets

A GitHub Release can carry files that the project builds, such as an XCFramework archive that a `binaryTarget(url:checksum:)` points at, or command line binaries. `spr` runs the project's own build command on the release commit, checks what it built, and attaches the files to the GitHub Release.

```json
{
  "packageCommand": ["scripts/build-xcframework", "{release-version}"],
  "artifactCheckCommand": ["scripts/check-xcframework", "{artifact-directory}"],
  "assets": [".build/artifacts/*.xcframework.zip"]
}
```

- `packageCommand` builds the files. It runs in the package root after the release commit is made and before it is tagged, so it builds exactly the commit that is released.
- `assets` lists globs, relative to the package root, of the files to attach. `*` and `?` stay within a directory, `**` matches any number of directories, and `[a-z]` and `{a,b}` match one of a set. Unlike in a shell, `*` and `**` also match names that start with a dot, so `**/*.zip` searches all of `.build`, including dependencies, and a specific path is safer. `.git` and directories that are symbolic links are never searched.
- Each glob must match at least one regular file. A matching symbolic link, a path with `..` or a leading `/`, and two files with the same name, ignoring case, are rejected. Names may have letters, digits, and `. _ - +`, and must not start with a dot or be the name of the inventory, since GitHub would change them. A directory such as an `.xcframework` is not a file, so archive it in the package command.
- `artifactCheckCommand` checks the files after `spr` has copied them, such as by unpacking an archive and comparing its checksum. It runs against the copies, not the files the package command wrote.

All three are needed together, and they need the `github` destination. With [`download`](#downloads), `packageCommand` is optional. `packageCommand`, `artifactCheckCommand`, or `download` without `assets` is an error. Without any of them, a release attaches nothing.

Both commands are programs with arguments, like `validate`, and run in the package root. These placeholders in their arguments are replaced, and the same values are set as environment variables.

| Placeholder            | Variable                 | Value                                                         |
| ---------------------- | ------------------------ | ------------------------------------------------------------- |
| `{release-version}`    | `SPR_RELEASE_VERSION`    | The version being released, such as `1.3.0`.                  |
| `{release-commit}`     | `SPR_RELEASE_COMMIT`     | The full hash of the release commit, which gets the tag.      |
| `{artifact-directory}` | `SPR_ARTIFACT_DIRECTORY` | The directory with the copies. Only the check command has it. |

The commands must not change the checkout, so write their output to an ignored directory, such as `.build`. A release with assets goes like this.

1. After the release commit, the [downloads](#downloads) run, then the package command, and the checkout must still be clean.
2. The matching files are copied, unchanged, into a new temporary directory, with an inventory named `<name>-<version>.assets.json`. `<name>` is the last part of the remote's URL without `.git`, such as `swift-package-release`. The inventory lists the name, the version, the release commit, and the name, size, and SHA-256 of each file.
3. The check command runs, the checkout must still be clean, and every copy must still have the size and SHA-256 it had.
4. With [attestations](../RELEASING.md#attesting-release-assets), the copies and the inventory are attested, each attestation is checked, and every copy must still have its size and SHA-256.
5. Only then is the release commit tagged and pushed. If any step before fails, `spr` undoes the release commit, which was not pushed, and nothing is published.
6. After the GitHub Release is created, the copies are checked again and attached to it, the inventory last. GitHub's list of assets is read back, and each must have the size and SHA-256 of its copy.

The inventory is attached too, so a consumer can check what was released and from which commit. `spr` creates the GitHub Release itself, so it normally has no assets yet. If it has one with the same name, that asset is kept when its size and SHA-256 match, and one that differs stops the release instead of being replaced. The temporary directory is removed after a release. When attaching fails, it is kept, its path is printed, and running the release again [finishes it](commands.md#safe-rerun). The reusable workflow uploads no workflow artifacts of its own.

## Downloads

Assets can include files that `spr` does not build: binaries that other jobs built on macOS, Linux, or Windows runners, assets of an earlier release, or a pinned file from the web. List them in `download`. They are downloaded after the release commit and before the package command, so the package command can repackage them, or `assets` can select them as they are.

```json
{
  "packageCommand": ["scripts/sign-binaries", ".build/tools/signer-2.1.tar.gz", ".build/release-assets"],
  "artifactCheckCommand": ["scripts/check-binaries", "{artifact-directory}"],
  "assets": [".build/release-assets/*", ".build/previous/*"],
  "download": [
    { "artifact": "binary-*", "into": ".build/release-assets" },
    { "release": "1.2.0", "asset": "Widget-1.2.0-*.zip", "into": ".build/previous" },
    { "url": "https://example.com/tools/signer-2.1.tar.gz", "sha256": "<64 hexadecimal digits>", "into": ".build/tools" }
  ]
}
```

Each entry has one source and an `into` directory.

| Keys                        | Downloads                                                                                                                                                                                                                  |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `artifact`                  | Every artifact of the current GitHub Actions run whose name matches, each ZIP extracted into `into`. The run must have at least one match, none expired or empty, none from another run, and no two with the same name. |
| `release` and `asset`       | Every asset of this repository's published release with that tag whose name matches `asset`. A draft does not count, and there must be at least one match.                                                               |
| `url`, `sha256`, and `name` | One HTTPS file, saved as `name`, which defaults to the last part of the path of the URL. The download fails unless its SHA-256 equals `sha256`.                                                                              |

`artifact` and `asset` are a name, or a glob when they have `*`, `?`, `[`, or `{`. With `download`, `packageCommand` is optional. Swift Package Manager has no registry and no package archive, so downloaded files can only feed the package command and the assets, and `download` needs `assets`.

`spr` checks every `into` in the plan, including a dry run, and again before anything is downloaded.

- It is relative to the package root, outside `.git`, and does not pass through a file or a symbolic link.
- Git ignores it, such as a directory under `.build`. A pattern that only matches directories, such as `/dist/`, works before the directory exists.
- It is empty or does not exist yet. A failed download leaves files behind, so remove the directory to try again.

Files land under `into` unchanged. Two downloads that produce the same path fail instead of replacing each other. A ZIP entry that is not a regular file, such as a symbolic link, or whose path leaves the directory is rejected before anything is extracted, and the sizes an artifact declares may add up to at most 1 GiB. Each extracted file must have its declared size. `spr` lists the entries itself and then extracts the ZIP with `unzip`, which macOS and the GitHub runners have.

Artifact and release downloads use `GH_TOKEN`, then `GITHUB_TOKEN`, then `gh auth token`. They check the SHA-256 digest that GitHub reports when it reports one, and release assets also check their size. Each download is at most 1 GiB. The token goes only to GitHub's API, and follows a redirect only to the same host. It never reaches the signed storage location that the API redirects to, or a `url` download, and redirects must stay on HTTPS. `GITHUB_API_URL` and `GITHUB_REPOSITORY` are used when they are set, as they are in Actions, and otherwise the API is `https://api.github.com` and the repository comes from the remote.

Artifact downloads work only inside GitHub Actions, where `GITHUB_RUN_ID` names the run, and need the `actions: read` permission. A release that has no artifact entry does not need a run. Every run of `spr release` downloads again, since `spr` keeps no state between runs. See [Releasing Files Built by Other Jobs](../RELEASING.md#releasing-files-built-by-other-jobs) for a workflow.

## Semantic Workflow

With `"workflow": "semantic"`, `spr` chooses the version and writes the notes from the [Conventional Commits](https://www.conventionalcommits.org/) since the last release, instead of reading a changelog.

```json
{ "workflow": "semantic" }
```

The last release is the highest version tag in the history of the checked out commit. The commits after it decide the version, and the new version must be greater than it. A higher tag that is not in the history, such as one on another branch, does not count. Tags are not fetched, so fetch them first, as the reusable workflow does.

| Commits Since the Last Release                                          | Release                            |
| ----------------------------------------------------------------------- | ---------------------------------- |
| A header with `!`, or a `BREAKING CHANGE:` or `BREAKING-CHANGE:` footer | Major, also from `0.x` to `1.0.0`. |
| `feat`                                                                  | Minor.                             |
| `fix`, `perf`, or a revert                                              | Patch.                             |
| Anything else                                                           | Nothing on its own.                |

- A header is `type: subject` or `type(scope): subject`, with an optional `!` before the colon.
- A revert is a commit with `This reverts commit <sha>.` in its message, as `git revert` writes. When the reverted commit is also new, both are left out, and a revert of a revert brings the original back. An abbreviated hash that names two new commits stops the release.
- Without a release tag, the first release is `1.0.0`, and the whole history counts.
- When no commit calls for a release, `spr` stops before it changes anything.
- An argument, `major`, `minor`, `patch`, or a version, overrides the commits, and the version must still be greater than the latest release.

The notes group the commits under Breaking Changes, Features, Bug Fixes, Performance Improvements, and Other Changes, oldest first, with the scope in bold, Markdown characters escaped, and the short hash of each commit. When no commit is left, because there are none or reverts cancelled them all, a version given as an argument gets the note "No changes since `<tag>`.", or "No changes since the start of the history." without a tag. The notes become the GitHub Release notes and the message of the release tag, or only the tag message without the `github` destination. No changelog file is read or written.

The workflow reads the history, so the checkout must not be shallow. The reusable workflow fetches all of it. `changelog` and `changelogFormat` are rejected, since the notes come from the commits. `branches` is rejected too, since a maintenance branch could choose a version that belongs to a newer line. Version references still move to the next patch version after the release, unless `nextVersion` is `disabled`.

## Callbacks

`success` and `failure` are commands, programs with arguments like `validate`, that run in the package root when a release ends, such as to post a notification.

```json
{ "success": ["scripts/notify", "released"], "failure": ["scripts/notify", "failed"] }
```

- `success` runs once after everything else, including the [Swift Package Index](#swift-package-index) step. If it fails, `spr release` fails and says that the release is published.
- `failure` runs when `spr release` fails at any step, from the first check on. If it fails too, `spr` prints a warning and reports the release's own error.
- Their output is not shown, like that of `validate`, unless they fail. Write what should be kept to a file, or send it where it is needed.
- A dry run runs neither. It says that the `success` command would run.

They get these environment variables.

| Variable              | Value                                                                                    |
| --------------------- | ---------------------------------------------------------------------------------------- |
| `SPR_STATUS`          | `success` or `failure`.                                                                  |
| `SPR_RELEASE_VERSION` | The version being released, once the checks have passed.                                 |
| `SPR_RELEASE_TAG`     | The tag of the release, once the checks have passed. It may not have been pushed.        |
| `SPR_RELEASE_COMMIT`  | The full hash of the release commit, once it is tagged. It may not have been pushed.     |
| `SPR_ERROR`           | The error that stopped the release, for `failure`.                                       |
| `SPR_VERIFICATION` | `verified` when the Swift Package Index shows the release, or the release does not use it. `not-visible` when the index did not show it in time, and `pending` when the index was not checked for it. Empty after a failure. |

A variable that is not known yet is set but empty, so a value from the environment that `spr` runs in never passes for one. Other `SPR_` variables may be set, such as those of the reusable workflow.

The callbacks run once `spr release` has read `spr.json` and found what it needs to start, so they do not run when the release fails before that. Examples are a reusable workflow that cannot check out or build `spr`, an invalid `spr.json`, and a `github-release-notes` format or a `download` without a GitHub remote.

## Other Options

| Key               | Default              | Meaning                                                                                                                                       |
| ----------------- | -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `changelog`       | `CHANGELOG.md`       | The changelog path.                                                                                                                           |
| `changelogFormat` | `automatic`          | Where release notes come from: `automatic`, `intridea`, `keep-a-changelog`, or `github-release-notes`. See [Changelog](changelog.md).        |
| `tagPrefix`       | empty                | Prepended to the version to make the tag, such as `v`.                                                                                        |
| `floatingTags` | none | `["major"]`, `["minor"]`, or both, to move [floating tags](commands.md#floating-tags) to each release. |
| `nextVersion` | `patch` | `patch` starts the next development version after a release. `disabled` leaves the version references at the released version and adds no changelog section, so add one, such as `## 1.3.1 (Next)` or `## [Unreleased]`, with the entries of the next release. |
| `remote`          | `origin`             | The remote that is pushed to and checked.                                                                                                     |
| `branch`          | the remote's default | The main release branch.                                                                                                                      |
| `branches`        | only `branch`        | The exact names of the branches a release may be made from.                                                                                   |
| `workflow`        | `standard`           | How the version and the notes are chosen: from the changelog and the argument, or `semantic` for the [Semantic Workflow](#semantic-workflow). |
| `verificationAttempts` | `6` | How many times to look for a release on the [Swift Package Index](#swift-package-index), from 1 to 60. |
| `verificationDelaySeconds` | `5` | The seconds between those looks, from 0 to 60. |
| `timezone` | `UTC` | The IANA time zone, such as `America/New_York`, of the release date that `spr release` picks without `--date`. |
| `channels`        | none                 | The [prerelease channels](#prerelease-channels) that `spr release <channel>` releases builds to.                                              |

## Prerelease Channels

`channels` declares the [prerelease channels](commands.md#prerelease-channels) that `spr release <channel>` releases builds to, such as `1.3.0-next.14`. Each one maps a name to its settings, and an empty object takes the defaults.

```json
{ "channels": { "next": { "keep": 10 }, "nightly": { "destinations": ["github", "swift-package-index"] } } }
```

- Names are lowercase letters, digits, and hyphens, and start with a letter. `major`, `minor`, and `patch` are bumps, so they cannot name a channel.
- `destinations` lists where each build goes besides its tag, with the values of the release's [destinations](#destinations) other than `container`, since a build of a channel publishes no image. It defaults to `["github"]`, and an empty list only tags. With `assets`, it must include `github`.
- `keep` is how many builds to keep, 1 or more. After each build, `spr` deletes the GitHub Releases and tags of the older builds of the channel, oldest first, with `gh release delete --cleanup-tag`. It counts the builds by version, always keeps the build just made, and touches only prereleases whose tag is exactly `<prefix><version>-<channel>.<n>`. Final releases, other channels, and other prereleases stay. It needs the `github` destination. Without `keep`, every build stays.

## Maintenance Branches

By default a release is made only from the main release branch. To release a patch to an older version, list the branches in `branches`.

```json
{ "branches": ["master", "1-2-stable"] }
```

- Names are exact, not patterns. A branch that is not listed cannot release.
- The list replaces the default, so list the main release branch to keep releasing from it.
- `spr` reads `spr.json` from the checkout, so the list must be in the file on the maintenance branch itself.

A listed branch other than the main release branch is a maintenance branch. A release from it differs in three ways.

- The release commit, the tag, and the next version are pushed to that branch. The main release branch is not touched.
- The latest released version is the highest version tag in the history of the branch, not in the whole repository. So `1.2.4` can follow `1.2.3` on `1-2-stable` after `2.0.0` is out, and `patch` bumps `1.2.3`.
- The GitHub Release is created with `--latest=false`, so the patch does not replace the latest release.

## Swift Package Index

Swift Package Manager has no registry to upload to, and the [Swift Package Index](https://swiftpackageindex.com) discovers new versions from a package's tags, so a package only needs to be listed once. With the `swift-package-index` destination, a release ends by checking where the package stands.

- If the package has a page on the index, the new tag is picked up by itself, and `spr` waits for the page to show it.
- If it is in the index's package list but has no page yet, the page appears after the next index run.
- If a request to list it is already open, `spr` reports it.
- Otherwise `spr` opens an "Add Package" issue on the index's `SwiftPackageIndex/PackageList` repository with the package's GitHub URL, as the index's form does, and waits about a minute for the index's automated check to reply. The check validates the package and opens a pull request that adds it. This is a public request on another project's repository, so it is off by default.

The wait reads the page `verificationAttempts` times, `verificationDelaySeconds` apart, by default 6 times with 5 seconds between them. The index can take much longer than that to pick up a tag, so a release that the page does not show in time still succeeds, with a warning and `SPR_VERIFICATION` set to `not-visible`. Raise the two settings, each at most 60, to wait longer, up to 30 minutes. The page names the latest release, and a prerelease after it, so a release that a later release exceeds, such as a maintenance release, is not waited for. Nor is a tag with a `tagPrefix` other than `v`, which the index reads no version from.

A prerelease runs the same step. Listing is once per package, the index finds every tag by itself, and it shows prereleases apart from releases, so the step does nothing that only suits a final release. A [prerelease channel](commands.md#prerelease-channels) build is not waited for. The step runs after the release is public, so a problem with it is reported as a warning and never fails the release. The package must be public, on GitHub, and have a `Package.swift` in its root and at least one semantic version tag. The default `GITHUB_TOKEN` of a GitHub Actions workflow cannot open issues on other repositories, so a release from a workflow warns about an unlisted package and prints a link that opens the index's form with the package filled in. Submit that form once, or list the package with [`spr index`](commands.md) from a machine where `gh` is signed in, and later releases only need the status check.
