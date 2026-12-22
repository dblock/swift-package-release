# Testing Your Release Setup

The `SwiftPackageReleaseTesting` library runs a real release of a throwaway project, with your `spr.json`, changelog and [hooks](hooks.md), and publishes nothing.

```swift
.testTarget(
  name: "ReleaseTests",
  dependencies: [.product(name: "SwiftPackageReleaseTesting", package: "swift-package-release")])
```

```swift
import Foundation
import SwiftPackageRelease
import SwiftPackageReleaseTesting
import Testing

@Test func releasesTheProject() throws {
  let project = try ReleaseTestProject()
  defer { project.remove() }
  try project.write("CHANGELOG.md", "# Changelog\n\n## 1.0.0 (Next)\n\n- First release.\n- Your contribution here.\n")
  try project.commit()

  try project.release()

  #expect(project.host.releases.map(\.tag) == ["1.0.0"])
  #expect(try project.remoteFile("master", "CHANGELOG.md").contains("## 1.0.1 (Next)"))
}
```

## The Project

`ReleaseTestProject(branch:repository:)` creates an empty checkout and a local bare `origin`, which looks to `spr` like the GitHub repository `example/example`. Call `remove()` to delete both.

| Member | What It Does |
| ------ | ------------ |
| `write(_:_:)` | Writes a file, creating its directories. |
| `copy(_:from:)` | Copies files of your project, such as `spr.json` and `CHANGELOG.md`, keeping their relative paths. Neither follows symbolic links. |
| `commit(_:)` | Commits every change and pushes the branch. |
| `git(_:)` | Runs Git in the checkout. |
| `remoteFile(_:_:)` | Reads a file of a tag or a branch from `origin`. |
| `release(bump:channel:date:dryRun:hooks:report:)` | Releases as `spr release` does, and returns the plan. |

## What Is Simulated

- `host` records the GitHub Releases and their assets. Set `host.failure` to test a release that stops after the push, then release the same version again to finish it.
- `index` lists the package already. Set `index.status` to `unknown` to see it submitted, and read `index.submissions`.
- `containers` records the versions that would be published, without reading images.
- With `"changelog-format": "github-release-notes"`, the notes are a fixed line.

`runner` runs commands without your global and system Git configuration and without the `GIT_` variables that your shell or a Git hook sets, so nothing is signed, and it refuses `gh`. The `validation`, `package-command` and other commands of `spr.json` really run, so give a test project quick ones.

This is not a sandbox. Your commands and hooks can still reach the network. Attestations, downloads and repository rules are not simulated, and a configuration with `download` entries fails.
