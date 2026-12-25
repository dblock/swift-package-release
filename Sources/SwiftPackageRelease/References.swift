import Foundation

/// Rewrites versions in files that follow or pin the package version.
public enum References {
  /// Replaces the capture group of every match of the reference's pattern with the version, and returns the new text.
  /// Throws when the pattern is invalid, does not have exactly one capture group, or matches nothing.
  public static func updated(_ text: String, for reference: Configuration.Reference, version: Version) throws -> String {
    guard let result = try replacing(expression(for: reference), in: text, for: reference, version: version) else {
      throw ReleaseError("The pattern for \(reference.file) does not match: \(reference.pattern)")
    }
    return result
  }

  /// The pattern of a reference, which must have exactly one capture group.
  static func expression(for reference: Configuration.Reference) throws -> NSRegularExpression {
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(pattern: reference.pattern, options: [.anchorsMatchLines])
    } catch {
      throw ReleaseError("The pattern for \(reference.file) is not a valid regular expression: \(reference.pattern)")
    }
    guard expression.numberOfCaptureGroups == 1 else {
      throw ReleaseError("The pattern for \(reference.file) must have exactly one capture group: \(reference.pattern)")
    }
    return expression
  }

  /// The text with the capture group of every match replaced with the version, or nil when nothing matches.
  static func replacing(
    _ expression: NSRegularExpression, in text: String, for reference: Configuration.Reference, version: Version
  ) throws -> String? {
    let whole = NSRange(text.startIndex..., in: text)
    let matches = expression.matches(in: text, range: whole)
    guard !matches.isEmpty else { return nil }
    var result = text
    // Replace from the end so that earlier ranges stay valid.
    for match in matches.reversed() {
      guard let range = Range(match.range(at: 1), in: result) else {
        throw ReleaseError("The pattern for \(reference.file) matched without capturing a version: \(reference.pattern)")
      }
      result.replaceSubrange(range, with: version.description)
    }
    // A pattern such as `(\d+\.\d+\.\d+)` captures only part of a prerelease, so the next release would append to what is left.
    if version.isPrerelease {
      for match in expression.matches(in: result, range: NSRange(result.startIndex..., in: result)) {
        guard let range = Range(match.range(at: 1), in: result), result[range] == version.description else {
          throw ReleaseError(
            "The pattern for \(reference.file) does not capture all of the prerelease version \(version): \(reference.pattern)")
        }
      }
    }
    return result
  }

  /// Reads the first captured version of a reference, or nil when there is no match.
  public static func version(in text: String, for reference: Configuration.Reference) throws -> Version? {
    guard let expression = try? NSRegularExpression(pattern: reference.pattern, options: [.anchorsMatchLines]),
      expression.numberOfCaptureGroups == 1,
      let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(match.range(at: 1), in: text)
    else { return nil }
    return Version(String(text[range]))
  }
}
