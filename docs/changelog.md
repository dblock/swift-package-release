# Changelog

`spr` releases one changelog file, `CHANGELOG.md` by default, in the Intridea or [Keep a Changelog](#keep-a-changelog) format. Or it uses [GitHub Release Notes](#github-release-notes). See [Changelogs](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#changelogs) for the rules shared with other libraries.

## Format Detection

The default `changelog-format`, `automatic`, reads the release headings. `## Next`, `## 1.3.0 (Next)`, and `## 1.2.0 (2026/12/15)` mean Intridea. `## [Unreleased]` and `## [1.2.0] - 2026-12-15` mean Keep a Changelog. A file with both, or neither, stops the release. Set `intridea` or `keep-a-changelog` to choose.

## Intridea Headings

Name the version in the heading to record the intended release.

```markdown
## 1.3.0 (Next)
```

Or leave it out, and give the version when releasing.

```markdown
## Next
```

Released sections are `## 1.3.0 (2026/12/15)`, newest first, and `spr` does not touch them.

A heading can name a [prerelease](commands.md#prereleases), such as `## 1.3.0-rc.1 (Next)`.

## What Changes in a Release

The unreleased section becomes `## <version> (<date>)`, and its `- Your contribution here.` placeholder line is removed, so the released section lists only real entries. The entries, with their continuation lines, are the notes of the GitHub Release and of the release tag.

After the release, a new section is added above it: `## <next> (Next)`, where the next version is the release's patch version plus one, or `## Next`, with a placeholder line. After a prerelease, the next version is the next prerelease, so `## 1.3.0-rc.1 (2026/12/15)` is followed by `## 1.3.0-rc.2 (Next)`. Rename it to `## 1.3.0 (Next)` for the final release. Its notes are the entries since the prerelease. A changelog that had no placeholder gets none. Bullets with `-` or `*` and Windows line endings are kept.

With [`next-version`](configuration.md#other-options) set to `disabled`, no section is added, and there is no second commit. An unreleased section with no entries stops the release.

## Keep a Changelog

```markdown
# Changelog

## [Unreleased]

### Fixed

- Fixed a thing.

[Unreleased]: https://github.com/owner/repo/compare/1.2.0...main
```

The heading does not name a version, so give it: `major`, `minor`, `patch`, or an exact version. The release turns `## [Unreleased]` into `## [1.3.0] - 2026-12-15`, and the whole section, categories included, is the release notes. A section with only headings stops the release, and so does a version that already has a section. Afterwards an empty `## [Unreleased]` section is added above it.

A `- Your contribution here.` line is optional. When present it is removed from the release, along with every category that has no entries, and added to the next section. Categories are not copied to the next section.

An `[Unreleased]:` link is optional. It must end in `/compare/<tag>...<branch>`. The release points it at the new tag, with `tag-prefix`, and adds a `[1.3.0]:` comparison link below it. Before the first release it can instead end in `/commits/<branch>`, and the new version then links to its release page. Any other shape, or a second `[Unreleased]:` link, stops the release before anything changes.

## GitHub Release Notes

GitHub can [generate release notes](https://docs.github.com/en/repositories/releasing-projects-on-github/automatically-generated-release-notes) that list the merged pull requests, their authors, and new contributors, following the repository's `.github/release.yml`. To publish those instead of keeping a changelog, set the format in `spr.json`.

```json
{ "changelog-format": "github-release-notes" }
```

With `github-release-notes`, `spr` never reads or writes a changelog file, and leaves an existing one untouched. A `changelog` path is rejected, since it would be ignored, and the format needs the `github` destination, since the notes go to the GitHub Release.

- There is no heading to name the version, so give it: `major`, `minor`, `patch`, or an exact version.
- `spr` asks GitHub's generate-notes API once, before anything changes, for the changes from the highest release tag in the history of the checked out commit. Without one, GitHub picks the starting point. It reads tags from the checkout, so fetch the full history and tags, as the reusable workflow does.
- A failed request, or notes with nothing but headings, comments, and GitHub's `**Full Changelog**` link, stops the release before anything changes.
- The notes are printed before anything changes, and kept in the release tag, so a [rerun](commands.md#safe-rerun) publishes the same text.
- [Release pull requests](configuration.md#releases-through-pull-requests) are left out, and do not count when the notes are empty otherwise.
- `--dry-run` asks for the notes too and prints them, so it needs the GitHub CLI to be signed in.
- The release commit changes only the files in `version-references` and `release-references`. With none, there is no release commit, the checked out commit is tagged, and there is no next development commit.

The request uses the credentials of the GitHub CLI, `GH_TOKEN` in a workflow, and needs no permission beyond the `contents: write` that creating the release already needs. It creates no tag and no release.
