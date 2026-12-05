import SwiftUI

#if canImport(UIKit)
  import UIKit
#else
  import AppKit
#endif

/// Cadence's paper and ink, with one tomato accent for the sound being practiced and the
/// microphone. Copied from the app (minus Liquid Glass, which needs iOS 26).
enum Theme {
  static let paper = adaptive(0xF6F2EA, dark: 0x14120F)
  static let ink = adaptive(0x1C1A16, dark: 0xF3EEE4)
  static let muted = adaptive(0x6B6459, dark: 0xA79F92)
  static let faint = adaptive(0xA39B8E, dark: 0x6E675C)
  static let hairline = adaptive(0xE2DBCE, dark: 0x2E2A24)
  static let wash = adaptive(0xEEE8DD, dark: 0x1E1B17)
  static let accent = adaptive(0xBC4219, dark: 0xF07A52)
  static let accentWash = adaptive(0xF6E4DA, dark: 0x3A2118)
  static let onAccent = adaptive(0xFFFFFF, dark: 0x14120F)

  static let gutter: CGFloat = 24
  static let readableWidth: CGFloat = 560

  static func adaptive(_ light: UInt32, dark: UInt32) -> Color {
    func rgb(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
      (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
    }
    let (l, d) = (rgb(light), rgb(dark))
    #if canImport(UIKit)
      return Color(uiColor: UIColor { traits in
        let c = traits.userInterfaceStyle == .dark ? d : l
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
      })
    #else
      return Color(nsColor: NSColor(name: nil) { appearance in
        let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
        return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
      })
    #endif
  }
}

extension Font {
  /// New York, for words and titles.
  static func serif(_ style: Font.TextStyle, weight: Font.Weight = .medium) -> Font {
    .system(style, design: .serif, weight: weight)
  }
}

// MARK: - Buttons

/// The one main action on a screen: a full-width ink capsule.
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 24)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: 56)
      .foregroundStyle(isEnabled ? Theme.paper : Theme.faint)
      .background(Capsule().fill(isEnabled ? Theme.ink : Theme.wash))
      .opacity(configuration.isPressed ? 0.8 : 1)
      .contentShape(Capsule())
  }
}

/// The second of two actions: the same size, outlined.
struct SecondaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: 56)
      .foregroundStyle(Theme.ink)
      .background(Capsule().strokeBorder(Theme.ink.opacity(0.25), lineWidth: 1.5))
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }
}

/// A quiet text action.
struct QuietButtonStyle: ButtonStyle {
  var color: Color = Theme.ink
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.medium))
      .foregroundStyle(color)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.35)
  }
}

/// A small outlined capsule for in-content controls such as Hear it.
struct PillButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .padding(.horizontal, 20)
      .frame(minHeight: 48)
      .foregroundStyle(Theme.ink)
      .background(Capsule().fill(Theme.wash))
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
  static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
  static var secondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
  static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

extension ButtonStyle where Self == PillButtonStyle {
  static var pill: PillButtonStyle { PillButtonStyle() }
}

// MARK: - Layout

struct Hairline: View {
  var body: some View {
    Rectangle().fill(Theme.hairline).frame(height: 1).accessibilityHidden(true)
  }
}

/// Speaks VoiceOver announcements for changes that happen without a tap.
@MainActor
enum Announce {
  static func say(_ text: String) {
    AccessibilityNotification.Announcement(text).post()
  }
}
