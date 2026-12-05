import SwiftUI
import UIKit

/// Paper and ink, with a little color: tomato marks the sound being practiced and the
/// microphone; green marks a clear sound; ochre marks a sound to try again. Liquid Glass is
/// kept to controls (buttons, the microphone, bars), never content.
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
  /// New York, for words, titles and numbers.
  static func serif(_ style: Font.TextStyle, weight: Font.Weight = .medium) -> Font {
    .system(style, design: .serif, weight: weight)
  }
}

// MARK: - Buttons

/// The one main action on a screen: a full-width ink Liquid Glass capsule.
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 24)
      .frame(maxWidth: .infinity, minHeight: 54)
      .foregroundStyle(isEnabled ? Theme.paper : Theme.faint)
      .glassEffect(
        isEnabled ? .regular.tint(Theme.ink).interactive() : .regular, in: Capsule())
      .opacity(configuration.isPressed ? 0.85 : 1)
      .contentShape(Capsule())
  }
}

/// The second of two actions: the same size, clear glass.
struct SecondaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 20)
      .frame(maxWidth: .infinity, minHeight: 54)
      .foregroundStyle(Theme.ink)
      .glassEffect(.regular.interactive(), in: Capsule())
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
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

/// A small glass capsule for in-content controls such as Hear it and Watch.
struct PillButtonStyle: ButtonStyle {
  var active = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 16)
      .frame(minHeight: 44)
      .foregroundStyle(active ? Theme.paper : Theme.ink)
      .glassEffect(
        active ? .regular.tint(Theme.ink).interactive() : .regular.interactive(),
        in: Capsule())
      .contentShape(Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
  }
}

/// A round glass icon button (close, how, mirror, play back).
struct GlassIconButtonStyle: ButtonStyle {
  var size: CGFloat = 44
  var tint: Color?
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: size * 0.4, weight: .semibold))
      .foregroundStyle(tint == nil ? Theme.ink : Theme.onAccent)
      .frame(width: size, height: size)
      .glassEffect(
        tint.map { .regular.tint($0).interactive() } ?? .regular.interactive(), in: Circle())
      .contentShape(Circle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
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

extension ButtonStyle where Self == GlassIconButtonStyle {
  static var glassIcon: GlassIconButtonStyle { GlassIconButtonStyle() }
}

// MARK: - Layout helpers

struct Hairline: View {
  var body: some View {
    Rectangle().fill(Theme.hairline).frame(height: 1).accessibilityHidden(true)
  }
}

extension View {
  /// Readable width, centered.
  func page() -> some View {
    frame(maxWidth: Theme.readableWidth)
      .frame(maxWidth: .infinity)
      .background(Theme.paper.ignoresSafeArea())
  }

  /// A section ruled off with a hairline above it, on plain paper (no cards).
  func ruled() -> some View {
    overlay(alignment: .top) { Hairline() }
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
