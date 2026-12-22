# Upgrading

## Upgrading to 0.3.0

`spr` now uses the [common names](https://github.com/dblock/releases-as-code/blob/master/design/names.md) of the Releases as Code libraries. The old names no longer work. Releases do what they did before. Some of the old names were only on `master` and never in a release.

### Workflow, Action, and Command Line

| Old | New |
| --- | --- |
| `bump` input | `version` |
| `directory` input | `root` |
| `spr-repository` input | `tool-repository` |
| `spr-ref` input | `tool-ref` |
| `--directory` | `--root` |

### `spr.json`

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

### Environment Variables

| Old | New |
| --- | --- |
| `SPR_RELEASE_TAG` | `SPR_TAG` |
| `SPR_ARTIFACT_DIRECTORY` | `SPR_ASSET_DIRECTORY` |

The `{artifact-directory}` placeholder keeps its name.

### Swift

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
