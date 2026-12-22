import Foundation

public struct CommandResult: Equatable, Sendable {
  public let status: Int32
  public let output: String
  public let error: String

  public init(status: Int32, output: String, error: String) {
    self.status = status
    self.output = output
    self.error = error
  }
}

/// Runs external programs. Git and the GitHub CLI are only ever called through this, so tests can replace it.
public protocol CommandRunner: Sendable {
  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult
  /// Runs a command with variables added to the environment.
  func run(_ executable: String, _ arguments: [String], in directory: URL, environment: [String: String]) throws -> CommandResult
}

extension CommandRunner {
  /// Adds the variables with `env`, so that a runner that only implements the plain `run` still passes them. Such a runner sees
  /// `env` as the program, followed by the variables and the command.
  public func run(_ executable: String, _ arguments: [String], in directory: URL, environment: [String: String]) throws -> CommandResult {
    guard !environment.isEmpty else { return try run(executable, arguments, in: directory) }
    let variables = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    return try run("env", variables + [executable] + arguments, in: directory)
  }

  /// Runs a command and returns its trimmed output, or throws with the command and its error output when it fails.
  @discardableResult
  public func output(_ executable: String, _ arguments: [String], in directory: URL, environment: [String: String] = [:]) throws -> String {
    let result = try run(executable, arguments, in: directory, environment: environment)
    guard result.status == 0 else { throw result.failure(of: [executable] + arguments) }
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

extension CommandResult {
  /// The error of a command that failed with this result.
  func failure(of command: [String]) -> ReleaseError {
    let detail = error.trimmingCharacters(in: .whitespacesAndNewlines)
    return ReleaseError("\(command.joined(separator: " ")) failed with status \(status)\(detail.isEmpty ? "." : ": \(detail)")")
  }
}

/// Runs programs found on the `PATH`, never prompting for credentials.
public struct ProcessRunner: CommandRunner {
  public init() {}

  public func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    try run(executable, arguments, in: directory, environment: [:])
  }

  public func run(_ executable: String, _ arguments: [String], in directory: URL, environment extra: [String: String]) throws
    -> CommandResult
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [executable] + arguments
    process.currentDirectoryURL = directory
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment.merge(extra) { _, new in new }
    process.environment = environment

    // Files instead of pipes, so that large output on either stream cannot block the child.
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("spr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let outputURL = temporary.appendingPathComponent("output")
    let errorURL = temporary.appendingPathComponent("error")
    FileManager.default.createFile(atPath: outputURL.path, contents: nil)
    FileManager.default.createFile(atPath: errorURL.path, contents: nil)
    let outputHandle = try FileHandle(forWritingTo: outputURL)
    let errorHandle = try FileHandle(forWritingTo: errorURL)
    process.standardOutput = outputHandle
    process.standardError = errorHandle
    process.standardInput = FileHandle.nullDevice

    // Not `waitUntilExit`, which polls a run loop on macOS and takes tens of milliseconds longer than a short command does.
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }

    do {
      try process.run()
    } catch {
      throw ReleaseError("Cannot run \(executable): \(error.localizedDescription)")
    }
    exited.wait()
    try outputHandle.close()
    try errorHandle.close()
    return CommandResult(
      status: process.terminationStatus,
      output: String(decoding: try Data(contentsOf: outputURL), as: UTF8.self),
      error: String(decoding: try Data(contentsOf: errorURL), as: UTF8.self)
    )
  }
}
