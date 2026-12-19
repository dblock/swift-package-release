import Foundation

/// A change `git status` reports: two status letters, such as `??` for an untracked file, and a path from the repository root.
public struct CheckoutChange: Equatable, Sendable {
  public let status: String
  public let path: String

  public init(status: String, path: String) {
    self.status = status
    self.path = path
  }
}

/// Explains a checkout that is not clean, and names the `.gitignore` lines for what Swift Package Manager writes into it.
enum CleanCheckout {
  /// The paths listed in an error, so a checkout full of build output does not flood it.
  static let listed = 20

  /// The message, the changes, and the `.gitignore` lines when untracked files are Swift Package Manager output.
  static func message(_ message: String, changes: [CheckoutChange]) -> String {
    var lines = ["\(message) (\(changes.count) \(changes.count == 1 ? "path" : "paths")):"]
    lines += changes.prefix(listed).map { "  \($0.status) \($0.path)" }
    if changes.count > listed { lines.append("  ... \(changes.count - listed) more") }
    let ignores = ignores(for: changes)
    if !ignores.isEmpty {
      let lockfile = ignores.contains { $0.hasSuffix("/Package.resolved") } ? " (or commit Package.resolved)" : ""
      lines.append("Swift Package Manager wrote these into the checkout; add them to .gitignore\(lockfile):")
      lines += ignores.map { "  \($0)" }
    }
    return lines.joined(separator: "\n")
  }

  /// `.gitignore` lines, anchored at the repository root, for untracked `.build` and `.swiftpm` directories and `Package.resolved` files.
  static func ignores(for changes: [CheckoutChange]) -> [String] {
    changes.compactMap { change -> String? in
      guard change.status == "??" else { return nil }
      let name = change.path.split(separator: "/").last.map(String.init) ?? ""
      let directory = change.path.hasSuffix("/")
      switch (name, directory) {
      case (".build", true), (".swiftpm", true), ("Package.resolved", false): return "/" + change.path
      default: return nil
      }
    }
  }
}
