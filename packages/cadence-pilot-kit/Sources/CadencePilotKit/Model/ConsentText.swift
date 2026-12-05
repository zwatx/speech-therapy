import Foundation

/// The consent and assent wording. The protocol team writes it
/// (`work/cadence-rebuild-20261204/pilot/consent/strings.json`); the kit bundles a copy.
public struct ConsentText: Codable, Equatable, Sendable {
  /// Recorded in the manifest as `parent_consent_version`.
  public var version: String
  /// True while the wording is unreviewed. The kit then shows the review notice.
  public var draft: Bool
  public var reviewNotice: String
  public var parentTitle: String
  public var parentBody: String
  public var parentAgree: String
  public var parentDecline: String
  public var childTitle: String
  public var childBody: String
  public var childAgree: String
  public var childDecline: String
  public var contact: String

  enum CodingKeys: String, CodingKey {
    case version, draft
    case reviewNotice = "review_notice"
    case parentTitle = "parent_title"
    case parentBody = "parent_body"
    case parentAgree = "parent_agree"
    case parentDecline = "parent_decline"
    case childTitle = "child_title"
    case childBody = "child_body"
    case childAgree = "child_agree"
    case childDecline = "child_decline"
    case contact
  }

  public static func bundled() throws -> ConsentText {
    guard let url = Bundle.module.url(forResource: "consent-strings", withExtension: "json") else {
      throw CocoaError(.fileNoSuchFile)
    }
    return try load(from: url)
  }

  public static func load(from url: URL) throws -> ConsentText {
    try JSONDecoder().decode(ConsentText.self, from: Data(contentsOf: url))
  }
}
