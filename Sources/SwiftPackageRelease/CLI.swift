import Foundation

/// The `spr` command line.
public enum CLI {
  public static let usage = """
    Usage: spr <command> [options]

    Commands:
      release [major|minor|patch|X.Y.Z[-PRERELEASE]|CHANNEL]
                                         Release the package. Without an argument, release the version in the changelog heading.
                                         A channel in spr.json, such as next, releases its next prerelease build, and so does the
                                         exact version of that build, such as 1.3.0-next.14.
      preflight [major|minor|patch|X.Y.Z[-PRERELEASE]|CHANNEL]
                                         Check what a release needs, including push access, without changing anything.
      containers X.Y.Z                   Publish the container images of a released version to the registries that lack them.
      channel CHANNEL|X.Y.Z-CHANNEL.N    Print the prerelease channel in spr.json with that name or build. Fail for anything else.
      version                            Print the latest released version.
      index                              Show where the package stands on the Swift Package Index, and ask to list it if it is not.

    Options:
      --dry-run          Validate and build the release without publishing it, or check the index status or the images.
      --date YYYY/MM/DD  The release date, by default today in the configured timezone, or UTC.
      --commit SHA       With release, the full SHA of the checked out commit, to release an earlier commit of the branch. It needs a
                         channel, or branch-updates set to none in spr.json.
      --root PATH        The package directory, the current directory by default.
      --phase preflight  With release, stop after the preflight checks, and run failure-command when one fails. The release
                         workflow and the action run this as their own step before the release.
      --attestations KINDS
                         Attest the release assets and the container images before the tag, with build-provenance, sbom,
                         or both, separated by commas. With containers, publish only images that have the attestations.
      --attestation-directory PATH
                         The handoff directory with the attestation step. A release with --attestations needs it.
      --attestation-signer OWNER/NAME
                         The repository of the reusable workflow that signs the attestations, for checking them.
      --version          Print the version of spr.
      --help             Print this help.
    """

  /// Runs a command and returns the exit status: 0 for success, 1 when a release step failed, and 64 for a usage error.
  public static func run(
    arguments: [String],
    directory: URL,
    runner: CommandRunner = ProcessRunner(),
    now: Date = Date(),
    indexAttempts: Int = 6,
    indexInterval: TimeInterval = 10,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fetcher: Fetcher? = nil,
    containers: ContainerPublishing? = nil,
    hooks: LifecycleHooks = LifecycleHooks(),
    output: @escaping Reporter,
    errorOutput: @escaping Reporter
  ) -> Int32 {
    var arguments = arguments
    var dryRun = false
    var phase: String?
    var date: String?
    var commit: String?
    let workingDirectory = directory
    var directory = directory
    var attestationDirectory: URL?
    var attestations: [Attestation]?
    var attestationSigner: String?
    var positional: [String] = []

    while !arguments.isEmpty {
      let argument = arguments.removeFirst()
      switch argument {
      case "--help", "-h", "help":
        output(usage)
        return 0
      case "--version":
        output("spr \(toolVersion)")
        return 0
      case "--dry-run":
        dryRun = true
      case "--date", "--commit", "--root", "--phase", "--attestations", "--attestation-directory", "--attestation-signer":
        guard !arguments.isEmpty else {
          errorOutput("\(argument) needs a value.")
          return 64
        }
        let value = arguments.removeFirst()
        if argument == "--phase" {
          guard value == "preflight" else {
            errorOutput("--phase takes preflight, and \"\(value)\" is not that.")
            return 64
          }
          phase = value
        } else if argument == "--date" {
          guard isDate(value) else {
            errorOutput("--date must look like 2026/12/15.")
            return 64
          }
          date = value
        } else if argument == "--commit" {
          commit = value
        } else if argument == "--attestation-signer" {
          attestationSigner = value
        } else if argument == "--attestations" {
          let kinds = value.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
          guard !kinds.isEmpty, kinds.allSatisfy({ Attestation(rawValue: $0) != nil }) else {
            errorOutput("--attestations takes build-provenance and sbom, separated by commas or spaces, and not \"\(value)\".")
            return 64
          }
          attestations = Attestation.allCases.filter { kinds.contains($0.rawValue) }
        } else {
          // A relative --attestation-directory is relative to the working directory, wherever --root points.
          let base = argument == "--attestation-directory" ? workingDirectory : directory
          let url = (value.hasPrefix("/") ? URL(fileURLWithPath: value) : base.appendingPathComponent(value)).standardizedFileURL
          if argument == "--attestation-directory" { attestationDirectory = url } else { directory = url }
        }
      default:
        guard !argument.hasPrefix("-") else {
          errorOutput("Unknown option \(argument).\n\(usage)")
          return 64
        }
        positional.append(argument)
      }
    }

    guard let command = positional.first else {
      errorOutput(usage)
      return 64
    }
    let rest = Array(positional.dropFirst())
    if phase != nil, command != "release" {
      return usageError("--phase is an option of release.", errorOutput)
    }
    if commit != nil, command != "release" {
      return usageError("--commit is an option of release.", errorOutput)
    }
    if phase != nil, attestations != nil {
      return usageError("--phase preflight attests nothing, so it takes no --attestations.", errorOutput)
    }
    if attestations != nil || attestationSigner != nil, command != "release", command != "containers" {
      return usageError("--attestations and --attestation-signer are options of release and containers.", errorOutput)
    }
    if attestationDirectory != nil, command != "release" {
      return usageError("--attestation-directory is an option of release.", errorOutput)
    }
    if attestations == nil, attestationDirectory != nil || attestationSigner != nil {
      return usageError("--attestation-directory and --attestation-signer need --attestations.", errorOutput)
    }
    if attestations != nil, attestationDirectory == nil, command == "release" {
      return usageError("--attestations needs --attestation-directory, through which a workflow step attests.", errorOutput)
    }

    do {
      let configuration = try Configuration.load(from: directory)
      let publisher = { () -> ContainerPublishing in
        containers
          ?? ContainerPublisher(targets: configuration.containers, runner: runner, environment: environment, report: output)
      }
      let verifier = { () throws -> AttestationVerifier in
        let repository =
          try environment["GITHUB_REPOSITORY"]
          ?? PackageRepository(remoteURL: Git(runner: runner, root: directory).remoteURL(configuration.remote)).map {
            "\($0.owner)/\($0.name)"
          }
        guard let repository else {
          throw ReleaseError("Attestations need a GitHub repository, and \(configuration.remote) is not one.")
        }
        return AttestationVerifier(
          repository: repository, signerRepository: attestationSigner, kinds: attestations ?? [], runner: runner, root: directory)
      }
      // Downloads and the recovery of images both read release assets.
      let githubFetcher = { (purpose: String) throws -> Fetcher in
        if let fetcher { return fetcher }
        let remote = try Git(runner: runner, root: directory).remoteURL(configuration.remote)
        guard let repository = environment["GITHUB_REPOSITORY"] ?? PackageRepository(remoteURL: remote).map({ "\($0.owner)/\($0.name)" })
        else {
          throw ReleaseError("\(purpose) need a GitHub repository, and \(configuration.remote) is not one.")
        }
        return GitHubFetcher(repository: repository, runner: runner, root: directory, environment: environment)
      }
      switch command {
      case "containers":
        guard rest.count == 1, let version = Version(rest[0]) else {
          return usageError("containers takes one released version, such as 1.2.3.", errorOutput)
        }
        guard configuration.publishes(to: .container) else { throw ReleaseError("spr.json does not have the container destination.") }
        let workflow = ReleaseWorkflow(
          root: directory, configuration: configuration, runner: runner, host: nil, fetcher: try githubFetcher("Container images"),
          containers: publisher(), report: output)
        try workflow.publishContainers(version: version, dryRun: dryRun, attestations: try attestations.map { _ in try verifier() })
        return 0
      case "channel":
        guard rest.count == 1 else { return usageError("channel takes a channel, or the exact version of a build.", errorOutput) }
        guard let channel = configuration.channels[rest[0]] != nil ? rest[0] : configuration.channel(of: Bump(argument: rest[0])) else {
          throw ReleaseError("\"\(rest[0])\" is neither a channel in \(Configuration.fileName) nor the version of a build of one.")
        }
        output(channel)
        return 0
      case "version":
        guard rest.isEmpty else { return usageError("version takes no arguments.", errorOutput) }
        let workflow = ReleaseWorkflow(root: directory, configuration: configuration, runner: runner, host: nil)
        if let latest = try workflow.latestVersion() {
          output(latest.description)
        } else {
          output("No releases yet.")
        }
        return 0
      case "index":
        guard rest.isEmpty else { return usageError("index takes no arguments.", errorOutput) }
        let git = Git(runner: runner, root: directory)
        guard let repository = PackageRepository(remoteURL: try git.remoteURL(configuration.remote)) else {
          throw ReleaseError("\(configuration.remote) is not a GitHub repository.")
        }
        let client = SwiftPackageIndexClient(runner: runner, root: directory, attempts: indexAttempts, interval: indexInterval)
        switch try client.status(of: repository) {
        case .indexed:
          output("Indexed: \(repository.pageURL)")
        case .listed:
          output("Listed in the package list, and not indexed yet: \(repository.pageURL)")
        case .submitted(let url):
          output("A request to list \(repository.cloneURL) is open: \(url)")
        case .unknown:
          if dryRun {
            output("Not listed. Without --dry-run, this would ask the Swift Package Index to list \(repository.cloneURL).")
            output("To do it by hand instead, open: \(repository.submissionURL)")
          } else {
            let submission: PackageSubmission
            do {
              submission = try client.submit(repository)
            } catch let failure as ReleaseError {
              output("To list it by hand instead, open: \(repository.submissionURL)")
              throw failure
            }
            output("Asked the Swift Package Index to list \(repository.cloneURL): \(submission.url)")
            if !submission.acknowledged { output("Its automated check has not replied yet. Check that issue.") }
          }
        }
        return 0
      case "release", "preflight":
        guard rest.count <= 1 else { return usageError("\(command) takes at most one argument.", errorOutput) }
        if command == "preflight", dryRun {
          return usageError("preflight changes nothing, so it has no --dry-run.", errorOutput)
        }
        var bump: Bump?
        var channel: String?
        if let argument = rest.first {
          if configuration.channels[argument] != nil {
            channel = argument
          } else if let parsed = Bump(argument: argument) {
            bump = parsed
            channel = configuration.channel(of: parsed)
          } else if PrereleaseChannel.isValid(argument), !PrereleaseChannel.reserved.contains(argument), !configuration.channels.isEmpty {
            return usageError(ReleaseWorkflow.undeclaredChannel(argument, in: configuration), errorOutput)
          } else {
            return usageError(
              "\"\(argument)\" is not major, minor, patch, a version such as 1.2.3 or 1.3.0-rc.1, or a channel such as next.", errorOutput)
          }
        }
        if let commit {
          guard channel != nil || configuration.branchUpdates == .none else {
            throw ReleaseError(
              "An earlier commit needs a prerelease channel, or branch-updates set to none in \(Configuration.fileName). Any other release starts at the head of its branch."
            )
          }
          let head = try Git(runner: runner, root: directory).head()
          guard head == commit else { throw ReleaseError("The checkout is at \(head), not at commit \(commit).") }
        }
        let destinations = channel.flatMap { configuration.channels[$0]?.destinations } ?? configuration.destinations
        // The last release can have a pull request that is not merged yet, also after the setting changes.
        let host = GitHubCLIHost(runner: runner, root: directory)
        let usesGitHub = destinations.contains(.github) || configuration.branchUpdates == .pullRequest
        let index =
          destinations.contains(.swiftPackageIndex)
          ? SwiftPackageIndexClient(runner: runner, root: directory, attempts: indexAttempts, interval: indexInterval) : nil
        var releaseNotes: ReleaseNotesProvider?
        if configuration.changelogFormat == .githubReleaseNotes {
          let remote = try Git(runner: runner, root: directory).remoteURL(configuration.remote)
          guard let repository = PackageRepository(remoteURL: remote) else {
            throw ReleaseError("The github-release-notes changelog format needs a GitHub remote, and \(configuration.remote) is not one.")
          }
          releaseNotes = GitHubReleaseNotes(runner: runner, root: directory, repository: repository)
        }
        let fetcher = configuration.download.isEmpty ? fetcher : try githubFetcher("Downloads")
        var attester: Attester?
        if let attestationDirectory {
          attester = WorkflowAttester(directory: attestationDirectory, verifier: try verifier())
        }
        // Rules apply to the token of the workflow, so they are read there, for a GitHub remote.
        var rules: RepositoryRulesChecking?
        if environment["GITHUB_ACTIONS"] == "true", usesGitHub,
          let repository = PackageRepository(remoteURL: try Git(runner: runner, root: directory).remoteURL(configuration.remote))
        {
          rules = GitHubRepositoryRules(runner: runner, root: directory, repository: "\(repository.owner)/\(repository.name)")
        }
        var workflow = ReleaseWorkflow(
          root: directory, configuration: configuration, runner: runner, host: host, index: index, releaseNotes: releaseNotes,
          fetcher: fetcher, attester: attester, containers: destinations.contains(.container) ? publisher() : nil, rules: rules,
          hooks: hooks, report: output)
        workflow.requiresSource = commit != nil
        if !dryRun, let path = environment["GITHUB_OUTPUT"], !path.isEmpty {
          workflow.pullRequestReporter = { url in
            do {
              try writeOutput("pull-request", url, to: path)
            } catch {
              output("Warning: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
            }
          }
        }
        if command == "preflight" || phase == "preflight" {
          // A dry run runs no callbacks, and neither does preflight on its own.
          try workflow.preflight(
            bump: bump, date: date ?? today(now, in: configuration.timezone), channel: channel,
            runsFailureCommand: phase != nil && !dryRun)
        } else {
          try workflow.run(bump: bump, date: date ?? today(now, in: configuration.timezone), dryRun: dryRun, channel: channel)
        }
        return 0
      default:
        return usageError("Unknown command \(command).", errorOutput)
      }
    } catch let failure as ReleaseError {
      errorOutput(failure.message)
      return 1
    } catch {
      errorOutput("\(error.localizedDescription)")
      return 1
    }
  }

  /// Adds an output of the step to the file that GitHub Actions reads.
  private static func writeOutput(_ name: String, _ value: String, to path: String) throws {
    guard let file = FileHandle(forWritingAtPath: path) else { throw ReleaseError("Cannot write the output \(name) to \(path).") }
    defer { try? file.close() }
    try file.seekToEnd()
    try file.write(contentsOf: Data("\(name)=\(value)\n".utf8))
  }

  private static func usageError(_ message: String, _ errorOutput: Reporter) -> Int32 {
    errorOutput("\(message)\n\(usage)")
    return 64
  }

  private static func isDate(_ value: String) -> Bool {
    let parts = value.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 3 && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
      && parts.allSatisfy { $0.allSatisfy(\.isASCII) && Int($0) != nil }
  }

  private static func today(_ now: Date, in timezone: String) -> String {
    let formatter = DateFormatter()
    // The configuration accepts only the names of known time zones.
    formatter.timeZone = TimeZone(identifier: timezone)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy/MM/dd"
    return formatter.string(from: now)
  }
}
