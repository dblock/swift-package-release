# Configuration

`spr` needs no configuration for a package whose version lives only in Git tags. To keep other files in step, or to attach built files to the GitHub Release, add a `spr.json` to the package root. Every key is optional, and unknown keys are rejected. Commands are a program and its arguments, run without a shell.

```json
{
  "version-references": [{ "file": "ARTiledImageView.podspec", "pattern": "s\\.version\\s*=\\s*'([^']+)'" }],
  "release-references": [{ "file": "README.md", "pattern": "from: \"([^\"]+)\"" }],
  "validation": [["swift", "test"]]
}
```

| Task | Keys |
| ---- | ---- |
| [Update files with the version](#references) | `version-references`, `release-references` |
| [Test before releasing](#validation) | `validation` |
| [Choose where to publish](#destinations) | `destinations` |
| [Attach built files](#release-assets) | `package-command`, `assets`, `artifact-check-command`, `download` |
| [Attach an SBOM](#sbom) | `sbom` |
| [Push container images](#container-images) | `containers` |
| [Release from commit messages](#semantic-workflow) | `workflow` |
| [Notify](#callbacks) | `success-command`, `failure-command` |
| [Publish builds of every commit](#prerelease-channels) | `channels` |
| [Patch old versions](#maintenance-branches) | `branches` |
| [Release through a pull request](#releases-through-pull-requests), or [push no release commit to the branch](#tag-only-releases) | `branch-updates` |
| [Tag the commit that was tested](#tag-on-the-source-commit) | `tag-updates` |
| [Everything else](#other-options) | `changelog`, `changelog-format`, `tag-prefix`, and more |

## References

A [reference](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#version-and-release-references) is a file and a regular expression with exactly one capture group, which is replaced with the version in every match. A pattern that matches nothing stops the release. So does a match in a file in `.github/workflows`, also in a dry run, because the token of a workflow cannot push a change to it.

- `version-references` hold the version of the package itself, such as a podspec or a Swift constant. They get the release version, then the next development version unless [`next-version`](#other-options) is `disabled`.
- `release-references` point at the latest release, such as an install snippet in a README. A prerelease leaves them alone.

Patterns are JSON strings, so write a backslash twice. `^` and `$` anchor a line. To release [prereleases](commands.md#prereleases), capture the whole version, such as `"([^"]+)"`. A pattern like `(\\d+\\.\\d+\\.\\d+)` would leave the `-rc.1` behind, so it stops the release before anything changes.

When many files hold the same version, `file` can be a glob:

```json
{ "version-references": [{ "file": "**/package.json", "pattern": "^  \"version\": \"([^\"]+)\"" }] }
```

- `*` and `?` stay within a directory. `**` matches any number of directories, and must stand alone between slashes. `[a-z]` and `{a,b}` match one of a set. An existing file with exactly that name is not a glob.
- Only files that Git tracks match, so `.build/` and `node_modules/` stay out. A file that a [hook](hooks.md) deleted does not match, and neither does one that a hook added or renamed without staging it. If that file holds a version, the hook must set it. A symbolic link that matches stops the release.
- Every matching file with a match of the pattern gets the version. The others are skipped, such as a `package.json` without a version, or a file that is not UTF-8 text.
- A glob without a file, or without a match in any file, stops the release.
- A glob must be relative to the package root, without `..` or backslashes.
- The rules for paths and symbolic links are only for globs. A literal path is not checked for `..`, a backslash, or a leading `/`, and can be a symbolic link, which the release replaces with a regular file.
- `**/*.md` also matches your changelog and upgrade guides, which name old versions. Choose a glob and a pattern that leave them alone.

Because files are skipped, a glob cannot tell that a file is missing. The output of a release or a [dry run](commands.md#dry-run) names the files that were set and the ones that were skipped. Use one entry for each file when all of them must have the version.

## Validation

```json
{ "validation": [["swift", "build", "-c", "release"], ["swift", "test"]] }
```

The commands run in order in the package directory, after the files are updated and before the commit. The first failure stops the release and restores the files. `SPR_RELEASE_VERSION` is the version of the release or the channel build.

`validation`, `package-command`, and `artifact-check-command` run with `SOURCE_DATE_EPOCH` set to the committer time of the source commit, the one the release was made from, also on a rerun, so that builds can be reproducible. With `branch-updates` set to `push`, a rerun takes a release commit with the subject `Release X.Y.Z` to be the one `spr` made, and uses its parent's time. If you made a commit with that subject by hand, and it was released unchanged, a rerun uses the wrong time and rebuilt assets may differ from the attached ones, so give such a commit another subject.

They must not change the checkout, including the files `spr` updated. Write build output to an ignored directory. Otherwise `spr` stops, restores its files, and lists the changes. For Swift Package Manager output, such as `.build/`, it also names the `.gitignore` lines, or suggests committing `Package.resolved`. The same applies to `package-command` and `artifact-check-command`, which must not make a commit either.

## Destinations

A release is always a Git tag, pushed with the release commit. `destinations` lists where else it is published. The default is `["github"]`.

```json
{ "destinations": ["github", "swift-package-index"] }
```

| Destination           | What It Does |
| --------------------- | ------------ |
| `github`              | Creates a GitHub Release with the changelog entries or generated notes, using the `gh` CLI. |
| `swift-package-index` | Makes sure the package is on the [Swift Package Index](#swift-package-index). |
| `container`           | Publishes the [container images](#container-images) among the release assets. |

An empty list only tags. An unknown or repeated destination stops `spr` before it does anything.

## Container Images

Build each image as a `docker save` or OCI layout archive, one per file, such as with `docker buildx build --output type=oci,dest=.build/dist/tool-arm64.tar .`. `spr` attaches them as [release assets](#release-assets) and pushes them to OCI registries. It needs no Docker or Podman.

```json
{
  "destinations": ["github", "container"],
  "package-command": ["make", "images"],
  "artifact-check-command": ["make", "check-images"],
  "assets": [".build/dist/*.tar"],
  "containers": [{ "registry": "ghcr.io", "repository": "owner/tool", "images": ["tool-*.tar"] }]
}
```

| Key                | Meaning |
| ------------------ | ------- |
| `registry`         | Host, with a port when needed, without a scheme or path. Always HTTPS. |
| `repository`       | Repository in the registry, in lowercase. |
| `images`           | Patterns for asset file names. Each must match an asset. The SBOM is never an image. `*` matches any characters. |
| `auth`             | `github-token` (default, only for `ghcr.io`) or `variables`. |
| `username-variable` | With `variables`, the environment variable with the user name. |
| `token-variable`    | With `variables`, the environment variable with the token. |

- `github-token` sends `GH_TOKEN`, or `GITHUB_TOKEN`, with the user name in `GITHUB_ACTOR`. Any other registry, including `ghcr.io` with a port, needs `"auth": "variables"`, or `spr.json` is invalid.
- With `variables`, a stable release, its preflight, and a dry run stop before anything is published when one of the two variables is not set. `spr containers` fails for that registry, and still publishes to the others.
- `container` needs the `github` destination, `assets`, and at least one entry. Two entries cannot name the same registry and repository.
- The files of one entry make one multi-platform index, so two files cannot be for the same platform.
- A stable release is tagged like `1.3.0`, `1.3`, and `latest`. A prerelease gets no tag and no image, though its files are still checked.
- A version tag that holds another image stops the release before its tag. See [Container Images](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#container-images) for the tag and credential rules.
- Images are limited to 2 GiB unpacked. gzip layers are pushed as they are, and zstd is refused.
- If a registry fails after the release, run [`spr containers <version>`](commands.md#containers). Keep an entry's `images` as they were at the release tag, or it refuses. It accepts assets of up to 1 GiB.
- To attest the images, see [Attesting Release Assets and Images](../RELEASING.md#attesting-release-assets-and-images).
- `ghcr.io` creates a package on the first push. Link it to the repository and set its visibility in the package settings. If it answers 401 or 403 when `spr` lists the tags of a package that does not exist yet, `spr` stops, so push the first image by hand or check the token's permissions.

## Release Assets

Attach files that the project builds, such as an XCFramework archive for a `binaryTarget(url:checksum:)`, or command line binaries.

```json
{
  "package-command": ["scripts/build-xcframework", "{release-version}"],
  "artifact-check-command": ["scripts/check-xcframework", "{artifact-directory}"],
  "assets": [".build/artifacts/*.xcframework.zip"]
}
```

| Key | Meaning |
| --- | ------- |
| `package-command` | Builds the files, on the release commit, before the tag. Optional with [`download`](#downloads). |
| `assets` | Globs for the files to attach, relative to the package root. |
| `artifact-check-command` | Checks copies of the files, such as by unpacking one and comparing its checksum. |
| `sbom` | An [SBOM](#sbom) to attach too: the path of one that the project builds, or `{ "generate": "cyclonedx" }`, which can [`include`](#include-your-own-files) files of yours. Optional. |

`assets` and `artifact-check-command` go together with `package-command` or `download`, and need the `github` destination. Both commands run in the package root and must not change the checkout.

| Placeholder            | Variable                 | Value |
| ---------------------- | ------------------------ | ----- |
| `{release-version}`    | `SPR_RELEASE_VERSION`    | The version, such as `1.3.0`. |
| `{release-commit}`     | `SPR_RELEASE_COMMIT`     | Full hash of the release commit. |
| `{artifact-directory}` | `SPR_ASSET_DIRECTORY` | Directory with the copies. Only for the check command. |

Globs:

- `*` and `?` stay within a directory, `**` matches any number of directories, and `[a-z]` and `{a,b}` match one of a set.
- Unlike in a shell, `*` and `**` match names that start with a dot, so `**/*.zip` searches all of `.build`, dependencies included. Use a specific path.
- `.git` and symbolic link directories are never searched.
- Each glob must match a regular file. Matching symbolic links, paths with `..` or a leading `/`, and names that differ only by case are rejected.
- Names use letters, digits, and `. _ - +`, do not start with a dot, and are not the inventory's name. Archive a directory, such as an `.xcframework`, in the package command.

The GitHub Release also gets an inventory, `<name>-<version>.assets.json`, with the name, version, release commit, and each file's name, size, and SHA-256. `<name>` is the last part of the remote's URL without `.git`. A published asset is never replaced, as in [Release Assets](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-assets).

- A failed build or check undoes the release commit, and nothing is published.
- If attaching fails, the copies are kept and their directory is printed. Run the release again to [finish it](commands.md#safe-rerun). Make `package-command` give the same bytes each time, or see [Recovery](../RELEASING.md#recovery).
- To attest the files, see [Attesting Release Assets and Images](../RELEASING.md#attesting-release-assets-and-images).

## SBOM

Attach a software bill of materials (SBOM), which lists what a release is made of. `spr` can [generate](#generated-sbom) one that lists Swift packages and [container images](#images-in-a-generated-sbom), or attach one that the project builds.

- The SBOM is a release asset, also without attestations: the inventory lists it, and it is never replaced. `sbom` needs `assets`.
- To sign it for every asset and image, use the `sbom` kind of [attestation](../RELEASING.md#attesting-an-sbom).

### Generated SBOM

```json
{
  "package-command": ["scripts/build-release", "{release-version}"],
  "artifact-check-command": ["scripts/check-release", "{artifact-directory}"],
  "assets": [".build/dist/*.tar.gz"],
  "sbom": { "generate": "cyclonedx" }
}
```

`spr` runs `swift package generate-sbom` after the package command, and attaches the result as `sbom.cdx.json`, which is CycloneDX JSON.

- It needs `assets`, and Swift 6.4 or later. The default `macos-26` runner has an older Swift, so set `runs-on` to a runner that has 6.4, or run in a [container](../RELEASING.md#running-in-a-container) such as `swift:6.4`. An older toolchain stops the release before anything changes, and `spr preflight` too.
- The SBOM describes the released package, with its version and package URL. It lists the packages that its products depend on, directly or not, with their versions and commits. Packages that only tests use, or nothing uses, are left out. So are those that need a trait that is not on by default.
- The versions come from `Package.resolved`, which a package needs when its dependencies have versions. Commit it. If Git ignores it, `package-command` can run `swift package resolve` instead, but then a [rerun](commands.md#safe-rerun) may find newer versions and make another SBOM, which stops it. If Git does not ignore it, the new file stops the release.
- Someone who installs the package may get other versions that its ranges allow.
- The same commit, versions, and toolchain give the same bytes. The time is `SOURCE_DATE_EPOCH`, and the serial number comes from the contents. No path of the machine is in it.
- The user and password in the URL of a dependency are removed. Only an SSH user, such as `git`, stays. A URL that can still hold a secret stops the release before anything is published: one with a query or a fragment, or with a password whose `/`, `?`, `#` or `@` is not percent-encoded.
- A dry run generates and checks it too. The checkout does not change.

Except for container images and [files that you include](#include-your-own-files), it lists only Swift packages:

- It does not list system libraries, the Swift runtime, the contents of binary targets, or other files that you attach. [Include a list](#include-your-own-files) of those.
- Swift Package Manager counts every executable target and snippet as a product, and a build plugin as part of each product. So the SBOM can list a package that only those use.
- A dependency in a directory is listed without a version or its path.

### Images in a Generated SBOM

A generated SBOM of a release with [container images](#container-images) also lists the image of each platform, by its own digest and not the one of the tag, and the packages of its operating system. `spr` reads them from the image files, without Docker or a scanner.

| Image | In the SBOM |
| --- | --- |
| Alpine, Wolfi, and others with `apk` | The image, the system, and its packages. |
| Debian, Ubuntu, distroless, and others with `dpkg` | The image, the system, and its packages. |
| `FROM scratch`, and others without system files | Only the image. |
| Fedora, Red Hat, Arch, and other systems, and Windows | Not supported: the release stops before anything is published. Use an [SBOM of the project](#sbom-of-the-project). |

- A prerelease or a channel build publishes no images, so its SBOM lists none.
- It does not list what a `Dockerfile` adds without the package manager of the system, such as a copied program or npm packages. [Include a list](#include-your-own-files) of those.
- Each `os-release` file and package database can have up to 64 MiB. A larger one stops the release, unless a later layer replaces or removes it. `spr` holds up to 256 MiB of them at a time while it reads the layers, and an image that needs more stops the release too.
- An image with neither a package database nor an `os-release` file, such as `busybox`, is listed without packages.
- A [rerun](commands.md#safe-rerun) makes the same SBOM only from the same images, so build them reproducibly.

### Include Your Own Files

`spr` does not find everything that a release can hold, such as the npm packages of a web application, or a C library that is linked into a program. List them in CycloneDX files, and `spr` adds them to the SBOM that it generates:

```json
{
  "package-command": ["scripts/build-release", "{release-version}"],
  "artifact-check-command": ["scripts/check-release", "{artifact-directory}"],
  "assets": [".build/dist/*.tar.gz"],
  "sbom": { "generate": "cyclonedx", "include": [".build/portal.cdx.json", "linked.cdx.json"] }
}
```

A tool can write such a file in the package command, for example npm, here for the application in `portal/`:

```sh
(cd portal && npm sbom --sbom-format cyclonedx --omit dev --package-lock-only) > .build/portal.cdx.json
```

The `package.json` needs a `version`, such as `0.0.0`. Without one, npm fails with `EINVALIDPURLTYPE`.

You can also write one yourself and commit it:

```json
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.6",
  "components": [{ "type": "library", "name": "musl", "version": "1.2.5" }]
}
```

- Each entry is a path relative to the package root, or a glob with the same syntax as for [references](#references). An entry that matches no file, or a symbolic link, stops the release. `spr` does not follow linked directories such as `.build/release`, so write the file elsewhere. No two files can have the same name.
- Each file is CycloneDX JSON of a version from 1.4 to 1.6, of at most 16 MiB. Many tools write another version unless you ask for one of these. A missing file, or one that `spr` cannot include, stops the release before anything is published, also in a dry run. `spr` checks the references and the main fields of each component, such as `type` and `version`, but not every rule of the format.
- `spr` takes the components and their dependencies, with the component that the file describes. It leaves out the annotations and the other metadata, such as the serial number, time and tools, so a tool that changes them with each run still gives the same SBOM. npm names the application after its directory, so keep that name the same.
- It also leaves out the `evidence` and `signature` of a component, and users and passwords in URLs, also an SSH user such as `git`. A URL whose password can have a raw `/`, `?` or `#` is an error, so percent-encode every special character of a password. A URL with a port or a password and a later `@`, such as `https://host:8443/a.git@main`, is an error too, because `8443/a.git` can be a password. An `@` that starts a part of the path, such as `/@scope/a`, or that comes before a version such as `1.2.3` or `1.0.0-rc.1`, a commit or a digest, is fine. In text without spaces between a URL and a later `@`, what is between them can be removed too.
- Everything else is published, so check the file for paths of your machine and for other secrets. Errors have the same limits, so they can show what `spr` does not remove. For example, `spr` does not remove:
  - A token in the path or the query of a URL, such as `https://host/secret/a.tgz` or `?token=secret`.
  - A user and password without `://` before them, such as the qualifier `repository_url=user:secret@host` of a package URL, or `https:\\user:secret@host`.
  - A URL that is percent-encoded twice, such as `https%253A%252F%252Fuser%253Asecret%2540host`.
  - A password with a raw special character that looks like the rest of a valid URL, such as `12/` in `https://user:12/@host`, `a@b/` in `https://user:a@b/@host`, `12/secret` in `https://user:12/secret@1.2.3`, or `12&a=b` in a package URL.
  - A user or a token with a `/`, `?` or `#`, or in a package URL with a raw `&` and `=`, such as `https://to/ken@host` or `https://to&k=en@host`. They look like the rest of a valid URL too.
  - A user and password after another user and a slash, such as `https://a@/user:secret@host`.
  - A password with a raw space in a text such as a description.
- A package that npm marks as private, because its `package.json` has `"private": true`, keeps its name and version but not its package URL. That URL would mean the package with the same name in the npm registry, which can be another one. With `--package-lock-only`, npm does not mark a private package that you install from a tarball. A file that lists the same name and version both as a private and as a public package is an error. Rename the private one.
- Each `bom-ref` gets the name of its file in front, such as `portal.cdx.json#ms@2.1.3`, so files cannot conflict. A component that `spr` also finds itself is then listed twice.
- A file with anything else, such as `services`, `vulnerabilities`, `compositions` or cryptographic assets, is an error, because `spr` would have to leave it out.

### SBOM of the Project

```json
{
  "package-command": ["scripts/build-release", "{release-version}"],
  "artifact-check-command": ["scripts/check-release", "{artifact-directory}"],
  "assets": [".build/dist/*.tar.gz"],
  "sbom": ".build/dist/tool.spdx.json"
}
```

- `sbom` is the path of one file, not a glob, relative to the package root. The file comes from `package-command` or `download`.
- The file is SPDX 2 JSON, or CycloneDX JSON with a `serialNumber` and a `specVersion`, and at most 16 MiB. It cannot be a symbolic link, or in a linked directory.
- A missing, larger, or other file stops the release before anything is published, and a dry run too.
- It is attached once when a glob in `assets` matches it too.
- Many tools write the time and a random identifier into an SBOM. Take the time from `SOURCE_DATE_EPOCH`, and derive the SPDX `documentNamespace` or the CycloneDX `serialNumber` from the version, so that a [rerun](commands.md#safe-rerun) builds the same bytes.
- For container images, include the packages of the operating system in the image. `spr` does not compare the SBOM with the files, so it cannot tell that they are missing.

## Downloads

Include files that `spr` does not build: binaries from other jobs, assets of an earlier release, or a pinned file from the web. They are downloaded after the release commit and before `package-command`, which can repackage them, or `assets` can select them directly.

```json
{
  "package-command": ["scripts/sign-binaries", ".build/tools/signer-2.1.tar.gz", ".build/release-assets"],
  "artifact-check-command": ["scripts/check-binaries", "{artifact-directory}"],
  "assets": [".build/release-assets/*", ".build/previous/*"],
  "download": [
    { "artifact": "binary-*", "into": ".build/release-assets" },
    { "release": "1.2.0", "asset": "Widget-1.2.0-*.zip", "into": ".build/previous" },
    { "url": "https://example.com/tools/signer-2.1.tar.gz", "sha256": "<64 hexadecimal digits>", "into": ".build/tools" }
  ]
}
```

Each entry has one source and an `into` directory. `download` needs `assets`.

| Keys                        | Downloads |
| --------------------------- | --------- |
| `artifact`                  | Every artifact of the current GitHub Actions run whose name matches, unzipped into `into`. At least one must match, none expired or empty, none from another run, no two with the same name. |
| `release` and `asset`       | Every matching asset of this repository's published release with that tag. Drafts do not count, and at least one must match. |
| `url`, `sha256`, and `name` | One HTTPS file, saved as `name` (default: the last part of the URL path). Its SHA-256 must equal `sha256`. |

`artifact` and `asset` are names, or globs when they have `*`, `?`, `[`, or `{`.

`into` must be:

- relative to the package root, outside `.git`, and not through a file or symbolic link,
- ignored by Git, such as a directory under `.build` (a `.gitignore` line such as `/dist/` works before the directory exists),
- empty or absent. A failed download leaves files behind, so remove the directory to try again.

Limits and safety:

- Two downloads with the same path fail. A ZIP entry that is not a regular file, or that leaves the directory, is rejected.
- Each download is at most 1 GiB, and so is the declared size of an artifact's files together.
- Artifact and release downloads use `GH_TOKEN`, then `GITHUB_TOKEN`, then `gh auth token`, and check the digest GitHub reports. The token goes only to GitHub's API and follows redirects only to the same host, never to signed storage or a `url` download. Redirects stay on HTTPS.
- `GITHUB_API_URL` and `GITHUB_REPOSITORY` are used when set, as in Actions. Otherwise the API is `https://api.github.com` and the repository comes from the remote.
- Artifact downloads work only in GitHub Actions and need `actions: read`.
- Every run of `spr release` downloads again.

See [Releasing Files Built by Other Jobs](../RELEASING.md#releasing-files-built-by-other-jobs) for a workflow. ZIP files are extracted with `unzip`, which macOS and GitHub runners have.

## Semantic Workflow

```json
{ "workflow": "semantic" }
```

`spr` chooses the version and writes the notes from [Conventional Commits](https://www.conventionalcommits.org/), and reads and writes no changelog. See [Semantic Releases](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#semantic-releases).

The commits since the highest final release tag in the history of the checked out commit decide the version. Fetch tags first, as the reusable workflow does. A shallow clone fails.

| Commits Since the Last Release                                          | Release |
| ----------------------------------------------------------------------- | ------- |
| A header with `!`, or a `BREAKING CHANGE:` or `BREAKING-CHANGE:` footer | Major, also from `0.x` to `1.0.0`. |
| `feat`                                                                  | Minor. |
| `fix`, `perf`, or a revert                                              | Patch. |
| Anything else                                                           | Nothing on its own. |

- A header is `type: subject` or `type(scope): subject`, with an optional `!` before the colon.
- A revert is a commit whose message has `This reverts commit <sha>.`, as `git revert` writes. When the reverted commit is also new, both are left out, and a revert of a revert brings the original back. An abbreviated hash that names two new commits stops the release.
- Without a release tag, the first release is `1.0.0`.
- When no commit calls for a release, `spr` stops. An argument overrides the commits, and must still be greater than the latest release.

Notes group commits under Breaking Changes, Features, Bug Fixes, Performance Improvements, and Other Changes, oldest first, with the scope in bold, Markdown characters escaped, and short hashes. With no commits left, a given version gets "No changes since `<tag>`.", or "No changes since the start of the history." They go to the GitHub Release and the tag message, or only the tag without the `github` destination.

`changelog`, `changelog-format`, and `branches` are rejected. No next development version is started unless `next-version` is `patch`, so version references keep the released version.

## Callbacks

```json
{ "success-command": ["scripts/notify", "released"], "failure-command": ["scripts/notify", "failed"] }
```

- Both run in the package root.
- `success-command` runs once, after everything else, including the index step. If it fails, `spr release` fails and says that the release is published.
- `failure-command` runs when `spr release` fails at any step, from the first check on. If it fails too, `spr` warns and reports the original error.
- Their output is shown only when they fail.
- A dry run runs neither, and says that `success-command` would run.

| Variable              | Value |
| --------------------- | ----- |
| `SPR_STATUS`          | `success` or `failure`. |
| `SPR_RELEASE_VERSION` | The version, once the checks have passed. |
| `SPR_TAG`     | The tag, once the checks have passed. It may not be pushed. |
| `SPR_RELEASE_COMMIT`  | The release commit, once tagged. It may not be pushed. |
| `SPR_NEXT_VERSION`    | The next development version, once the checks have passed. Empty for a channel build, and with `next-version` `disabled`. Set even when no file records it. |
| `SPR_CHANNEL`         | The [prerelease channel](#prerelease-channels) of a channel build, empty otherwise. |
| `SPR_ERROR`           | The error, for `failure-command`. |
| `SPR_VERIFICATION`    | `verified` when the Swift Package Index shows the release or is not used, `not-visible` when it did not show it in time, `pending` when it was not checked. Empty after a failure. |

A release that stops in [`spr release --phase preflight`](commands.md#preflight), the preflight step of the reusable workflow and the action, runs `failure-command` once, except in a dry run.

A variable that is not known yet is set but empty. Other `SPR_` variables may be set, such as those of the reusable workflow.

The callbacks do not run when the release fails before `spr release` has read `spr.json` and started, such as a workflow that cannot build `spr`, an invalid `spr.json`, `github-release-notes` or `download` without a GitHub remote, or a [`commit`](../RELEASING.md#release-an-earlier-commit) that it refuses.

## Other Options

| Key | Default | Meaning |
| --- | ------- | ------- |
| `changelog` | `CHANGELOG.md` | The changelog path. |
| `changelog-format` | `automatic` | `automatic`, `intridea`, `keep-a-changelog`, or `github-release-notes`. See [Changelog](changelog.md). |
| `tag-prefix` | empty | Put before the version to make the tag, such as `v`. |
| `floating-tags` | none | `["major"]`, `["minor"]`, or both. See [Floating Tags](commands.md#floating-tags). |
| `branch-updates` | `push` | `push` pushes the release commit and the next version to the branch. `pull-request` brings them there with a [pull request](#releases-through-pull-requests). `none` pushes [only the tag](#tag-only-releases). |
| `tag-updates` | `commit` | `commit` puts the tag on a commit with the files that the release changes. `none` puts it [on the source commit](#tag-on-the-source-commit), and needs `branch-updates` set to `none`. |
| `next-version` | `patch`, or `disabled` with the [semantic workflow](#semantic-workflow) or [tag-only releases](#tag-only-releases) | `patch` starts the next development version. `disabled` leaves the version as released and adds no changelog section, so add one, such as `## 1.3.1 (Next)` or `## [Unreleased]`, with the next entries. |
| `remote` | `origin` | The remote that is checked and pushed to. |
| `default-branch` | the remote's default | The main release branch. |
| `branches` | only `default-branch` | [Branches a release may be made from](#maintenance-branches). |
| `workflow` | `numeric` | `numeric` (changelog and argument) or [`semantic`](#semantic-workflow). |
| `verification-attempts` | `6` | How often to look for a release on the Swift Package Index, 1 to 60. |
| `verification-delay-seconds` | `5` | Seconds between those looks, 0 to 60. |
| `timezone` | `UTC` | IANA time zone, such as `America/New_York`, of the date used without `--date`. |
| `channels` | none | [Prerelease channels](#prerelease-channels). |

## Releases Through Pull Requests

```json
{ "branch-updates": "pull-request" }
```

A [release through a pull request](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#releases-through-tags-and-pull-requests) pushes only its tag, and opens the pull request `Release X.Y.Z` with the release commit and the next version. Review and merge it like any other, with a merge commit, a squash, or a rebase. In GitHub Actions, it needs [a permission and a setting](../RELEASING.md#releasing-through-a-pull-request).

- The pull request comes from the branch `release/<tag>`. `spr` never forces it, and no release runs from it. A branch named exactly `release` blocks it, because Git cannot have both.
- **The branch has the old changelog until you merge.** The next release from the branch stops until then, also when the pull request is missing or was closed, or when you change the setting to `push`. The error names the pull request, or says how to open it. If you closed it, reopen and merge it, or merge the release tag into the branch. A pull request merged into another branch counts when the branch has the merge, such as after you rename the default branch or cut a maintenance branch.
- A new [channel build](#prerelease-channels) that takes its version from the changelog heading stops while the pull request is open. A rerun still finishes an existing build.
- The branch can move on during the release. If its changelog changed after the released commit, `spr` warns in the log and in the pull request, because a new entry can end up in the released section. Move the entry before you merge.
- If the pull request conflicts with later changes, resolve the conflict in it.
- If the pull request cannot be opened, the run fails after the release is published, and says what to change. [Run the release again](../RELEASING.md#recovery) to open it.
- Without a release commit and a next version, no pull request is opened.
- `spr` knows release pull requests by their title, and leaves them out of [generated notes](changelog.md#github-release-notes) and the [semantic workflow](#semantic-workflow). Keep the title when you squash.
- The release commit has a `Branch-Updates: pull-request` trailer. A squash or rebase merge leaves that commit out of the branch, and the trailer tells `spr` that the release belongs there, so do not remove it.

## Tag-only Releases

```json
{ "branch-updates": "none" }
```

A [tag-only release](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#tag-only-releases) pushes only its tag, so it needs no permission to push to the branch.

- Give the exact version, such as `spr release 1.3.0`, whatever the branch says. `major`, `minor`, and `patch` stop the release, since another run would release another version. The [semantic workflow](#semantic-workflow) still chooses the version from the commits.
- The version must be higher than every release of the branch, also one made from a later commit.
- The changelog must already have a section with the version and a date, such as `## 1.3.0 (2026/12/15)`. [GitHub Release Notes](changelog.md#github-release-notes) and the semantic workflow need none.
- `spr` commits the [references](#references) it sets on top of the checked out commit, and only the tag points at that commit. When no file changes, the tag points at the checked out commit itself.
- The branch keeps its files, and no next version starts. `next-version` can only be `disabled`.
- The checked out commit only has to be in the history of the branch, which can move on before and during the release. On GitHub Actions, the [`commit` input](../RELEASING.md#release-an-earlier-commit) selects an earlier one. You can release several versions from one commit.
- A reference to a file in `.github/workflows` is accepted when the file already has the version.
- A [channel build](commands.md#prerelease-channels) leads to the version on the branch when it is higher than the highest stable release of the branch, and otherwise to the next patch after that release. The version on the branch is the highest one in the changelog, in a `(Next)` heading or in a heading with a date, or the one that the semantic workflow chooses. Either way, a new build needs a commit with that release in its history, so a build of an older commit stops, also when the commit names a higher version. A `(Next)` heading can hold a placeholder, such as `0.0.0`.
- When another branch has already released that version, the build stops. Release a higher version, or name one in the changelog heading if you have a changelog.
- The release commit has a `Branch-Updates: none` trailer. With it, `spr` knows that the release belongs to the branch, also after you change the setting, so do not remove it.

### Tag on the Source Commit

```json
{ "branch-updates": "none", "tag-updates": "none" }
```

With `tag-updates` set to `none`, [the tag points at the source commit](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#a-tag-on-the-source-commit), also for a [channel build](commands.md#prerelease-channels). `spr` commits nothing. It needs `branch-updates` set to `none`.

- A [reference](#references) that would change a file stops the release before anything runs. One that has the version already is accepted.
- A [hook](hooks.md) that changes a file, or adds one that Git does not ignore, stops the release before the tag. So does a command or a hook that makes a commit.
- The [validation](#validation), package, and check commands get the version in `SPR_RELEASE_VERSION`. The GitHub Release and the SBOM have it too.
- A command line tool that prints its version can take it from a file that Git ignores and `package-command` writes. A build of the tag without that file has no version to print, so give it a default, such as `development`.

## Prerelease Channels

`channels` declares the channels that [`spr release <channel>`](commands.md#prerelease-channels) builds. Each maps a name to its settings, and `{}` takes the defaults.

```json
{ "channels": { "next": { "keep": 10 }, "nightly": { "destinations": ["github", "swift-package-index"] } } }
```

- Names are lowercase letters, digits, and hyphens, starting with a letter. `major`, `minor`, and `patch` cannot be names.
- `destinations` takes the [destination](#destinations) values except `container`. The default is `["github"]`, an empty list only tags, and with `assets` it must include `github`.
- `keep`, 1 or more, is how many builds to keep. After each build, `spr` deletes the GitHub Releases and tags of older ones, with `gh release delete --cleanup-tag`. It counts by version, keeps the build just made, and touches only prereleases tagged exactly `<prefix><version>-<channel>.<n>`. It needs the `github` destination. Without `keep`, every build stays.

## Maintenance Branches

```json
{ "branches": ["master", "1-2-stable"] }
```

- Names are exact, not patterns. The list replaces the default, so include the main release branch.
- Cut a branch from a release tag, or before the commit that the next line was released from. Otherwise, with [`branch-updates`](#releases-through-pull-requests) as `pull-request` or `none`, it also counts that release as its own.
- `spr` reads `spr.json` from the checkout, so the maintenance branch needs the list in its own file.
- On a listed branch other than the main one, the commit, tag, and next version go to that branch, as on any branch only tags in its history count (so `1.2.4` can follow `1.2.3` after `2.0.0`), and the GitHub Release is not marked latest.

See [Releasing a Patch](../RELEASING.md#releasing-a-patch-from-a-maintenance-branch).

## Swift Package Index

Swift Package Manager has no registry, and the [Swift Package Index](https://swiftpackageindex.com) finds new versions from tags, so a package is listed once. With the `swift-package-index` destination, a release ends by checking the package.

- Listed with a page: `spr` waits for the page to show the new tag.
- In the package list but without a page yet: it appears after the next index run.
- A listing request is already open: `spr` reports it.
- Otherwise `spr` opens a public "Add Package" issue on `SwiftPackageIndex/PackageList` and waits about a minute for the automated check.

The package must be public, on GitHub, with a `Package.swift` in its root, at least one product that other packages can use, and at least one semantic version tag, and must build with the latest toolchain. The index's check replies on the issue and opens a pull request, and the page appears after that merges and the package builds, which can take hours. A prerelease runs this step like any release. The `GITHUB_TOKEN` of a workflow cannot open issues in other repositories, so from a workflow `spr` warns and prints a prefilled link. Submit it once, or run [`spr index`](commands.md#index) where `gh` is signed in.

The wait checks the page `verification-attempts` times, `verification-delay-seconds` apart (at most 60 each, up to 30 minutes in total). The index can take longer, so a release that does not show in time still succeeds, with a warning and `SPR_VERIFICATION=not-visible`. It does not wait for a release that a later one exceeds (such as a maintenance release), a channel build, or a tag with a `tag-prefix` other than `v`, which the index reads no version from. Problems in this step are warnings and never fail the release.
