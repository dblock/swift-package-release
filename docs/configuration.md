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

## Other Options

| Key             | Default                   | Meaning                                                                     |
| --------------- | ------------------------- | --------------------------------------------------------------------------- |
| `changelog`     | `CHANGELOG.md`            | The changelog path.                                                         |
| `tagPrefix`     | empty                     | Prepended to the version to make the tag, such as `v`.                      |
| `remote`        | `origin`                  | The remote that is pushed to and checked.                                   |
| `branch`        | the remote's default      | The only branch a release may be made from.                                 |
| `githubRelease` | `true`                    | Create a GitHub Release with the changelog entries, using the `gh` CLI.     |
