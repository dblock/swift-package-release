import Foundation
import Testing

@testable import SwiftPackageRelease

/// Checking a release without making it.
@Suite struct PreflightTests {
  let date = "2026/12/15"

  private func cli(_ repository: TestRepository, _ arguments: [String], runner: CommandRunner = ProcessRunner()) -> (Int32, String, String)
  {
    let output = Capture()
    let errors = Capture()
    let status = CLI.run(
      arguments: arguments, directory: repository.work, runner: runner, environment: [:], output: output.reporter,
      errorOutput: errors.reporter)
    return (status, output.text, errors.text)
  }

  @Test func passesAndChangesNothing() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let head = try repository.git.head()

    let (status, output, errors) = cli(repository, ["preflight"])

    #expect(status == 0, "\(errors)")
    #expect(output.contains("Verified push access to master."))
    #expect(output.contains("Preflight passed for 1.3.0 as tag 1.3.0 from master. Nothing was changed."))
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.gitRemote("rev-parse", "master") == head)
  }

  @Test(arguments: [["preflight"], ["release"], ["release", "--dry-run"]])
  func failsWithoutPushAccessBeforeAnythingChanges(_ arguments: [String]) throws {
    let repository = try TestRepository(configuration: #"{"destinations": []}"#)
    defer { repository.remove() }
    let head = try repository.git.head()
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push", "--dry-run"]) })

    let (status, _, errors) = cli(repository, arguments, runner: runner)

    #expect(status == 1)
    #expect(errors.hasPrefix("Cannot push to origin. The release needs write access. "))
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
  }

  private final class RecordedRules: RepositoryRulesChecking, @unchecked Sendable {
    var checked: [[String?]] = []

    func check(branch: String?, tag: String?) throws -> [String] {
      checked.append([branch, tag])
      return []
    }
  }

  @Test(arguments: [(#"{"destinations": []}"#, "master"), (#"{"destinations": [], "workflow": "semantic"}"#, nil as String?)])
  func readsBranchRulesOnlyWhenACommitIsPushed(_ configuration: String, _ branch: String?) throws {
    let repository = try TestRepository(configuration: configuration)
    defer { repository.remove() }
    try repository.write("feature.txt", "x")
    try repository.gitWork("add", "--all")
    try repository.gitWork("commit", "-m", "feat: add a thing.")
    try repository.gitWork("push", "origin", "HEAD:master")
    let rules = RecordedRules()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: nil, rules: rules,
      report: { _ in })

    try workflow.preflight(bump: .minor, date: date)

    #expect(rules.checked == [[branch, "1.3.0"]])
  }

  @Test func reportsAReleaseThatCannotBeMade() throws {
    let repository = try TestRepository(changelog: "## 1.3.0 (Next)\n\n- Your contribution here.\n")
    defer { repository.remove() }

    let (status, _, errors) = cli(repository, ["preflight"])

    #expect(status == 1)
    #expect(errors == "The next section of CHANGELOG.md has no entries.")
  }

  /// A release that stops in its preflight phase has failed. Preflight on its own, and a dry run, run no callbacks.
  @Test(arguments: [
    (["release", "--phase", "preflight"], 1), (["release", "--phase", "preflight", "--dry-run"], 0), (["preflight"], 0),
  ])
  func runsTheFailureCommandOnceOnlyWhenAsked(_ arguments: [String], _ runs: Int) throws {
    let repository = try TestRepository(
      changelog: "## 1.3.0 (Next)\n\n- Your contribution here.\n",
      configuration: #"{ "failure-command": ["sh", "-c", "echo $SPR_STATUS $SPR_ERROR >> .failures"] }"#)
    defer { repository.remove() }

    let (status, _, errors) = cli(repository, arguments)

    #expect(status == 1)
    #expect(errors == "The next section of CHANGELOG.md has no entries.")
    let written = (try? repository.read(".failures")) ?? ""
    #expect(written == String(repeating: "failure The next section of CHANGELOG.md has no entries.\n", count: runs))
  }

  @Test func namesThePlannedReleaseToTheFailureCommand() throws {
    let repository = try TestRepository(
      configuration: #"{ "destinations": [], "failure-command": ["sh", "-c", "echo $SPR_RELEASE_VERSION $SPR_TAG > .failures"] }"#)
    defer { repository.remove() }
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push", "--dry-run"]) })

    let (status, _, _) = cli(repository, ["release", "--phase", "preflight"], runner: runner)

    #expect(status == 1)
    #expect(try repository.read(".failures") == "1.3.0 1.3.0\n")
  }

  @Test(arguments: [(["release", "--phase", "preflight"], 1), (["preflight"], 0)])
  func runsTheFailureHookOnceInThePreflightPhase(_ arguments: [String], _ runs: Int) throws {
    let repository = try TestRepository(changelog: "## 1.3.0 (Next)\n\n- Your contribution here.\n")
    defer { repository.remove() }
    let log = Capture()
    let hooks = LifecycleHooks().onFailure { _, plan in log.reporter(plan?.version.description ?? "unplanned") }

    let status = CLI.run(
      arguments: arguments, directory: repository.work, runner: ProcessRunner(), environment: [:], hooks: hooks, output: { _ in },
      errorOutput: { _ in })

    #expect(status == 1)
    #expect(log.text == String(repeating: "unplanned", count: runs))
  }

  @Test func runsNoFailureCommandWhenPreflightPasses() throws {
    let repository = try TestRepository(configuration: #"{ "failure-command": ["sh", "-c", "exit 1"] }"#)
    defer { repository.remove() }

    let head = try repository.git.head()

    let (status, output, errors) = cli(repository, ["release", "--phase", "preflight"])

    #expect(status == 0, "\(errors)")
    #expect(!output.contains("Running sh"))
    #expect(try repository.git.head() == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test(arguments: [
    (["preflight", "--phase", "preflight"], "--phase is an option of release."),
    (["release", "--phase", "publish"], "--phase takes preflight, and \"publish\" is not that."),
    (
      ["release", "--phase", "preflight", "--attestations", "build-provenance", "--attestation-directory", "a"],
      "--phase preflight attests nothing, so it takes no --attestations."
    ),
  ])
  func rejectsAPhaseThatCannotRun(_ arguments: [String], _ message: String) throws {
    let repository = try TestRepository()
    defer { repository.remove() }

    let (status, _, errors) = cli(repository, arguments)

    #expect(status == 64)
    #expect(errors.hasPrefix(message))
  }

  /// The reusable workflow and the action run the preflight phase as a step, and skip the release when it fails.
  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func runsThePreflightPhaseInTheReleaseJobs(_ path: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)

    #expect(text.contains(#"--phase preflight --root "$SPR_ROOT" ${SPR_DRY_RUN:+"$SPR_DRY_RUN"}"#))
    // A step that runs after a failed preflight could run the callback again.
    let lines = text.components(separatedBy: "\n")
    let preflight = try #require(lines.firstIndex { $0.hasSuffix("- name: Preflight") })
    let release = try #require(lines.indices.first { $0 > preflight && lines[$0].contains("- name: ") })
    // The dry-run flag comes from the action's step, or from the job of the workflow.
    let environment = path == "action.yml" ? lines[preflight..<release] : lines[..<preflight]
    #expect(environment.contains { $0.contains("SPR_DRY_RUN: ${{ inputs.dry-run") })
    let after = try #require(lines.indices.first { $0 > release && lines[$0].contains("- name: ") } ?? lines.endIndex)
    let steps = lines[preflight..<after].joined(separator: "\n")
    for condition in ["always()", "failure()", "cancelled()", "continue-on-error"] { #expect(!steps.contains(condition)) }
  }

  /// The lockfile locks the tag in the workflow. The composite action names the same commit, because a project that runs it may have no lockfile.
  private static func attest(in path: String) -> String {
    path == "action.yml" ? "uses: actions/attest@1e69f48acb82d1966a394da916b4c1698aa569d6 # v4.2.2" : "uses: actions/attest@v4.2.2"
  }

  /// One step attests every file and image that `spr` hands over, and `publish-containers` checks what the release attested.
  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func attestsTheChecksumsThatTheReleaseHandsOver(_ path: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)

    #expect(text.contains(Self.attest(in: path)))
    #expect(text.contains("subject-checksums: ${{ steps.start.outputs.subjects }}"))
    #expect(text.contains(#"echo "subjects=$handoff/subjects""#))
    #expect(!text.contains("subject-path:"))
    let containers = try #require(text.components(separatedBy: "- name: ").first { $0.hasPrefix("Publish Container Images") })
    #expect(containers.contains("SPR_ATTESTATIONS: ${{ inputs.attestations }}"))
    #expect(containers.contains(#"${SPR_ATTESTATIONS:+--attestations "$SPR_ATTESTATIONS""#))
  }

  /// An SBOM step with an empty path would sign build provenance, and a skipped step must not count as an attestation.
  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func signsTheSBOMInAStepOfItsOwn(_ path: String) throws {
    let step = try step("Attest SBOM", of: path)
    #expect(step.contains("id: attest-sbom"))
    #expect(step.contains("if: steps.start.outputs.sbom != ''"))
    #expect(step.contains(Self.attest(in: path)))
    #expect(step.contains("subject-checksums: ${{ steps.start.outputs.subjects }}"))
    #expect(step.contains("sbom-path: ${{ steps.start.outputs.sbom }}"))
    #expect(try self.step("Attest Release Assets and Images", of: path).contains("if: steps.start.outputs.build-provenance == 'true'"))
    let finish = try self.step("Finish Release", of: path)
    #expect(finish.contains("SPR_BUILD_PROVENANCE: ${{ steps.attest.outcome }}"))
    #expect(finish.contains("SPR_SBOM: ${{ steps.attest-sbom.outcome }}"))
  }

  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func startsAStepForEachKind(_ path: String) throws {
    let start = try script(of: "Release Until Attestation", in: path)
    let block = try #require(start.range(of: "{\n  echo \"subjects=").map { String(start[$0.lowerBound...]) })
    for (kinds, sbom, expected) in [
      ("build-provenance\n", nil, ["build-provenance=true"]),
      ("sbom\n", "/tmp/a b/x.json\n", ["sbom=/tmp/a b/x.json"]),
      ("build-provenance\nsbom\n", "/tmp/x.json\n", ["build-provenance=true", "sbom=/tmp/x.json"]),
      ("sbom\n", "", []), ("sbom\n", nil, []),
    ] as [(String, String?, [String])] {
      let handoff = try self.handoff(kinds: kinds, sbom: sbom)
      defer { try? FileManager.default.removeItem(at: handoff.deletingLastPathComponent()) }
      let output = handoff.appendingPathComponent("output")
      try ProcessRunner().output(
        "bash", ["-eo", "pipefail", "-c", block], in: handoff, environment: ["handoff": handoff.path, "GITHUB_OUTPUT": output.path])
      let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n").map(String.init)
      #expect(lines == ["subjects=\(handoff.path)/subjects"] + expected + ["ready=true"])
    }
  }

  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func finishesOnlyWhenEveryKindIsAttested(_ path: String) throws {
    let finish = try script(of: "Finish Release", in: path)
    for (kinds, provenance, sbom, expected) in [
      ("build-provenance\n", "success", "skipped", "attested"), ("sbom\n", "skipped", "success", "attested"),
      ("build-provenance\nsbom\n", "success", "success", "attested"), ("build-provenance\nsbom\n", "success", "skipped", "failed"),
      ("build-provenance\nsbom\n", "success", "failure", "failed"), ("build-provenance\nsbom\n", "failure", "skipped", "failed"),
      ("sbom\n", "success", "skipped", "failed"), ("build-provenance\n", "cancelled", "skipped", "failed"),
      ("", "success", "success", "failed"),
    ] {
      let handoff = try self.handoff(kinds: kinds, sbom: nil)
      defer { try? FileManager.default.removeItem(at: handoff.deletingLastPathComponent()) }
      for (name, text) in [("status", "0\n"), ("printed", "0\n"), ("log", ""), ("pid", "0\n"), ("output", "pull-request=x\n")] {
        try text.write(to: handoff.appendingPathComponent(name), atomically: true, encoding: .utf8)
      }
      try ProcessRunner().output(
        "bash", ["-eo", "pipefail", "-c", finish], in: handoff,
        environment: [
          "SPR_HANDOFF": handoff.path, "RUNNER_TEMP": handoff.deletingLastPathComponent().path, "SPR_BUILD_PROVENANCE": provenance,
          "SPR_SBOM": sbom, "GITHUB_OUTPUT": handoff.appendingPathComponent("outputs").path,
        ])
      #expect(try String(contentsOf: handoff.appendingPathComponent("outputs"), encoding: .utf8) == "pull-request=x\n")
      let outcomes = ["attested", "failed"].filter { FileManager.default.fileExists(atPath: handoff.appendingPathComponent($0).path) }
      #expect(outcomes == [expected], "\(kinds) \(provenance) \(sbom)")
    }
  }

  /// A step's outputs are taken when it ends, so a release that runs on in the background reports to a file for the last step.
  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func hasThePullRequestAsAnOutput(_ path: String) throws {
    let start = try step("Release Until Attestation", of: path)
    #expect(start.contains(#"GITHUB_OUTPUT="$handoff/output" \"#))
    #expect(start.contains(#"touch "$handoff/output""#))
    #expect(try step("Release", of: path).contains("id: release\n"))
    #expect(try step("Finish Release", of: path).contains("id: finish\n"))
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    #expect(
      try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8).contains(
        "steps.release.outputs.pull-request || steps.start.outputs.pull-request || steps.finish.outputs.pull-request }}"))
  }

  /// After CI, `spr` decides whether the version is a channel build, and nothing is published before.
  @Test(arguments: [".github/workflows/release.yml", "action.yml"])
  func takesOnlyChannelBuildsAfterCI(_ path: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let names = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8).components(separatedBy: "- name: ")
      .dropFirst().map { String($0.prefix { $0 != "\n" }) }
    let check = try #require(names.firstIndex(of: "Check Channel"))
    #expect(names[check - 1] == "Build spr")
    #expect(try #require(names.firstIndex(of: "Publish Container Images")) > check)
    #expect(try #require(names.firstIndex(of: "Preflight")) > check)
    #expect(try step("Check Channel", of: path).contains("if: github.event_name == 'workflow_run'\n"))

    let repository = try TestRepository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let script = try script(of: "Check Channel", in: path)
    // A stand-in for the built program, which logs its arguments and refuses what the tests of the command refuse.
    let program = repository.directory.appendingPathComponent(path == "action.yml" ? "spr-build/release/spr" : "spr/.build/release/spr")
    try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
    for (status, message) in [(0, ""), (1, "After CI, version must be a prerelease channel in spr.json, such as next")] {
      try "#!/bin/sh\necho \"$@\"\nexit \(status)\n".write(to: program, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
      let result = try ProcessRunner().run(
        "bash", ["-eo", "pipefail", "-c", script], in: repository.work,
        environment: ["RUNNER_TEMP": repository.directory.path, "SPR_VERSION_INPUT": "1.3.0-next.1", "SPR_ROOT": "."])
      #expect(result.status == Int32(status))
      #expect(result.output.contains("channel 1.3.0-next.1 --root ."))
      #expect(result.error.hasPrefix(message))
    }
  }

  /// Builds of a channel wait for each other, whether `version` is its name or an exact version, and never replace a release.
  @Test func queuesBuildsAfterCITogether() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let text = try String(contentsOf: root.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)
    let group = try #require(text.components(separatedBy: "\n").first { $0.hasPrefix("  group: ") })
    #expect(group.contains("${{ github.event_name == 'workflow_run' && '-workflow-run' || '' }}"))
    #expect(!group.contains("inputs.version"))
  }

  /// Without the fallback, an empty input would skip the environment and its reviewers.
  @Test func runsInReleaseEnvironmentUnlessCallerChoosesAnother() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let text = try String(contentsOf: root.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)
    let input = try #require(text.components(separatedBy: "\n      environment:\n").dropFirst().first)
    #expect(input.components(separatedBy: "\n").prefix(3).contains("        default: release"))
    #expect(text.contains("\n    environment: ${{ inputs.environment || 'release' }}\n"))
  }

  private func step(_ name: String, of path: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    return try #require(text.components(separatedBy: "- name: ").first { $0.hasPrefix(name + "\n") }, "\(name) in \(path)")
  }

  /// The script of a step, without its indentation.
  private func script(of name: String, in path: String) throws -> String {
    let lines = try #require(try step(name, of: path).components(separatedBy: "run: |\n").dropFirst().first).components(separatedBy: "\n")
    let indent = try #require(lines.first).prefix { $0 == " " }.count
    return lines.prefix { $0.isEmpty || $0.prefix(indent).allSatisfy { $0 == " " } }.map { String($0.dropFirst(indent)) }
      .joined(separator: "\n")
  }

  private func handoff(kinds: String, sbom: String?) throws -> URL {
    let handoff = FileManager.default.temporaryDirectory.appendingPathComponent("spr-handoff-test-\(UUID().uuidString)")
      .appendingPathComponent("spr-attest")
    try FileManager.default.createDirectory(at: handoff, withIntermediateDirectories: true)
    try kinds.write(to: handoff.appendingPathComponent("kinds"), atomically: true, encoding: .utf8)
    try sbom?.write(to: handoff.appendingPathComponent("sbom"), atomically: true, encoding: .utf8)
    return handoff
  }

  @Test func takesNoDryRun() throws {
    let repository = try TestRepository()
    defer { repository.remove() }

    let (status, _, errors) = cli(repository, ["preflight", "--dry-run"])

    #expect(status == 64)
    #expect(errors.hasPrefix("preflight changes nothing, so it has no --dry-run."))
  }
}

/// Reading the repository rules that would reject a release push.
@Suite struct RepositoryRulesTests {
  /// Answers `gh api` by endpoint.
  private struct API: CommandRunner {
    var answers: [String: String] = [:]
    var failures: [String: String] = [:]
    var signing = false

    func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
      if executable == "git" { return CommandResult(status: 0, output: signing ? "true\n" : "false\n", error: "") }
      let endpoint = arguments.first { $0.hasPrefix("repos/") } ?? ""
      let path = String(endpoint.dropFirst("repos/owner/name/".count).prefix { $0 != "?" })
      if let error = failures[path] { return CommandResult(status: 1, output: "", error: error) }
      return CommandResult(status: 0, output: answers[path] ?? "", error: "")
    }
  }

  private func rules(_ api: API) -> GitHubRepositoryRules {
    GitHubRepositoryRules(runner: api, root: URL(fileURLWithPath: "/"), repository: "owner/name")
  }

  private func ruleset(_ rule: String, bypass: String = "never", include: String = "~ALL", exclude: String = "") -> String {
    """
    {"name": "Protect", "enforcement": "active", "current_user_can_bypass": "\(bypass)", "rules": [{"type": "\(rule)"}],
     "conditions": {"ref_name": {"include": ["\(include)"], "exclude": [\(exclude)]}}}
    """
  }

  @Test func passesWithoutRules() throws {
    let report = try rules(API(answers: ["branches/main": "false"])).check(branch: "main", tag: "1.0.0")

    #expect(report == ["Verified that no GitHub rule blocks pushing main and tag 1.0.0."])
  }

  @Test func namesTheBranchAndTagRulesThatBlock() {
    let api = API(answers: [
      "rules/branches/main": "1 pull_request\n1 deletion\n", "rulesets/1": ruleset("pull_request"), "rulesets": "2\n",
      "rulesets/2": ruleset("creation", include: "refs/tags/*"),
    ])

    let error = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }

    #expect(
      error?.message
        == "GitHub rules would reject the release push: branch main: ruleset \"Protect\" requires pull_request; tag 1.0.0: ruleset \"Protect\" requires creation. A pull request satisfies the rules of main: set branch-updates to pull-request in spr.json, grant pull-requests: write to the release job, and allow GitHub Actions to create pull requests in the Actions settings of the repository. Or set branch-updates to none in spr.json, which pushes only the tag. Either way, the rules must allow the release to create the tag."
    )
  }

  @Test(arguments: ["pull_request", "required_status_checks", "required_deployments", "merge_queue"])
  func recommendsAPullRequestThatSatisfiesTheRule(_ rule: String) {
    let api = API(answers: ["rules/branches/main": "1 \(rule) false\n", "rulesets/1": ruleset(rule, bypass: "pull_requests_only")])

    let message = thrownError { try rules(api).check(branch: "main", tag: nil) }?.message

    #expect(message?.contains("requires \(rule). A pull request satisfies the rules of main: set branch-updates to pull-request") == true)
    #expect(message?.hasSuffix("Or set branch-updates to none in spr.json, which pushes only the tag.") == true)
  }

  @Test(arguments: ["required_signatures", "update"])
  func namesTheRuleThatAPullRequestDoesNotSatisfy(_ rule: String) {
    let api = API(answers: [
      "rules/branches/main": "1 pull_request\n1 \(rule)\n2 \(rule)\n", "rulesets/1": ruleset(rule), "rulesets/2": ruleset(rule),
    ])

    let message = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }?.message

    #expect(
      message?.hasSuffix(
        "Setting branch-updates to pull-request does not help, because a pull request does not satisfy \(rule). Or set branch-updates to none in spr.json, which pushes only the tag."
      ) == true)
  }

  @Test func namesTheRuleThatRefusesTheBranchOfThePullRequest() {
    let api = API(answers: [
      "rules/branches/main": "1 pull_request\n", "rules/branches/release/1.0.0": "2 creation\n", "rulesets/1": ruleset("pull_request"),
      "rulesets/2": ruleset("creation", include: "refs/heads/release/*"),
    ])

    let message = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }?.message

    #expect(
      message?.contains(
        "does not help, because GitHub rules would also reject the branch of the pull request: branch release/1.0.0: ruleset \"Protect\" requires creation. Or set"
      ) == true)
  }

  @Test func namesTheOptionOfStatusChecksOnTheBranchOfThePullRequest() {
    let api = API(answers: [
      "rules/branches/main": "1 required_status_checks false\n", "rules/branches/release/1.0.0": "1 required_status_checks false\n",
      "rulesets/1": ruleset("required_status_checks"),
    ])

    let message = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }?.message

    #expect(message?.contains("A pull request satisfies the rules of main") == true)
    #expect(message?.contains("Also turn on \"Do not require status checks on creation\", because of branch release/1.0.0") == true)
  }

  @Test func saysWhenTheRulesOfTheBranchOfThePullRequestCannotBeRead() {
    let api = API(
      answers: ["rules/branches/main": "1 pull_request\n", "rulesets/1": ruleset("pull_request")],
      failures: ["rules/branches/release/1.0.0": "gh: Server Error (HTTP 500)"])

    let message = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }?.message

    #expect(message?.contains("The rules of release/1.0.0 could not be read, and must allow the release to create it.") == true)
  }

  @Test func givesNoAdviceForATagRule() {
    let api = API(answers: ["rulesets": "2\n", "rulesets/2": ruleset("creation")])

    #expect(
      thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }?.message
        == "GitHub rules would reject the release push: tag 1.0.0: ruleset \"Protect\" requires creation.")
  }

  @Test(arguments: [
    ("always", "~ALL", ""), ("never", "refs/tags/v*", ""), ("never", "~ALL", "\"refs/tags/1.*\""),
  ])
  func allowsATagRuleThatDoesNotApply(_ bypass: String, _ include: String, _ exclude: String) throws {
    let api = API(answers: [
      "rulesets": "2\n", "rulesets/2": ruleset("creation", bypass: bypass, include: include, exclude: exclude),
    ])

    #expect(try rules(api).check(branch: nil, tag: "1.0.0") == ["Verified that no GitHub rule blocks pushing tag 1.0.0."])
  }

  @Test(arguments: [true, false])
  func allowsSignatureRulesWhenGitSigns(_ signing: Bool) {
    let api = API(
      answers: [
        "rules/branches/main": "1 required_signatures\n", "rulesets/1": ruleset("required_signatures"), "rulesets": "1\n",
      ], signing: signing)

    let error = thrownError { try rules(api).check(branch: "main", tag: "1.0.0") }

    #expect((error == nil) == signing)
  }

  @Test(arguments: ["creation", "update", "non_fast_forward", "required_signatures"])
  func namesATagRuleThatBlocksAFloatingTag(_ rule: String) {
    let api = API(answers: ["rulesets": "1\n", "rulesets/1": ruleset(rule)], signing: true)

    let error = thrownError { try rules(api).check(floatingTags: ["v1"]) }

    #expect(error?.message == "GitHub rules would reject moving the floating tags: tag v1: ruleset \"Protect\" requires \(rule).")
  }

  @Test func warnsAboutClassicBranchProtection() throws {
    let report = try rules(API(answers: ["branches/main": "true"])).check(branch: "main", tag: nil)

    #expect(report.last?.hasPrefix("Warning: main has branch protection") == true)
    #expect(report.last?.contains("If it requires pull requests or status checks, set branch-updates to pull-request in spr.json") == true)
    #expect(report.last?.hasSuffix("Or set branch-updates to none in spr.json, which pushes only the tag.") == true)
  }

  @Test func takesARepositoryWithoutRulesetsAsUnruled() throws {
    let api = API(failures: ["rulesets": "gh: Upgrade to GitHub Pro (HTTP 403)"])

    #expect(try !rules(api).check(branch: nil, tag: "1.0.0").isEmpty)
  }

  @Test func failsWhenTheRulesCannotBeRead() {
    let api = API(failures: ["rulesets": "gh: Bad credentials (HTTP 401)"])

    let error = thrownError { try rules(api).check(branch: nil, tag: "1.0.0") }

    #expect(error?.message == "Cannot read the GitHub rules of owner/name: gh: Bad credentials (HTTP 401)")
  }
}
