import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct GlobTests {
  @Test(arguments: [
    ("app.zip", "app.zip", true),
    ("app.zip", "app.tar", false),
    ("*.zip", "app.zip", true),
    ("*.zip", "out/app.zip", false),
    ("out/*.zip", "out/app.zip", true),
    ("out/*", "out/a/b", false),
    ("**/*.zip", "app.zip", true),
    ("**/*.zip", "a/b/app.zip", true),
    ("out/**", "out/a/b", true),
    ("out/**/x", "out/x", true),
    ("out/**/x", "other/x", false),
    ("a?c", "abc", true),
    ("a?c", "ac", false),
    ("[ab]c", "bc", true),
    ("[!ab]c", "bc", false),
    ("[!ab]c", "cc", true),
    ("[^a]c", "ac", false),
    ("[a-c]x", "bx", true),
    ("[a-c]x", "dx", false),
    ("[]]", "]", true),
    ("[a-]", "-", true),
    ("{app,lib}.zip", "lib.zip", true),
    ("{app,lib}.zip", "cli.zip", false),
    ("x-{a,{b,c}}", "x-c", true),
    ("{out/*.zip,*.txt}", "out/a.zip", true),
    ("a**b", "axxb", true),
    ("*", "", true),
  ])
  func matches(_ pattern: String, _ path: String, _ expected: Bool) throws {
    #expect(try Glob(pattern).matches(path) == expected)
  }

  @Test(arguments: [
    ("out/*.zip", "", true),
    ("out/*.zip", "out", true),
    ("out/*.zip", "other", false),
    ("out/*.zip", "out/deeper", false),
    ("**/*.zip", "a/b", true),
    ("*.zip", "out", false),
    ("{a,b}/x", "b", true),
  ])
  func decidesWhichDirectoriesToSearch(_ pattern: String, _ directory: String, _ expected: Bool) throws {
    #expect(try Glob(pattern).mayMatch(below: directory) == expected)
  }

  @Test(arguments: ["[ab", "{a,b", "a}b", "a}{b}"])
  func rejectsUnbalancedPatterns(_ pattern: String) {
    #expect(throws: ReleaseError.self) { try Glob(pattern) }
  }

  @Test func recognizesPatterns() {
    #expect(Glob.isPattern("a*"))
    #expect(Glob.isPattern("{a,b}"))
    #expect(Glob.isPattern("[a]"))
    #expect(Glob.isPattern("a?"))
    #expect(!Glob.isPattern("app-1.0.zip"))
  }
}
