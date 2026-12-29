import Foundation

/// Finds the repository rules that would reject a release push, without changing anything.
public protocol RepositoryRulesChecking: Sendable {
  /// Throws when a rule would reject pushing to `branch` or creating `tag`, and otherwise returns what to report. A nil branch or
  /// tag is not pushed, so its rules are not read.
  func check(branch: String?, tag: String?) throws -> [String]

  /// Throws when a rule would reject creating or moving one of the floating tags, and otherwise returns what to report.
  func check(floatingTags: [String]) throws -> [String]

  /// Throws when a rule or a setting would reject creating the branch of a release pull request, or the pull request itself, and
  /// otherwise returns what to report.
  func check(pullRequestBranch: String) throws -> [String]
}

extension RepositoryRulesChecking {
  public func check(floatingTags: [String]) throws -> [String] { [] }
  public func check(pullRequestBranch: String) throws -> [String] { [] }
}

/// Reads the rulesets of a GitHub repository with the GitHub CLI. Rules that the token can always bypass are allowed. Classic
/// branch protection is readable only with admin access, so a protected branch adds a warning.
public struct GitHubRepositoryRules: RepositoryRulesChecking {
  /// The branch rule types that reject a push of an unsigned commit without a pull request.
  private static let branchBlockers: Set<String> = [
    "pull_request", "required_status_checks", "required_signatures", "update", "required_deployments", "merge_queue",
  ]
  /// The branch rule types that reject creating a branch with unsigned commits.
  private static let newBranchBlockers: Set<String> = [
    "creation", "required_signatures", "required_status_checks", "required_deployments",
  ]
  /// The tag rule types that reject creating an unsigned release tag.
  private static let tagBlockers: Set<String> = ["creation", "required_signatures"]

  /// The tag rule types that reject creating or moving a floating tag.
  private static let floatingTagBlockers: Set<String> = ["creation", "update", "non_fast_forward", "required_signatures"]

  private struct Ruleset: Decodable {
    struct Rule: Decodable { let type: String }
    struct Conditions: Decodable {
      struct RefName: Decodable {
        let include: [String]?
        let exclude: [String]?
      }
      let refName: RefName?
      enum CodingKeys: String, CodingKey { case refName = "ref_name" }
    }

    let name: String?
    let enforcement: String?
    let bypass: String?
    let rules: [Rule]?
    let conditions: Conditions?

    enum CodingKeys: String, CodingKey {
      case name, enforcement, rules, conditions
      case bypass = "current_user_can_bypass"
    }

    var bypassed: Bool { bypass == "always" || bypass == "exempt" }
  }

  public let runner: CommandRunner
  public let root: URL
  /// The repository as `owner/name`.
  public let repository: String

  public init(runner: CommandRunner, root: URL, repository: String) {
    self.runner = runner
    self.root = root
    self.repository = repository
  }

  public func check(branch: String?, tag: String?) throws -> [String] {
    var failures: [String] = []
    if let branch { failures += try branchFailures(branch, blockers: Self.branchBlockers) }
    if let tag { failures += try tagFailures(tag, blockers: Self.tagBlockers, signingKey: "tag.gpgsign") }
    guard failures.isEmpty else {
      throw ReleaseError("GitHub rules would reject the release push: \(failures.joined(separator: "; ")).")
    }
    let pushed = [branch.map { "\($0)" }, tag.map { "tag \($0)" }].compactMap { $0 }.joined(separator: " and ")
    var report = ["Verified that no GitHub rule blocks pushing \(pushed)."]
    if let branch, try api("branches/\(Self.path(branch))", jq: ".protected") == "true" {
      report.append(
        "Warning: \(branch) has branch protection, which needs admin access to read. Check that the release token may push to it.")
    }
    return report
  }

  public func check(floatingTags: [String]) throws -> [String] {
    let failures = try floatingTags.flatMap {
      try tagFailures($0, blockers: Self.floatingTagBlockers, signingKey: nil)
    }
    guard failures.isEmpty else {
      throw ReleaseError("GitHub rules would reject moving the floating tags: \(failures.joined(separator: "; ")).")
    }
    return ["Verified that no GitHub rule blocks moving \(floatingTags.joined(separator: " and "))."]
  }

  public func check(pullRequestBranch branch: String) throws -> [String] {
    let failures = try branchFailures(branch, blockers: Self.newBranchBlockers, creating: true)
    guard failures.isEmpty else {
      throw ReleaseError(
        "GitHub rules would reject the branch of the release pull request: \(failures.joined(separator: "; ")). \(ReleaseWorkflow.tagOnlyAdvice)"
      )
    }
    var report = ["Verified that no GitHub rule blocks creating \(branch)."]
    let endpoint = "repos/\(repository)/actions/permissions/workflow"
    let setting = try runner.run("gh", ["api", endpoint, "--jq", ".can_approve_pull_request_reviews"], in: root)
    switch (setting.status, setting.output.trimmingCharacters(in: .whitespacesAndNewlines)) {
    case (0, "true"): report.append("Verified that GitHub Actions may create pull requests.")
    case (0, "false"):
      throw ReleaseError(
        "GitHub Actions may not create pull requests in this repository. Allow it in the Actions settings of the repository. \(ReleaseWorkflow.tagOnlyAdvice)"
      )
    default:
      report.append(
        "Warning: the token cannot read whether GitHub Actions may create pull requests. Allow it in the Actions settings of the repository, or the pull request fails after the release is published. \(ReleaseWorkflow.tagOnlyAdvice)"
      )
    }
    return report
  }

  private func branchFailures(_ branch: String, blockers: Set<String>, creating: Bool = false) throws -> [String] {
    var blocked: [Int: [String]] = [:]
    for line in try list(
      "rules/branches/\(Self.path(branch))?per_page=100",
      jq: ".[] | \"\\(.ruleset_id) \\(.type) \\(.parameters.do_not_enforce_on_create // false)\"")
    {
      let parts = line.split(separator: " ").map(String.init)
      guard parts.count >= 2, let id = Int(parts[0]), blockers.contains(parts[1]) else { continue }
      // A rule of status checks can let a new branch in without them.
      if creating, parts.last == "true" { continue }
      if parts[1] == "required_signatures", try signs("commit.gpgsign") { continue }
      if blocked[id]?.contains(parts[1]) != true { blocked[id, default: []].append(parts[1]) }
    }
    return try blocked.sorted { $0.key < $1.key }.compactMap { id, types in
      let ruleset = try ruleset(id)
      if ruleset.bypassed { return nil }
      return "branch \(branch): \(Self.name(ruleset, id)) requires \(types.joined(separator: ", "))"
    }
  }

  /// Signature rules pass when Git signs as `signingKey` says. A floating tag is lightweight, so nothing signs it.
  private func tagFailures(_ tag: String, blockers: Set<String>, signingKey: String?) throws -> [String] {
    let reference = "refs/tags/\(tag)"
    return try list("rulesets?per_page=100&targets=tag&includes_parents=true", jq: ".[].id").compactMap { line in
      guard let id = Int(line) else { return nil }
      let ruleset = try ruleset(id)
      guard ruleset.enforcement == "active", !ruleset.bypassed, try Self.matches(ruleset.conditions?.refName, reference) else {
        return nil
      }
      var types = (ruleset.rules ?? []).map(\.type).filter(blockers.contains)
      if types.contains("required_signatures"), let signingKey, try signs(signingKey) {
        types.removeAll { $0 == "required_signatures" }
      }
      return types.isEmpty ? nil : "tag \(tag): \(Self.name(ruleset, id)) requires \(types.joined(separator: ", "))"
    }
  }

  /// Whether git is configured to sign, as a workflow that must satisfy a signature rule sets it up.
  private func signs(_ key: String) throws -> Bool {
    let result = try runner.run("git", ["config", "--type=bool", "--get", key], in: root)
    return result.status == 0 && result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
  }

  private static func matches(_ names: Ruleset.Conditions.RefName?, _ reference: String) throws -> Bool {
    let matches = { (patterns: [String]?) throws -> Bool in
      try (patterns ?? []).contains { try $0 == "~ALL" || Glob($0).matches(reference) }
    }
    return try matches(names?.include) && !matches(names?.exclude)
  }

  private static func name(_ ruleset: Ruleset, _ id: Int) -> String {
    ruleset.name.map { "ruleset \"\($0)\"" } ?? "ruleset \(id)"
  }

  private static func path(_ branch: String) -> String {
    branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
  }

  private func ruleset(_ id: Int) throws -> Ruleset {
    let json = try api("rulesets/\(id)?includes_parents=true")
    guard let ruleset = try? JSONDecoder().decode(Ruleset.self, from: Data(json.utf8)) else {
      throw ReleaseError("Cannot read GitHub ruleset \(id) of \(repository).")
    }
    return ruleset
  }

  private func api(_ endpoint: String, jq: String? = nil) throws -> String {
    try runner.output("gh", ["api", "repos/\(repository)/\(endpoint)"] + (jq.map { ["--jq", $0] } ?? []), in: root)
  }

  /// The lines of every page of a listing. A repository that cannot have rules answers that there is none.
  private func list(_ endpoint: String, jq: String) throws -> [String] {
    let arguments = ["api", "--paginate", "repos/\(repository)/\(endpoint)", "--jq", jq]
    let result = try runner.run("gh", arguments, in: root)
    if result.status != 0 {
      // A private repository on a plan without rulesets has none that could reject a push.
      if result.error.contains("HTTP 404") || result.error.contains("Upgrade to GitHub") { return [] }
      throw ReleaseError("Cannot read the GitHub rules of \(repository): \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return result.output.split(whereSeparator: \.isNewline).map(String.init)
  }
}
