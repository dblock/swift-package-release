import Testing

@testable import SwiftPackageRelease

@Suite struct VersionTests {
  @Test(arguments: [
    "0.0.0", "1.2.3", "10.20.30", "0.1.0", "1.2.3-rc.1", "1.0.0-alpha", "1.0.0-alpha.beta", "1.0.0-0.3.7", "1.0.0-x-y-z.--",
    "1.0.0-x.7.z.92",
  ])
  func parsesVersions(_ string: String) throws {
    let version = try #require(Version(string))
    #expect(version.description == string)
  }

  @Test(arguments: [
    "", "1", "1.2", "1.2.3.4", "v1.2.3", "1.2.3+build", "1.2.3-rc.1+build", "01.2.3", "1.02.3", "1.2.x", "-1.2.3", "1..3",
    " 1.2.3", "1.2.3-", "1.2.3-rc..1", "1.2.3-rc.01", "1.2.3-rc.", "1.2.3-ünï", "1.2.3-rc_1", "1.2-rc.1",
  ])
  func rejectsOtherStrings(_ string: String) {
    #expect(Version(string) == nil)
  }

  @Test func ordersNumerically() throws {
    let nine = try #require(Version("1.9.0"))
    let ten = try #require(Version("1.10.0"))
    #expect(nine < ten)
    #expect(try #require(Version("2.0.0")) > ten)
    #expect(try #require(Version("1.10.1")) > ten)
    #expect(ten == Version(major: 1, minor: 10, patch: 0))
  }

  @Test func ordersPrereleasesBySemVerPrecedence() throws {
    let ordered = [
      "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0",
      "1.0.1-rc.1", "1.0.1",
    ].map { Version($0)! }
    // An identifier with a hyphen is not a number, and numbers compare by value, however long.
    #expect(try #require(Version("1.0.0-rc.1")) < #require(Version("1.0.0-rc.-1")))
    #expect(try #require(Version("1.0.0-rc.9")) < #require(Version("1.0.0-rc.99999999999999999999")))
    #expect(try #require(Version("1.0.0-rc.99999999999999999998")) < #require(Version("1.0.0-rc.99999999999999999999")))
    #expect(ordered.sorted() == ordered)
    for (lower, higher) in zip(ordered, ordered.dropFirst()) {
      #expect(lower < higher, "\(lower) < \(higher)")
      #expect(!(higher < lower), "\(higher) < \(lower)")
    }
    #expect(try #require(Version("1.0.0-rc.1")).isPrerelease)
    #expect(try !#require(Version("1.0.0")).isPrerelease)
    #expect(try #require(Version("1.2.0-rc.1")).final == Version(major: 1, minor: 2, patch: 0))
  }

  @Test(arguments: [
    ("1.2.3", "1.2.4"), ("1.2.0-rc.1", "1.2.0-rc.2"), ("1.2.0-rc.9", "1.2.0-rc.10"), ("1.2.0-beta", "1.2.0-beta.1"),
    ("1.2.0-1", "1.2.0-2"), ("1.2.0-alpha.1.beta", "1.2.0-alpha.1.beta.1"),
  ])
  func choosesTheNextDevelopmentVersion(_ version: String, _ next: String) throws {
    #expect(try #require(Version(version)).nextDevelopment.description == next)
  }

  @Test func bumpsAPrereleaseWithoutItsIdentifiers() throws {
    let version = try #require(Version("1.2.0-rc.1"))
    #expect(version.bumped(.minor).description == "1.3.0")
    #expect(version.bumped(.patch).description == "1.2.1")
  }

  @Test func bumps() throws {
    let version = try #require(Version("1.2.3"))
    #expect(version.bumped(.major).description == "2.0.0")
    #expect(version.bumped(.minor).description == "1.3.0")
    #expect(version.bumped(.patch).description == "1.2.4")
    #expect(version.bumped(.exact(Version(major: 5, minor: 0, patch: 1))).description == "5.0.1")
  }

  @Test func parsesBumpArguments() throws {
    #expect(Bump(argument: "major") == .major)
    #expect(Bump(argument: "minor") == .minor)
    #expect(Bump(argument: "patch") == .patch)
    #expect(Bump(argument: "2.0.0") == .exact(Version(major: 2, minor: 0, patch: 0)))
    #expect(Bump(argument: "2.0.0-rc.1") == .exact(Version(major: 2, minor: 0, patch: 0, prerelease: ["rc", "1"])))
    #expect(Bump(argument: "huge") == nil)
    #expect(Bump(argument: "v2.0.0") == nil)
  }
}
