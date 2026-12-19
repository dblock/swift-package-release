import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct CommandRunnerTests {
  let directory = FileManager.default.temporaryDirectory

  @Test func capturesOutputAndStatus() throws {
    let result = try ProcessRunner().run("sh", ["-c", "echo out; echo err >&2; exit 3"], in: directory)
    #expect(result.status == 3)
    #expect(result.output == "out\n")
    #expect(result.error == "err\n")
  }

  @Test func readsLargeOutputOnBothStreams() throws {
    let result = try ProcessRunner().run("sh", ["-c", "yes x | head -c 400000; yes y | head -c 400000 >&2"], in: directory)
    #expect(result.status == 0)
    #expect(result.output.utf8.count == 400_000)
    #expect(result.error.utf8.count == 400_000)
  }

  @Test func runsInTheDirectory() throws {
    let output = try ProcessRunner().output("pwd", [], in: directory)
    #expect(URL(fileURLWithPath: output).resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path)
  }

  @Test func doesNotReadStandardInput() throws {
    #expect(try ProcessRunner().output("cat", [], in: directory) == "")
  }

  @Test func reportsAMissingProgram() throws {
    // `env` reports a program it cannot find with status 127.
    #expect(try ProcessRunner().run("spr-no-such-program", [], in: directory).status == 127)
    #expect(throws: ReleaseError.self) { try ProcessRunner().output("spr-no-such-program", [], in: directory) }
  }

  @Test func throwsWithTheCommandAndItsErrorOutput() {
    #expect(throws: ReleaseError("sh -c echo bad >&2; exit 2 failed with status 2: bad")) {
      try ProcessRunner().output("sh", ["-c", "echo bad >&2; exit 2"], in: directory)
    }
  }

  @Test func throwsWithoutDetailWhenThereIsNoErrorOutput() {
    #expect(throws: ReleaseError("false failed with status 1.")) {
      try ProcessRunner().output("false", [], in: directory)
    }
  }

  @Test func addsVariablesToTheEnvironment() throws {
    let output = try ProcessRunner().output("sh", ["-c", "printf '%s' \"$SPR_X\""], in: directory, environment: ["SPR_X": "a b"])
    #expect(output == "a b")
  }

  @Test func addsVariablesWithEnvForARunnerThatOnlyRuns() throws {
    let runner = ScriptedRunner()
    try runner.output("make", ["zip"], in: directory, environment: ["B": "2", "A": "1"])
    #expect(runner.calls.first?.executable == "env")
    #expect(runner.calls.first?.arguments == ["A=1", "B=2", "make", "zip"])
    try runner.output("make", [], in: directory, environment: [:])
    #expect(runner.calls.last?.executable == "make")
  }
}
