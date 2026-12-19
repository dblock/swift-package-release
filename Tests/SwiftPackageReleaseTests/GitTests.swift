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

  @Test func readsATagMessageWithoutItsSignature() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let signed = "Release 1.3.0\n\n- Added a thing.\n-----BEGIN PGP SIGNATURE-----\n\nabc\n-----END PGP SIGNATURE-----\n"
    try repository.write("message", signed)
    try repository.gitWork(
      "tag", "--annotate", "--cleanup=verbatim", "--file", repository.work.appendingPathComponent("message").path, "1.3.0")
    #expect(try repository.git.tagMessage("refs/tags/1.3.0") == "Release 1.3.0\n\n- Added a thing.")
    #expect(try repository.git.tagMessage("refs/tags/1.2.0") == nil)
    #expect(try repository.git.remoteTags(remote: "origin") == ["1.2.0": repository.git.head()])
    #expect(try repository.git.isAncestor("refs/tags/1.2.0", of: "HEAD"))
    #expect(throws: ReleaseError.self) { try repository.git.isAncestor("missing", of: "HEAD") }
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
    try repository.git.tag("9.0.0", message: "Release 9.0.0\n")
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
    try repository.git.tag("9.0.0", message: "Release 9.0.0\n")
    #expect(throws: ReleaseError.self) {
      try repository.git.pushAtomically(remote: "origin", refspecs: ["HEAD:refs/heads/master", "refs/tags/9.0.0"])
    }
    #expect(try repository.git.remoteTag(remote: "origin", tag: "9.0.0") == nil)
  }

  @Test func listsChanges() throws {
    let repository = try TestRepository(files: ["README.md": "read me"])
    defer { repository.remove() }
    try repository.write("CHANGELOG.md", "changed")
    try repository.write("new file.txt", "new")
    try repository.write(".build/debug/out", "built")
    try repository.gitWork("mv", "README.md", "MOVED.md")
    #expect(
      try repository.git.changes().sorted { $0.path < $1.path } == [
        CheckoutChange(status: "??", path: ".build/"), CheckoutChange(status: " M", path: "CHANGELOG.md"),
        CheckoutChange(status: "R ", path: "MOVED.md"), CheckoutChange(status: "??", path: "new file.txt"),
      ])
    #expect(try !repository.git.isClean())
  }

  @Test func reportsAFailedStatus() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-not-a-repository-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let error = thrownError { _ = try Git(runner: ProcessRunner(), root: directory).changes() }
    let expected = "git status --porcelain=v1 -z --untracked-files=normal failed with status 128: fatal: not a git repository"
    #expect(error?.message.hasPrefix(expected) == true)
  }

  @Test func listsUntrackedDirectoriesWhateverTheConfiguration() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.gitWork("config", "status.showUntrackedFiles", "all")
    try repository.write(".build/debug/out", "built")
    #expect(try repository.git.changes() == [CheckoutChange(status: "??", path: ".build/")])
  }

  @Test func restoresStagedFiles() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let original = try repository.read("CHANGELOG.md")
    try repository.write("CHANGELOG.md", "changed")
    try repository.gitWork("add", "CHANGELOG.md")
    try repository.git.restore(["CHANGELOG.md"])
    #expect(try repository.read("CHANGELOG.md") == original)
    #expect(try repository.git.isClean())
  }

  @Test func tagsWithTheMessageVerbatim() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let message = "Release 9.0.0\n\n## What's Changed\n\n# Not a comment\n  * Indented   \n\n\n**Full Changelog**: x\n"
    try repository.git.tag("9.0.0", message: message)
    #expect(try repository.gitWork("cat-file", "-t", "9.0.0") == "tag")
    // Read without trimming, so the stored message is compared byte for byte.
    let object = try ProcessRunner().run("git", ["cat-file", "tag", "9.0.0"], in: repository.work).output
    #expect(object.hasSuffix("\n\n" + message))
    let head = try repository.git.head()
    #expect(try repository.gitWork("rev-parse", "9.0.0^{commit}") == head)
  }

  @Test func knowsWhetherThereIsAnIdentity() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(try repository.git.hasIdentity())
    let runner = SelectiveRunner(failing: { $0 == ["git", "var", "GIT_COMMITTER_IDENT"] })
    #expect(try !Git(runner: runner, root: repository.work).hasIdentity())
  }
}
