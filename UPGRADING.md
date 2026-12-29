# Upgrading

## Upgrading to 0.4.0

### Attested Images

- `build-provenance` attestations also cover the container images that a release publishes. Nothing changes without `attestations`, or without `containers` in `spr.json`.
- `publish-containers` with `attestations` only publishes images that have the attestation, and the inventory of the release needs it too. Leave `attestations` empty for a version released with an older `spr`, whose images have none.
- The `subjects` file of `--attestation-directory` lists checksums, one `<sha256>  <name>` line for each file and image, instead of paths. A workflow step of your own passes it to `subject-checksums` of `actions/attest`, instead of `subject-path`. With the reusable workflow or the action, use a `tool-ref` that matches it. Otherwise the attestation step fails, and nothing is published.
- `--attestation-directory` also gets a `kinds` file, with one kind on each line, and an `sbom` file for the `sbom` kind. A workflow step of your own that signs only build provenance can ignore these two files.

### Registry Login

- A stable release, its preflight, and a dry run stop when a login variable of a `containers` entry with `"auth": "variables"` is not set. `spr containers` fails for that registry. Before, a registry that lets anyone read a public repository, such as Docker Hub, let them continue without a login. Set the variables, also for a dry run in a fork. A prerelease publishes no image and needs no login.

### Attestation API

- `Attester.attest(_:sbom:)` takes `[AttestationSubject]` instead of `[URL]`, and the SBOM of the release, if it has one. A subject has a `name` and a `sha256`, and its `content` is a file or the index of an image.
- `WorkflowAttester` takes an `AttestationVerifier`, which has the `repository`, `signerRepository`, `runner`, and `root` that it took before, and the `kinds` to sign and check.
- `Attester` has a `kinds` property, which is build provenance unless your attester says otherwise.
- `ContainerPublishing` has a new `attestationSubjects`, which a publisher of your own must implement. Return an empty array to attest no images.

### References to Workflows

- A reference whose pattern matches in a file in `.github/workflows` stops the release, also when you release with your own credentials. Remove it from `spr.json`, and change the workflow yourself.

### Releases of a Branch

- A new version is compared with every release on the remote branch, also when the checkout lacks its tag. Before, only the tags in the checkout counted. Release a version higher than the latest release.

- Building a channel on a commit that already has a build finishes that build, also after a newer stable release. Before, it stopped, or made another build with a new version.

- The exact version of a channel's build, such as `spr release 1.3.0-next.14`, releases that build with the settings of the channel. Before, it was an ordinary prerelease, which pushed to the branch. It must be the next build of the channel, or the one that the commit already has.

### Releases Through Pull Requests

- Generated notes and the semantic workflow leave out pull requests and commits with the title `Release X.Y.Z`, whatever `branch-updates` is.
- `BranchUpdates` has the new case `pullRequest`, so an exhaustive `switch` handles it.
- `ReleaseHost` has the new methods `pullRequests(from:)` and `createPullRequest(_:)`. A host of your own needs them only to release through a pull request, and without them such a release stops before it changes anything.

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
