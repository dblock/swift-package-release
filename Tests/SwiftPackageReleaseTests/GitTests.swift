import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct GitTests {
  @Test func detectsDirtyCheckouts() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(try repository.git.isClean())
    try repository.write("untracked.txt", "x")
    #expect(try !repository.git.isClean())
    try FileManager.default.removeItem(at: repository.work.appendingPathComponent("untracked.txt"))
    try repository.write("CHANGELOG.md", "changed")
    #expect(try !repository.git.isClean())
  }

  @Test func readsBranches() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.defaultBranch(remote: "origin") == "master")
    let tip = try repository.git.remoteBranchTip(remote: "origin", branch: "master")
    let head = try repository.git.head()
    #expect(tip == head)
    #expect(try repository.git.remoteBranchTip(remote: "origin", branch: "missing") == nil)
  }

  @Test func rejectsADetachedHead() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "--detach")
    #expect(throws: ReleaseError("The checkout has a detached HEAD.")) { try repository.git.currentBranch() }
  }

  @Test func failsWithoutARemoteHead() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    // An empty bare repository has no HEAD target to report.
    let empty = repository.directory.appendingPathComponent("empty.git")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    try repository.git(in: empty, "init", "--quiet", "--bare")
    try repository.gitWork("remote", "add", "empty", empty.path)
    #expect(throws: ReleaseError("Cannot determine the default branch of empty.")) { try repository.git.defaultBranch(remote: "empty") }
  }

  @Test func readsTagsLocallyAndOnTheRemote() throws {
    let repository = try TestRepository(tags: ["1.0.0", "v2.0.0"])
    defer { repository.remove() }
    let tags = try repository.git.tags()
    #expect(Set(tags) == ["1.0.0", "v2.0.0"])
    #expect(try repository.git.localTagExists("1.0.0"))
    #expect(try !repository.git.localTagExists("3.0.0"))
    let actual = try repository.git.remoteTag(remote: "origin", tag: "1.0.0")
    let expected = try repository.git.head()
    #expect(actual == expected)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "3.0.0") == nil)
  }

  @Test func readsTheTagsInTheHistoryOfACommit() throws {
    let repository = try TestRepository(tags: ["1.0.0"])
    defer { repository.remove() }
    try repository.gitWork("branch", "--quiet", "1-0-stable")
    try repository.write("a.txt", "a")
    try repository.commit("Add a")
    try repository.gitWork("tag", "2.0.0")
    #expect(try repository.git.tags(mergedInto: "1-0-stable") == ["1.0.0"])
    #expect(try Set(repository.git.tags(mergedInto: "HEAD")) == ["1.0.0", "2.0.0"])
  }

  @Test func dereferencesAnnotatedTags() throws {
    let repository = try TestRepository(tags: [])
    defer { repository.remove() }
    try repository.gitWork("tag", "--annotate", "-m", "Annotated", "5.0.0")
    try repository.gitWork("push", "--quiet", "origin", "5.0.0")
    let actual = try repository.git.remoteTag(remote: "origin", tag: "5.0.0")
    let expected = try repository.git.head()
    #expect(actual == expected)
  }

  @Test func commitsOnlyTheGivenPaths() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.write("b.txt", "b")
    try repository.git.commit(paths: ["a.txt"], message: "Add a")
    #expect(try repository.gitWork("show", "--name-only", "--format=", "HEAD") == "a.txt")
    #expect(try repository.gitWork("status", "--porcelain") == "?? b.txt")
  }

  @Test func restoresFiles() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let original = try repository.read("CHANGELOG.md")
    try repository.write("CHANGELOG.md", "changed")
    try repository.git.restore(["CHANGELOG.md"])
    try repository.git.restore([])
    #expect(try repository.read("CHANGELOG.md") == original)
  }

  @Test func pushesTogetherOrNotAtAll() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.git.commit(paths: ["a.txt"], message: "Add a")
    try repository.git.tag("9.0.0")
    try repository.git.pushAtomically(remote: "origin", refspecs: ["HEAD:refs/heads/master", "refs/tags/9.0.0"])
    let actual = try repository.git.remoteTag(remote: "origin", tag: "9.0.0")
    let expected = try repository.git.head()
    #expect(actual == expected)
  }

  @Test func refusesAPartialPush() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    // Someone else moves master, so pushing from this clone is no longer a fast-forward.
    let other = try repository.clone()
    try "x".write(to: other.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
    try repository.git(in: other, "add", "x.txt")
    try repository.git(in: other, "commit", "--quiet", "-m", "Other")
    try repository.git(in: other, "push", "--quiet", "origin", "master")

    try repository.write("a.txt", "a")
    try repository.git.commit(paths: ["a.txt"], message: "Add a")
    try repository.git.tag("9.0.0")
    #expect(throws: ReleaseError.self) {
      try repository.git.pushAtomically(remote: "origin", refspecs: ["HEAD:refs/heads/master", "refs/tags/9.0.0"])
    }
    #expect(try repository.git.remoteTag(remote: "origin", tag: "9.0.0") == nil)
  }
}
