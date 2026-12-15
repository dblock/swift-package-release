import Foundation

/// A semantic version with numeric major, minor, and patch parts. Pre-release and build metadata are not supported.
public struct Version: Comparable, Hashable, CustomStringConvertible, Sendable {
  public let major: Int
  public let minor: Int
  public let patch: Int

  public init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  /// Parses `1.2.3`. Anything else, including a leading `v`, a missing part, or a suffix, is rejected.
  public init?(_ string: String) {
    let parts = string.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    var numbers: [Int] = []
    for part in parts {
      guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), part == "0" || !part.hasPrefix("0"), let number = Int(part)
      else {
        return nil
      }
      numbers.append(number)
    }
    self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
  }

  public var description: String { "\(major).\(minor).\(patch)" }

  public static func < (lhs: Version, rhs: Version) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }

  public func bumped(_ bump: Bump) -> Version {
    switch bump {
    case .major: return Version(major: major + 1, minor: 0, patch: 0)
    case .minor: return Version(major: major, minor: minor + 1, patch: 0)
    case .patch: return Version(major: major, minor: minor, patch: patch + 1)
    case .exact(let version): return version
    }
  }
}

/// How to choose the version of a release.
public enum Bump: Equatable, Sendable {
  case major
  case minor
  case patch
  case exact(Version)

  /// Parses `major`, `minor`, `patch`, or a version such as `1.2.3`.
  public init?(argument: String) {
    switch argument {
    case "major": self = .major
    case "minor": self = .minor
    case "patch": self = .patch
    default:
      guard let version = Version(argument) else { return nil }
      self = .exact(version)
    }
  }
}
