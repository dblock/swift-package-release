# Lifecycle Hooks

To run Swift code around the [steps of a release](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#hooks-and-callbacks), make an executable that depends on the `SwiftPackageRelease` library and hands its hooks to `CLI.run`. It takes the same arguments as `spr`.

```swift
import Foundation
import SwiftPackageRelease

let hooks = LifecycleHooks()
  .after(.prepare) { context in
    let section = try MarkdownSection("## Release Status")
    try section.edit(context.root.appendingPathComponent("README.md")) {
      try section.replacingBody(in: $0, with: "The current release is \(context.plan.version).")
    }
  }
  .onSuccess { plan in print("Announce \(plan.version).") }

exit(
  CLI.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
    hooks: hooks,
    output: { print($0) },
    errorOutput: { FileHandle.standardError.write(Data("\($0)\n".utf8)) }))
```

Keep the executable in a package of its own, so that the released package gains no dependency, and run it with `swift run --package-path BuildTools release release` in place of `spr release`. The [reusable workflow and the composite action](../RELEASING.md#releasing-another-package) build `spr` itself and run no hooks, so run your executable from a job of your own.

## Steps and Order

`before` and `after` add a hook and return new hooks, so keep the returned value. The hooks of a step run in the order they were added, and only when the release performs the step.

| Step | What It Surrounds | A Dry Run |
| ---- | ----------------- | --------- |
| `prepare` | Dating the changelog and setting the version references. | Runs |
| `validate` | The `validation` commands. | Runs |
| `commit` | The release commit, when there is something to commit. | Runs |
| `build` | Building, checking and attesting the assets, and attesting the container images, when `spr.json` has `assets`. | Runs |
| `tag` | Tagging the release. | Skips |
| `push` | Pushing the release commit and the tag. | Skips |
| `host` | The GitHub Release and its assets. | Skips |
| `next` | The next development version, unless `next-version` is `disabled`. | Skips |
| `verify` | Checking the tag, the branch and the GitHub Release. | Skips |
| `publish` | Publishing the container images. | Skips |

A hook gets a `ReleaseHookContext` with the `step`, the `plan` of the release, `root`, which is the directory of the package, a command `runner`, `report` to print a line, and `dryRun`. In a dry run, `root` is in a temporary worktree, so write there and not to the current directory.

`onSuccess` adds a hook that runs once after a release succeeds, with its plan, and `onFailure` one that runs once after it fails, with the error and the plan when one was made. They run before the `success-command` and `failure-command` [commands](configuration.md#callbacks), never in a dry run. `onFailure` also runs when [`spr release --phase preflight`](commands.md#preflight) fails, with no plan if planning failed, and never for `spr preflight`.

A build of a [prerelease channel](commands.md#prerelease-channels) runs `prepare` when there are version references or `prepare` hooks, and no `next` or `publish`. A rerun that [finishes a release](commands.md#safe-rerun) runs the hooks of the steps it still performs.

`context.sourceDateEpoch` is the value of `SOURCE_DATE_EPOCH` that the build and package commands get, for a hook that builds a file such as an [SBOM](configuration.md#sbom). It is the same in a rerun. It is set for the steps up to `build`, and nil for later ones.

## Edits and Failures

Files that hooks around `prepare` change go into the release commit, and files that hooks before `next` change go into the development commit. With [`tag-updates`](configuration.md#tag-on-the-source-commit) set to `none`, a changed file stops the release. Other hooks must leave files unchanged. A hook or a package command that makes a commit after the release commit stops the release before the push, since the tag and the assets must be of the release commit. A hook that moves or deletes the tag stops it too. A hook may only change files in the directory of the package.

A hook that throws stops the release as a failure of its step would. Before the push, `spr` removes the tag and the release commit, restores the files, and leaves a new file that a hook made. After the push, run the release again to finish it. A hook may then run a second time, so make it safe to repeat. When nothing of the release is missing, the error says so, and the hooks after the failed one do not run. A rerun starts the next development version only when there are version references or a changelog section to start, so do not let hooks before `next` be all that it changes.
