# Changelog

`spr` reads and rewrites one changelog file, `CHANGELOG.md` by default. It supports two styles of unreleased heading, and keeps the style it finds.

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

## What Changes in a Release

The unreleased section becomes `## <version> (<date>)`, and its `- Your contribution here.` placeholder line is removed, so the released section lists only real entries. The entries, with their continuation lines, are the notes of the GitHub Release.

After the release, a new section is added above it: `## <next> (Next)`, where the next version is the release's patch version plus one, or `## Next`, with a placeholder line. A changelog that had no placeholder gets none. Bullets with `-` or `*` and Windows line endings are kept.

An unreleased section with no entries stops the release, since a release without notes is probably a mistake.
