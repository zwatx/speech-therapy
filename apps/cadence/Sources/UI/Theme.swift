import SwiftUI
import UIKit

/// Paper and ink, with a little color: tomato marks the sound being practiced and the record
/// control; green marks a clear sound; ochre marks a sound to try again.
nonisolated enum Theme {
  static let paper = adaptive(0xF6F2EA, dark: 0x14120F)
  static let ink = adaptive(0x1C1A16, dark: 0xF3EEE4)
  static let muted = adaptive(0x6B6459, dark: 0xA79F92)
  static let faint = adaptive(0xA39B8E, dark: 0x6E675C)
  static let hairline = adaptive(0xE2DBCE, dark: 0x2E2A24)
  static let wash = adaptive(0xEEE8DD, dark: 0x1E1B17)
  static let accent = adaptive(0xBC4219, dark: 0xF07A52)
  static let accentWash = adaptive(0xF6E4DA, dark: 0x3A2118)
  static let onAccent = adaptive(0xFFFFFF, dark: 0x14120F)
  static let clear = adaptive(0x2E7A4C, dark: 0x6FCF97)
  static let clearWash = adaptive(0xE3EEE2, dark: 0x18291D)
  static let again = adaptive(0x8F6200, dark: 0xE8B64C)

  static let gutter: CGFloat = 24
  static let readableWidth: CGFloat = 560

  static func adaptive(_ light: UInt32, dark: UInt32) -> Color {
    func color(_ hex: UInt32) -> UIColor {
      UIColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
  }
}

extension Font {
  /// New York, for words and titles.
  static func serif(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .system(style, design: .serif, weight: weight)
  }
}

// MARK: - Buttons

/// The one main action on a screen: a full-width ink capsule.
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.semibold))
      .multilineTextAlignment(.center)
      .padding(.horizontal, 24)
      .padding(.vertical, 14)
      .frame(maxWidth: .infinity, minHeight: 54)
      .foregroundStyle(Theme.paper)
      .background(isEnabled ? Theme.ink : Theme.faint, in: Capsule())
      .opacity(configuration.isPressed ? 0.8 : 1)
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
      .contentShape(Capsule())
  }
}

/// The second of two equal actions: the same size as the primary, outlined.
struct SecondaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.semibold))
      .multilineTextAlignment(.center)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .frame(maxWidth: .infinity, minHeight: 54)
      .foregroundStyle(Theme.ink)
      .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.35), lineWidth: 1.5))
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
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

/// A small outlined pill for in-content controls such as Hear it and Play back.
struct PillButtonStyle: ButtonStyle {
  var active = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 16)
      .frame(minHeight: 44)
      .foregroundStyle(active ? Theme.paper : Theme.ink)
      .background(active ? Theme.ink : Color.clear, in: Capsule())
      .overlay(Capsule().strokeBorder(Theme.ink.opacity(active ? 0 : 0.22)))
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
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

// MARK: - Layout helpers

struct Hairline: View {
  var body: some View {
    Rectangle().fill(Theme.hairline).frame(height: 1).accessibilityHidden(true)
  }
}

extension View {
  /// Page background and readable width.
  func page() -> some View {
    frame(maxWidth: Theme.readableWidth)
      .frame(maxWidth: .infinity)
      .background(Theme.paper.ignoresSafeArea())
  }
}

extension AnyTransition {
  /// Slides a new word in, or just fades with Reduce Motion.
  static func wordChange(reduceMotion: Bool) -> AnyTransition {
    reduceMotion
      ? .opacity
      : .asymmetric(
        insertion: .move(edge: .trailing).combined(with: .opacity),
        removal: .move(edge: .leading).combined(with: .opacity))
  }
}

/// Speaks VoiceOver announcements for changes that happen without a tap.
@MainActor
enum Announce {
  static func say(_ text: String) {
    AccessibilityNotification.Announcement(text).post()
  }
}
