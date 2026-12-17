# Configuration

`spr` needs no configuration for a package whose version lives only in Git tags. To keep other files in step, add a `spr.json` to the package root. Every key is optional, and unknown keys are rejected.

```json
{
  "versionReferences": [{ "file": "ARTiledImageView.podspec", "pattern": "s\\.version\\s*=\\s*'([^']+)'" }],
  "releaseReferences": [{ "file": "README.md", "pattern": "from: \"([^\"]+)\"" }],
  "validate": [["swift", "test"]]
}
```

## References

A reference is a file and a regular expression with exactly one capture group. The capture group is replaced with the version, in every match. A pattern that matches nothing stops the release, so a renamed file or a reworded line cannot go unnoticed.

- `versionReferences` hold the version of the package itself, such as a podspec or a Swift constant. They are set to the release version in the release commit, and to the next patch version in the commit that starts the next version.
- `releaseReferences` point at the latest release, such as an installation snippet in a README. They are set to the release version only.

Patterns are JSON strings, so a backslash is written twice. Use `^` and `$` to anchor a line, since each line is matched on its own.

## Validation

`validate` is a list of commands, each an array with the program and its arguments. They run in the package directory after the files are updated and before anything is committed, in order, and the first failure stops the release and puts the files back.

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

An empty list only tags. An unknown or repeated destination stops `spr` before it does anything.

## Other Options

| Key               | Default              | Meaning                                                                                                                                    |
| ----------------- | -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `changelog`       | `CHANGELOG.md`       | The changelog path.                                                                                                                        |
| `changelogFormat` | `intridea`           | Where release notes come from: the changelog, or `github-release-notes` for [GitHub's generated notes](changelog.md#github-release-notes). |
| `tagPrefix`       | empty                | Prepended to the version to make the tag, such as `v`.                                                                                     |
| `remote`          | `origin`             | The remote that is pushed to and checked.                                                                                                  |
| `branch`          | the remote's default | The main release branch.                                                                                                                   |
| `branches`        | only `branch`        | The exact names of the branches a release may be made from.                                                                                |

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

- If the package has a page on the index, nothing is needed, and the new tag is picked up by itself.
- If it is in the index's package list but has no page yet, the page appears after the next index run.
- If a request to list it is already open, `spr` reports it.
- Otherwise `spr` opens an "Add Package" issue on the index's `SwiftPackageIndex/PackageList` repository with the package's GitHub URL, as the index's form does, and waits about a minute for the index's automated check to reply. The check validates the package and opens a pull request that adds it. This is a public request on another project's repository, so it is off by default.

The step runs after the release is public, so a problem with it is reported as a warning and never fails the release. The package must be public, on GitHub, and have a `Package.swift` in its root and at least one semantic version tag. The default `GITHUB_TOKEN` of a GitHub Actions workflow cannot open issues on other repositories, so a release from a workflow warns about an unlisted package and prints a link that opens the index's form with the package filled in. Submit that form once, or list the package with [`spr index`](commands.md) from a machine where `gh` is signed in, and later releases only need the status check.
