# Changelog

`spr` reads and rewrites one changelog file, `CHANGELOG.md` by default. It supports two styles of unreleased heading, and keeps the style it finds. To use [GitHub Release Notes](#github-release-notes) instead of a file, set `changelogFormat` in `spr.json`.

## Headings

A heading that names the version, which records the intended release while contributors add entries.

```markdown
## 1.3.0 (Next)
```

A plain heading, where the version is given when releasing.

```markdown
## Next
```

Released sections are `## 1.3.0 (2026/12/15)`, newest first, and `spr` does not touch them.

A heading can name a [prerelease](commands.md#prereleases), such as `## 1.3.0-rc.1 (Next)`.

## What Changes in a Release

The unreleased section becomes `## <version> (<date>)`, and its `- Your contribution here.` placeholder line is removed, so the released section lists only real entries. The entries, with their continuation lines, are the notes of the GitHub Release and of the release tag.

After the release, a new section is added above it: `## <next> (Next)`, where the next version is the release's patch version plus one, or `## Next`, with a placeholder line. After a prerelease, the next version is the next prerelease, so `## 1.3.0-rc.1 (2026/12/15)` is followed by `## 1.3.0-rc.2 (Next)`. Rename it to `## 1.3.0 (Next)` for the final release. Its notes are the entries since the prerelease. A changelog that had no placeholder gets none. Bullets with `-` or `*` and Windows line endings are kept.

An unreleased section with no entries stops the release, since a release without notes is probably a mistake.

## GitHub Release Notes

GitHub can [generate release notes](https://docs.github.com/en/repositories/releasing-projects-on-github/automatically-generated-release-notes) that list the merged pull requests, their authors, and new contributors, following the repository's `.github/release.yml`. To publish those instead of keeping a changelog, set the format in `spr.json`.

```json
{ "changelogFormat": "github-release-notes" }
```

The default format, `intridea`, is the changelog file described above. With `github-release-notes`, `spr` never reads or writes a changelog file, and leaves an existing one untouched. A `changelog` path is rejected, since it would be ignored, and the format needs the `github` destination, since the notes go to the GitHub Release.

- There is no heading to name the version, so give it: `major`, `minor`, `patch`, or an exact version.
- After every other check has passed, and before anything changes, `spr` asks GitHub's generate-notes API once, with `gh api`, for the remote's repository. The request names the new tag, which does not exist yet, the checked out commit as the target, and the highest release tag in the history of that commit as the previous tag. Tags are read from the local checkout, so it needs the full history and tags, which the reusable workflow fetches. Without a previous tag, GitHub picks its own starting point.
- A failed request, or notes with nothing but headings, comments, and GitHub's trailing `**Full Changelog**` link, stops the release before anything changes.
- The release uses the text it got, without surrounding blank lines, as the GitHub Release notes. It prints the text before the release edits, and keeps it in the message of the release tag, so a release that stops after the push can be finished with the same notes. See [RELEASING](../RELEASING.md#recovery).
- `--dry-run` asks for the notes too and prints them, so it needs the GitHub CLI to be signed in.
- The release commit changes only the files in `versionReferences` and `releaseReferences`. With none, there is no release commit, the checked out commit is tagged, and there is no next development commit.

The request uses the credentials of the GitHub CLI, `GH_TOKEN` in a workflow, and needs no permission beyond the `contents: write` that creating the release already needs. It creates no tag and no release.
