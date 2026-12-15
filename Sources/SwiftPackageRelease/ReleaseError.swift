import Foundation

/// A release failure with a message meant for people, ending in a period.
public struct ReleaseError: Error, CustomStringConvertible, Equatable {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
}
