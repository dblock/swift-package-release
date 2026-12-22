# Upgrading

## Upgrading to 0.3.0

### Behavior Changes

- With the `semantic` workflow, no next development version is started after a release, so version references keep the released version. Set `"next-version": "patch"` in `spr.json` to keep starting it.
- A new version must be higher than every release in the history of the checked out branch, no longer than every release in the repository. A shallow clone is refused, so check out all history.
- A build of a prerelease channel is compared with the stable releases of its branch only. A prerelease such as `1.3.0-rc.1` no longer blocks a build. A commit older than a release now builds when its next release is higher than that release, such as `2.0.0` after `1.3.0`.
- The reusable workflow and the action run `spr release --phase preflight` before releasing. A release that preflight stops runs `failure-command`, except in a dry run. With `tool-ref`, build `spr` 0.3.0 or later.
- Build and package commands run with `SOURCE_DATE_EPOCH` set to the committer time of the source commit, replacing any value of yours.

### Names

`spr` now uses the [common names](https://github.com/dblock/releases-as-code/blob/master/design/names.md) of the Releases as Code libraries. The old names no longer work. Releases do what they did before. Some of the old names were only on `master` and never in a release.

#### Workflow, Action, and Command Line

| Old | New |
| --- | --- |
| `bump` input | `version` |
| `directory` input | `root` |
| `spr-repository` input | `tool-repository` |
| `spr-ref` input | `tool-ref` |
| `--directory` | `--root` |

#### `spr.json`

`spr` rejects the old keys as unknown.

| Old | New |
| --- | --- |
| `changelogFormat` | `changelog-format` |
| `nextVersion` | `next-version` |
| `floatingTags` | `floating-tags` |
| `tagPrefix` | `tag-prefix` |
| `versionReferences` | `version-references` |
| `releaseReferences` | `release-references` |
| `packageCommand` | `package-command` |
| `artifactCheckCommand` | `artifact-check-command` |
| `verificationAttempts` | `verification-attempts` |
| `verificationDelaySeconds` | `verification-delay-seconds` |
| `usernameVariable` | `username-variable` |
| `tokenVariable` | `token-variable` |
| `branch` | `default-branch` |
| `validate` | `validation` |
| `success` | `success-command` |
| `failure` | `failure-command` |
| `"workflow": "standard"` | `"workflow": "numeric"` |

#### Environment Variables

| Old | New |
| --- | --- |
| `SPR_RELEASE_TAG` | `SPR_TAG` |
| `SPR_ARTIFACT_DIRECTORY` | `SPR_ASSET_DIRECTORY` |

The `{artifact-directory}` placeholder keeps its name.

#### Swift

| Old | New |
| --- | --- |
| `Configuration.branch` | `Configuration.defaultBranch` |
| `Configuration.validate` | `Configuration.validation` |
| `Configuration.success` | `Configuration.successCommand` |
| `Configuration.failure` | `Configuration.failureCommand` |
| `Configuration.Workflow.standard` | `Configuration.Workflow.numeric` |
| `GitHubGeneratedNotes` | `GitHubReleaseNotes` |
| `ReleaseHooks` | `LifecycleHooks` |
| `ContainerTarget.Auth` | `ContainerAuth` |
