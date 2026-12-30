import Foundation
import Testing

@testable import SwiftPackageRelease

/// The `commit` input, which releases an earlier commit of the dispatched branch.
@Suite struct CommitInputTests {
  private static let paths = [".github/workflows/release.yml", "action.yml"]

  private func text(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  /// The steps, each from its name on.
  private func steps(_ path: String) throws -> [String] {
    try text(path).components(separatedBy: "- name: ").dropFirst().map { String($0) }
  }

  private func script(_ path: String) throws -> String {
    let step = try #require(try steps(path).first { $0.hasPrefix("Check Commit Input\n") })
    let lines = try #require(step.components(separatedBy: "run: |\n").dropFirst().first).components(separatedBy: "\n")
    let indent = try #require(lines.first).prefix { $0 == " " }.count
    return lines.prefix { $0.isEmpty || $0.prefix(indent).allSatisfy { $0 == " " } }.map { String($0.dropFirst(indent)) }
      .joined(separator: "\n")
  }

  /// Runs the check as a dispatch of `master` at `sha`, in a repository whose Git configuration no test shares.
  private func check(
    _ path: String, _ repository: TestRepository, commit: String, sha: String, in directory: URL? = nil,
    environment: [String: String] = [:], script: String? = nil
  ) throws -> CommandResult {
    try ProcessRunner().run(
      "bash", ["-eo", "pipefail", "-c", script ?? self.script(path)], in: directory ?? repository.work,
      environment: [
        "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REF": "refs/heads/master", "GITHUB_REF_NAME": "master", "GITHUB_SHA": sha,
        "GITHUB_WORKSPACE": (directory ?? repository.work).path, "SPR_COMMIT": commit, "SPR_ROOT": ".", "SPR_PUBLISH_CONTAINERS": "",
        "GIT_CONFIG_GLOBAL": repository.directory.appendingPathComponent("gitconfig").path,
      ].merging(environment) { $1 })
  }

  /// A branch that moved past `source`, which is checked out without a branch, as `actions/checkout` does.
  private func moved(
    changelog: String = TestRepository.changelog, files: [String: String] = [:], configuration: String? = nil
  ) throws -> (repository: TestRepository, source: String, tip: String) {
    let repository = try TestRepository(changelog: changelog, files: files, configuration: configuration)
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
    let source = try repository.git.head()
    try repository.write("later.txt", "later\n")
    try repository.commit("Later work")
    let tip = try repository.git.head()
    try repository.gitWork("checkout", "--quiet", "--detach", source)
    return (repository, source, tip)
  }

  private func cli(_ repository: TestRepository, _ arguments: String...) -> (status: Int32, errors: String) {
    let errors = Capture()
    let status = CLI.run(
      arguments: arguments, directory: repository.work, runner: ProcessRunner(), environment: [:], output: Capture().reporter,
      errorOutput: errors.reporter)
    return (status, errors.text)
  }

  // MARK: The Check

  @Test(arguments: paths)
  func acceptsAnEarlierCommitAndNamesItsBranch(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }

    let result = try check(path, repository, commit: source, sha: tip)

    #expect(result.status == 0, "\(result.error)")
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == source)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }

  @Test(arguments: paths)
  func acceptsTheDispatchedCommit(_ path: String) throws {
    let (repository, _, tip) = try moved()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "--detach", tip)

    #expect(try check(path, repository, commit: tip, sha: tip).status == 0)
  }

  @Test(arguments: paths)
  func refusesAnythingButADispatchOfABranch(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }

    for environment in [
      ["GITHUB_EVENT_NAME": "push"], ["GITHUB_EVENT_NAME": "workflow_run"], ["GITHUB_EVENT_NAME": "schedule"],
      ["GITHUB_REF": "refs/tags/1.2.0", "GITHUB_REF_NAME": "1.2.0"],
    ] {
      let result = try check(path, repository, commit: source, sha: tip, environment: environment)
      #expect(result.status == 1)
      #expect(result.error.hasPrefix("commit needs a manual dispatch of a branch."))
    }
  }

  @Test(arguments: paths)
  func refusesToPublishImages(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }

    let result = try check(path, repository, commit: source, sha: tip, environment: ["SPR_PUBLISH_CONTAINERS": "1.2.0"])

    #expect(result.status == 1)
    #expect(result.error.hasPrefix("publish-containers releases nothing"))
  }

  @Test(arguments: paths)
  func refusesAnythingButAFullLowercaseSHA(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }

    for commit in ["master", "HEAD", String(source.prefix(12)), String(repeating: "A", count: 40), source + "\n", "$(touch injected)"] {
      let result = try check(path, repository, commit: commit, sha: tip)
      #expect(result.status == 1, "\(commit)")
      #expect(result.error.hasPrefix("commit must be a full 40-character commit SHA in lowercase."), "\(commit)")
    }
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("injected").path))
  }

  @Test(arguments: paths)
  func refusesACommitThatIsNotCheckedOut(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "--detach", tip)

    let result = try check(path, repository, commit: source, sha: tip)

    #expect(result.status == 1)
    #expect(result.error.hasPrefix("The checkout is at \(tip), not at commit \(source)."))
  }

  @Test(arguments: paths)
  func refusesACommitOutsideTheHistory(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-b", "topic")
    try repository.write("topic.txt", "topic\n")
    try repository.commit("Topic", push: false)
    let topic = try repository.git.head()

    // A commit of another branch, one pushed after the dispatch, and a dispatched commit that the checkout lacks.
    for (commit, sha) in [(topic, tip), (tip, source), (source, String(repeating: "f", count: 40))] {
      try repository.gitWork("checkout", "--quiet", "--detach", commit)
      let result = try check(path, repository, commit: commit, sha: sha)
      #expect(result.status == 1)
      #expect(result.error.contains("Commit \(commit) is not in the history of master at \(sha)"))
      #expect(thrownError { _ = try repository.git.currentBranch() } != nil)
    }
  }

  @Test(arguments: paths)
  func refusesAShallowCheckout(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }
    let shallow = repository.directory.appendingPathComponent("shallow")
    try repository.git(in: repository.directory, "init", "--quiet", shallow.path)
    for commit in [tip, source] {
      try repository.git(in: shallow, "fetch", "--quiet", "--depth=1", "file://\(repository.remote.path)", commit)
    }
    try repository.git(in: shallow, "checkout", "--quiet", "--detach", source)

    let result = try check(path, repository, commit: source, sha: tip, in: shallow)

    #expect(result.status == 1)
    #expect(result.error.contains("or the checkout lacks that history"))
  }

  /// The files of a commit can hold a repository that says the commit is in the history, and whose configuration runs a command.
  @Test(arguments: paths, ["package", "package/nested"])
  func refusesARepositoryInTheFilesOfTheCommit(_ path: String, _ root: String) throws {
    let (repository, planted, tip, marker) = try plantedRepository()
    defer { repository.remove() }

    // Without the guard, the planted repository passes the check and runs its command.
    let unguarded = try script(path).replacingOccurrences(of: "*/.git/*", with: "*")
    let deceived = try check(path, repository, commit: planted, sha: tip, environment: ["SPR_ROOT": root], script: unguarded)
    #expect(deceived.status == 0, "\(deceived.error)")
    #expect(FileManager.default.fileExists(atPath: marker.path))
    try FileManager.default.removeItem(at: marker)
    try repository.gitWork("checkout", "--quiet", "--force", "--detach", planted)

    // The guard also holds when Git takes the checkout for another user's, as in a container.
    for environment in [[:], ["GIT_TEST_ASSUME_DIFFERENT_OWNER": "1"]] {
      let result = try check(
        path, repository, commit: planted, sha: tip, environment: environment.merging(["SPR_ROOT": root]) { $1 })
      #expect(result.status != 0)
      if environment.isEmpty { #expect(result.error.hasPrefix("Git finds the repository of \(root) at "), "\(result.error)") }
      #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
  }

  /// The shell drops the newline at the end of the path that Git prints, which then names the repository of the checkout, or none.
  @Test(arguments: paths, [".git\n", "e/.git\n"])
  func refusesARepositoryWhoseNameEndsInANewline(_ path: String, _ name: String) throws {
    let (repository, planted, tip, marker) = try plantedRepository(name)
    defer { repository.remove() }
    try #require(FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("package/HEAD").path))

    // When Git looks for the repository again instead, the planted one passes the check and runs its command.
    let again = try script(path).replacingOccurrences(of: #"--git-dir="$directory""#, with: #"-C "$SPR_ROOT""#)
    let deceived = try check(path, repository, commit: planted, sha: tip, environment: ["SPR_ROOT": "package"], script: again)
    #expect(deceived.status == 0, "\(deceived.error)")
    #expect(FileManager.default.fileExists(atPath: marker.path))
    try FileManager.default.removeItem(at: marker)
    try repository.gitWork("checkout", "--quiet", "--force", "--detach", planted)

    let result = try check(path, repository, commit: planted, sha: tip, environment: ["SPR_ROOT": "package"])

    #expect(result.status != 0)
    #expect(result.error.contains(name == ".git\n" ? "is not in the history of master" : "not a git repository"), "\(result.error)")
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test(arguments: paths)
  func refusesTheCommitOfAPlantedRepositoryAtTheRootOfTheCheckout(_ path: String) throws {
    let (repository, planted, tip, marker) = try plantedRepository()
    defer { repository.remove() }

    let result = try check(path, repository, commit: planted, sha: tip)

    #expect(result.status == 1)
    #expect(result.error.contains("is not in the history of master"))
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  /// A commit outside the history of `master`, with a repository in `package`, or in a directory that it links to. The repository uses
  /// the objects of the checkout and the branches that it fetched, where `replace/<tip>` replaces the dispatched commit.
  private func plantedRepository(_ name: String = "package") throws -> (
    repository: TestRepository, commit: String, tip: String, marker: URL
  ) {
    let (repository, _, tip) = try moved()
    let marker = repository.directory.appendingPathComponent("ran")
    try repository.gitWork("checkout", "--quiet", "-b", "topic", tip)
    try repository.write("\(name)/nested/file", "")
    try repository.write("\(name)/HEAD", "ref: refs/topic\n")
    try repository.write(
      "\(name)/config",
      "[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = .\n\tfsmonitor = \"touch '\(marker.path)'; false\"\n")
    let up = String(repeating: "../", count: name.components(separatedBy: "/").count)
    var links = ["\(name)/objects": "\(up).git/objects", "\(name)/refs": "\(up).git/refs/remotes/origin"]
    if name != "package" { links["package"] = name }
    for (link, target) in links {
      try FileManager.default.createSymbolicLink(
        atPath: repository.work.appendingPathComponent(link).path, withDestinationPath: target)
    }
    try repository.commit("Topic", push: false)
    let commit = try repository.git.head()
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Replacement")
    let replacement = try repository.git.head()
    try repository.gitWork("update-ref", "refs/remotes/origin/topic", commit)
    try repository.gitWork("update-ref", "refs/remotes/origin/replace/\(tip)", replacement)
    try repository.gitWork("checkout", "--quiet", "--detach", commit)
    return (repository, commit, tip, marker)
  }

  /// In a container, Git refuses the checkout until it is a safe directory. No other error makes it one.
  @Test(arguments: paths)
  func trustsTheCheckoutOfAnotherUserOnly(_ path: String) throws {
    let (repository, source, tip) = try moved()
    defer { repository.remove() }
    let configuration = repository.directory.appendingPathComponent("gitconfig")

    #expect(try check(path, repository, commit: source, sha: tip, environment: ["SPR_ROOT": "missing"]).status != 0)
    #expect(!FileManager.default.fileExists(atPath: configuration.path))

    let workspace = try #require(realpath(repository.work.path, nil))
    defer { free(workspace) }
    let result = try check(
      path, repository, commit: source, sha: tip,
      environment: ["GIT_TEST_ASSUME_DIFFERENT_OWNER": "1", "GITHUB_WORKSPACE": String(cString: workspace)])
    #expect(result.status == 0, "\(result.error)")
    #expect(try String(contentsOf: configuration, encoding: .utf8).contains("[safe]"))
  }

  // MARK: The Steps

  /// Before the check, no step but the caller's own `system-setup-command` runs, and that one runs before the checkout.
  @Test(arguments: paths)
  func checksBeforeAnyStepThatRunsTheProject(_ path: String) throws {
    let steps = try steps(path)
    let names = steps.map { String($0.prefix { $0 != "\n" }) }
    let index = try #require(names.firstIndex(of: "Check Commit Input"))

    #expect(names[index - 1] == (path == "action.yml" ? "Check Inputs" : "Check Out Release Branch"))
    #expect(try #require(names.firstIndex(of: "Build spr")) > index)
    #expect(steps[index].contains("if: inputs.commit != ''\n"))
    #expect(try !script(path).contains("${{"))
    #expect(try script(path) == script(Self.paths[0]))
  }

  @Test func checksOutTheCommit() throws {
    let checkout = try #require(try steps(Self.paths[0]).first { $0.hasPrefix("Check Out Release Branch\n") })

    #expect(checkout.contains("ref: ${{ inputs.commit || github.event_name == 'workflow_run'"))
  }

  /// `spr` runs the callbacks, so none runs after a failed check when every step that runs `spr` is skipped then.
  @Test(arguments: paths)
  func runsNothingAfterAFailedCheck(_ path: String) throws {
    for step in try steps(path) {
      let condition = step.components(separatedBy: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("if: ") } ?? ""
      #expect(!condition.contains("failure()") && !condition.contains("cancelled()"))
      if condition.contains("always()") {
        #expect(step.hasPrefix("Finish Release\n"))
        #expect(condition.contains("always() && steps.start.outputs.ready == 'true'"))
      }
      #expect(!step.contains("continue-on-error"))
    }
  }

  @Test(arguments: paths)
  func givesTheCommitToEveryRelease(_ path: String) throws {
    for name in ["Preflight", "Release", "Release Until Attestation"] {
      let step = try #require(try steps(path).first { $0.hasPrefix(name + "\n") })
      #expect(step.contains(#"${SPR_COMMIT:+--commit "$SPR_COMMIT"}"#), "\(name)")
      #expect(path != "action.yml" || step.contains("SPR_COMMIT: ${{ inputs.commit }}\n"), "\(name)")
    }
    #expect(try text(path).contains("SPR_COMMIT: ${{ inputs.commit }}\n"))
  }

  // MARK: The Command

  /// The refusal comes before the release starts, so it changes nothing and runs no callback.
  @Test(arguments: ["push", "pull-request"], [[], ["--dry-run"], ["--phase", "preflight"]])
  func needsATagOnlyReleaseOrAChannel(_ updates: String, _ options: [String]) throws {
    let repository = try TestRepository(
      configuration: #"{"branch-updates": "\#(updates)", "destinations": [], "failure-command": ["touch", "../failed"]}"#)
    defer { repository.remove() }
    let head = try repository.git.head()
    let errors = Capture()

    let status = CLI.run(
      arguments: ["release", "1.3.0", "--commit", head] + options, directory: repository.work, runner: ProcessRunner(),
      environment: [:], output: Capture().reporter, errorOutput: errors.reporter)

    #expect(status == 1)
    #expect(errors.text.contains("Any other release starts at the head of its branch."))
    #expect(try repository.git.head() == head)
    #expect(try repository.git.changes().isEmpty)
    #expect(try repository.gitRemote("tag", "--list") == "1.2.0")
    #expect(!FileManager.default.fileExists(atPath: repository.directory.appendingPathComponent("failed").path))
  }

  @Test func needsTheCommitCheckedOut() throws {
    let (repository, source, tip) = try moved(configuration: #"{"branch-updates": "none", "destinations": []}"#)
    defer { repository.remove() }

    let result = cli(repository, "release", "1.3.0", "--commit", tip)

    #expect(result.status == 1)
    #expect(result.errors.contains("The checkout is at \(source), not at commit \(tip)."))
  }

  @Test func isAnOptionOfRelease() throws {
    let repository = try TestRepository()
    defer { repository.remove() }

    for command in ["preflight", "verify"] {
      let result = cli(repository, command, "--commit", String(repeating: "a", count: 40))
      #expect(result.status == 64)
      #expect(result.errors.hasPrefix("--commit is an option of release."))
    }
  }

  // MARK: The Release

  @Test(arguments: paths)
  func releasesOnlyATagBehindTheBranch(_ path: String) throws {
    let (repository, source, tip) = try moved(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n",
      configuration: #"{"branch-updates": "none", "destinations": []}"#)
    defer { repository.remove() }
    try #require(try check(path, repository, commit: source, sha: tip).status == 0)

    for options in [["--phase", "preflight"], ["--dry-run"], []] {
      let errors = Capture()
      let status = CLI.run(
        arguments: ["release", "1.3.0", "--commit", source] + options, directory: repository.work, runner: ProcessRunner(),
        environment: [:], output: Capture().reporter, errorOutput: errors.reporter)
      #expect(status == 0, "\(errors.text)")
      #expect(try repository.gitRemote("tag", "--list") == (options.isEmpty ? "1.2.0\n1.3.0" : "1.2.0"))
    }

    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }

  /// Without the option, a newer commit finishes the release of an earlier one.
  @Test func finishesATagOnlyReleaseOnlyFromItsSource() throws {
    let (repository, source, tip) = try moved(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n", files: ["README.md": "Use `from: \"1.2.0\"`.\n"],
      configuration: #"""
        {"branch-updates": "none", "release-references": [{"file": "README.md", "pattern": "from: \"([^\"]+)\""}]}
        """#)
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-B", "master")
    let version = Bump.exact(try #require(Version("1.3.0")))
    let host = FakeHost()
    host.failToCreate = true
    var workflow = try repository.workflow(host: host)
    workflow.requiresSource = true
    #expect(thrownError { try workflow.run(bump: version, date: "2026/12/15", dryRun: false) }?.message.contains("is pushed") == true)
    host.failToCreate = false
    let tagged = try repository.gitRemote("rev-parse", "1.3.0^{commit}")
    try repository.gitWork("reset", "--quiet", "--hard", tip)

    let refusal = ReleaseError(
      "Version 1.3.0 is already released from commit \(source), not from \(tip). Give that commit to finish its release, or release another version."
    )
    #expect(thrownError { try workflow.run(bump: version, date: "2026/12/15", dryRun: false) } == refusal)
    let result = cli(repository, "release", "1.3.0", "--dry-run", "--commit", tip)
    #expect(result.status == 1)
    #expect(result.errors.contains(refusal.message))
    #expect(host.releases.isEmpty)
    #expect(try repository.workflow(host: host).plan(bump: version, date: "2026/12/15").unfinished == tagged)

    try repository.gitWork("reset", "--quiet", "--hard", source)
    try workflow.run(bump: version, date: "2026/12/15", dryRun: false)
    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == tagged)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }

  /// Without the option, the head of the branch finishes the release of an earlier commit.
  @Test func finishesATagOnlyReleaseFromTheHeadWithoutACommit() throws {
    let (repository, source, tip) = try moved(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n", configuration: #"{"branch-updates": "none"}"#)
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-B", "master")
    let version = Bump.exact(try #require(Version("1.3.0")))
    let host = FakeHost()
    host.failToCreate = true
    var workflow = try repository.workflow(host: host)
    workflow.requiresSource = true
    #expect(thrownError { try workflow.run(bump: version, date: "2026/12/15", dryRun: false) }?.message.contains("is pushed") == true)
    host.failToCreate = false
    try repository.gitWork("reset", "--quiet", "--hard", tip)

    try repository.workflow(host: host).run(bump: version, date: "2026/12/15", dryRun: false)

    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
  }

  /// The commit of such a release still has the earlier setting, so a run with it fails, and one without a commit finishes it.
  @Test(arguments: ["push", "pull-request"])
  func advisesNoCommitForAReleaseMadeBeforeTheSettingChanged(_ updates: String) throws {
    let repository = try TestRepository(configuration: #"{"branch-updates": "\#(updates)"}"#)
    defer { repository.remove() }
    let start = try repository.git.head()
    let version = Bump.exact(try #require(Version("1.3.0")))
    let host = FakeHost()
    host.failToCreate = true
    #expect(
      thrownError { try repository.workflow(host: host).run(bump: version, date: "2026/12/15", dryRun: false) }?.message
        .contains("is pushed") == true)
    host.failToCreate = false
    let tagged = try repository.gitRemote("rev-parse", "1.3.0^{commit}")
    let released = updates == "push" ? tagged : start
    try repository.gitWork("fetch", "--quiet", "origin")
    try repository.gitWork("checkout", "--quiet", "--force", "-B", "master", "origin/master")
    try repository.write(Configuration.fileName, #"{"branch-updates": "none"}"#)
    try repository.commit("Release only tags")
    let head = try repository.git.head()

    var workflow = try repository.workflow(host: host)
    workflow.requiresSource = true
    let refusal = "Version 1.3.0 is already released from commit \(released), not from \(head)."
    #expect(
      thrownError { try workflow.run(bump: version, date: "2026/12/15", dryRun: false) }?.message
        == "\(refusal) Give no commit to finish its release, or release another version.")

    // The commit that the message does not advise.
    try repository.gitWork("checkout", "--quiet", "-B", "master", released)
    #expect(cli(repository, "release", "1.3.0", "--commit", released).errors.contains("An earlier commit needs"))

    // The advice.
    try repository.gitWork("checkout", "--quiet", "-B", "master", head)
    try repository.workflow(host: host).run(bump: version, date: "2026/12/15", dryRun: false)
    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == tagged)

    // A finished release leaves only another version.
    #expect(
      thrownError { try workflow.run(bump: version, date: "2026/12/15", dryRun: false) }?.message
        == "\(refusal) Release another version.")
  }

  /// A run from the commit of such a tag fails, so the refusal does not advise one.
  @Test(arguments: [false, true])
  func advisesNoCommitForATagThatItCannotFinish(_ annotated: Bool) throws {
    let (repository, source, tip) = try moved(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n",
      configuration: #"{"branch-updates": "none", "destinations": []}"#)
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-B", "master")
    var tagged = tip
    if annotated {
      // The tag looks like one of spr, but its commit is on another branch.
      try repository.gitWork("checkout", "--quiet", "-b", "topic")
      try repository.write("topic.txt", "topic\n")
      try repository.commit("Topic", push: false)
      tagged = try repository.git.head()
      try repository.gitWork("tag", "-a", "1.3.0", "-m", "Release 1.3.0\n\n- Added a thing.")
      try repository.gitWork("checkout", "--quiet", "master")
    } else {
      try repository.gitWork("tag", "1.3.0", tip)
    }
    try repository.gitWork("push", "--quiet", "origin", "1.3.0")

    let result = cli(repository, "release", "1.3.0", "--commit", source)

    #expect(result.status == 1)
    #expect(
      result.errors.contains(
        "The tag 1.3.0 already exists at commit \(tagged), and spr cannot finish it as a release of master. Release another version."),
      "\(result.errors)")
  }

  /// The build of an earlier commit gets the next number, also after the head of the branch was built.
  @Test func buildsAnEarlierCommitAfterTheHead() throws {
    let (repository, source, tip) = try moved(configuration: #"{"channels": {"next": {"destinations": []}}}"#)
    defer { repository.remove() }

    for (number, commit) in [(1, tip), (2, source)] {
      try repository.gitWork("checkout", "--quiet", "-B", "master", commit)
      let result = cli(repository, "release", "next", "--commit", commit)
      #expect(result.status == 0, "\(result.errors)")
      #expect(try repository.gitRemote("rev-parse", "1.3.0-next.\(number)^{commit}") == commit)
    }
    #expect(try repository.gitRemote("tag", "--list", "1.3.0-next.*") == "1.3.0-next.1\n1.3.0-next.2")
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }

  @Test(arguments: paths)
  func buildsAChannelBehindTheBranch(_ path: String) throws {
    let (repository, source, tip) = try moved(
      files: ["README.md": "Use `version: \"0.0.0\"`.\n"],
      configuration: """
        {"channels": {"next": {"destinations": []}},
         "version-references": [{"file": "README.md", "pattern": "version: \\"([^\\"]+)\\""}]}
        """)
    defer { repository.remove() }
    try #require(try check(path, repository, commit: source, sha: tip).status == 0)

    let result = cli(repository, "release", "next", "--commit", source)

    #expect(result.status == 0, "\(result.errors)")
    let tag = try #require(try repository.gitRemote("tag", "--list", "1.3.0-next.*").components(separatedBy: "\n").first)
    #expect(try repository.gitRemote("rev-parse", "\(tag)^") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }
}
