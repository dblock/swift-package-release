import Testing

@testable import SwiftPackageRelease

@Suite struct ReferencesTests {
  let version = Version(major: 2, minor: 0, patch: 0)

  @Test func replacesEveryMatch() throws {
    let reference = Configuration.Reference(file: "README.md", pattern: #"from: "([^"]+)""#)
    let text = "a from: \"1.2.3\"\nb\nfrom: \"1.2.3\"\n"
    #expect(try References.updated(text, for: reference, version: version) == "a from: \"2.0.0\"\nb\nfrom: \"2.0.0\"\n")
  }

  @Test func anchorsMatchLines() throws {
    let reference = Configuration.Reference(file: "X.podspec", pattern: #"^  s\.version = "([^"]+)""#)
    let text = "Pod::Spec.new do |s|\n  s.name = \"X\"\n  s.version = \"1.0.0\"\nend\n"
    #expect(try References.updated(text, for: reference, version: version).contains("s.version = \"2.0.0\""))
  }

  @Test func rejectsAPatternThatDoesNotMatch() {
    let reference = Configuration.Reference(file: "README.md", pattern: #"from: "([^"]+)""#)
    #expect(throws: ReleaseError("The pattern for README.md does not match: from: \"([^\"]+)\"")) {
      try References.updated("nothing", for: reference, version: version)
    }
  }

  @Test(arguments: [#"no capture"#, #"(one) (two)"#])
  func requiresExactlyOneCaptureGroup(_ pattern: String) {
    let reference = Configuration.Reference(file: "README.md", pattern: pattern)
    #expect(throws: ReleaseError.self) { try References.updated("no capture one two", for: reference, version: version) }
  }

  @Test func rejectsAnInvalidPattern() {
    let reference = Configuration.Reference(file: "README.md", pattern: "(unclosed")
    #expect(throws: ReleaseError.self) { try References.updated("(unclosed", for: reference, version: version) }
  }

  @Test func rejectsAnOptionalGroupThatDidNotCapture() {
    let reference = Configuration.Reference(file: "README.md", pattern: #"a(b)?"#)
    #expect(throws: ReleaseError.self) { try References.updated("a", for: reference, version: version) }
  }

  @Test func writesAPrerelease() throws {
    let reference = Configuration.Reference(file: "README.md", pattern: #"from: "([^"]+)""#)
    let rc = try #require(Version("2.0.0-rc.1"))
    #expect(try References.updated("from: \"1.2.3\"", for: reference, version: rc) == "from: \"2.0.0-rc.1\"")
    #expect(try References.updated("from: \"2.0.0-rc.1\"", for: reference, version: version) == "from: \"2.0.0\"")
  }

  @Test func rejectsAPatternThatCapturesPartOfAPrerelease() throws {
    let reference = Configuration.Reference(file: "README.md", pattern: #"from: "(\d+\.\d+\.\d+)"#)
    let rc = try #require(Version("2.0.0-rc.1"))
    #expect(
      throws: ReleaseError(
        #"The pattern for README.md does not capture all of the prerelease version 2.0.0-rc.1: from: "(\d+\.\d+\.\d+)"#)
    ) {
      try References.updated("from: \"1.2.3\"", for: reference, version: rc)
    }
  }

  @Test func readsTheFirstVersion() throws {
    let reference = Configuration.Reference(file: "README.md", pattern: #"from: "([^"]+)""#)
    #expect(try References.version(in: "from: \"1.2.3\" from: \"4.5.6\"", for: reference) == Version(major: 1, minor: 2, patch: 3))
    #expect(try References.version(in: "none", for: reference) == nil)
    #expect(try References.version(in: "from: \"main\"", for: reference) == nil)
    #expect(try References.version(in: "x", for: Configuration.Reference(file: "f", pattern: "(unclosed")) == nil)
  }
}
