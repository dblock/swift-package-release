import Foundation

/// A downloaded file and the name it had at its source.
public struct FetchedFile: Equatable, Sendable {
  public let name: String
  public let data: Data

  public init(name: String, data: Data) {
    self.name = name
    self.data = data
  }
}

/// Fetches the files of downloads. Implementations check sizes and any digest their source publishes, check every match before
/// fetching the first, and hand each file over as soon as it is fetched, so that only one is in memory at a time.
public protocol Fetcher: Sendable {
  /// Every artifact of the current GitHub Actions run whose name matches, as ZIP files.
  func artifacts(matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws
  /// Every asset of the published release with the tag whose name matches.
  func releaseAssets(tag: String, matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws
  /// The file at an HTTPS URL, fetched without credentials.
  func file(at url: URL) throws -> Data
}

/// Runs the downloads of a release into their directories.
enum Downloads {
  /// The largest single download, and the most an artifact may expand to.
  static let limit = 1 << 30

  /// Checks that every directory is inside the root, ignored by Git, not reached through a file or a link, and empty or absent.
  static func check(_ downloads: [any Download], root: URL, runner: CommandRunner) throws {
    for into in Set(downloads.map(\.into)).sorted() {
      var current = root
      var absent = false
      for segment in into.split(separator: "/") {
        current = current.appendingPathComponent(String(segment))
        guard FileManager.default.fileExists(atPath: current.path) || (try? ReleaseAssets.fileType(current)) == .typeSymbolicLink else {
          absent = true
          break
        }
        guard try ReleaseAssets.fileType(current) == .typeDirectory else {
          throw ReleaseError("The download directory \(into) must not pass through a file or a symbolic link.")
        }
      }
      // A file inside the directory matches patterns such as `/dist/`, which only match directories, before the directory exists.
      let result = try runner.run("git", ["check-ignore", "--quiet", "--", "\(into)/spr-download"], in: root)
      switch result.status {
      case 0: break
      case 1: throw ReleaseError("The download directory \(into) must be ignored by Git, such as one under .build.")
      default: throw ReleaseError("git check-ignore failed for \(into): \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))")
      }
      if !absent, !(try FileManager.default.contentsOfDirectory(atPath: current.path).isEmpty) {
        throw ReleaseError("The download directory \(into) must be empty or absent. Remove it to retry a failed download.")
      }
    }
  }

  /// Checks every directory, then downloads every entry. A file is never overwritten, so two downloads of the same path fail.
  static func run(
    _ downloads: [any Download], root: URL, fetcher: Fetcher, runner: CommandRunner, report: @escaping Reporter = { _ in }
  ) throws {
    try check(downloads, root: root, runner: runner)
    let writer = DownloadWriter(root: root, runner: runner, report: report)
    for download in downloads {
      try writer.createDirectory(download.into)
      try download.download(fetcher: fetcher, writer: writer)
    }
  }
}
