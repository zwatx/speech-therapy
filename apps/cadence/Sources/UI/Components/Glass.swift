import SwiftUI

/// The page: plain paper. (Kept as a view so screens can layer content over it.)
struct AmbientBackground: View {
  var tint: Color = Theme.accent
  var intensity: Double = 1

  var body: some View {
    Theme.paper.ignoresSafeArea().accessibilityHidden(true)
  }
}

/// Close on the left, optional content in the middle, optional actions on the right, all as
/// floating glass.
struct TopBar<Center: View, Trailing: View>: View {
  let close: () -> Void
  @ViewBuilder var center: () -> Center
  @ViewBuilder var trailing: () -> Trailing

  init(
    close: @escaping () -> Void, @ViewBuilder center: @escaping () -> Center,
    @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
  ) {
    self.close = close
    self.center = center
    self.trailing = trailing
  }

  var body: some View {
    ZStack {
      center()
      HStack {
        Button(action: close) { Image(systemName: "xmark") }
          .buttonStyle(.glassIcon)
          .accessibilityLabel("Close")
          .accessibilityIdentifier("close")
        Spacer()
        GlassEffectContainer(spacing: 8) {
          HStack(spacing: 8) { trailing() }
        }
      }
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 56)
  }
}

/// A sound's letters in serif, in a soft disc: the sound's mark throughout the app.
struct SoundBubble: View {
  let sound: Sound
  var size: CGFloat = 56
  var color: Color = Theme.accent
  var filled = false

  var body: some View {
    // Capitalized so a lone "l" never reads as "I".
    Text(sound.letters.capitalized)
      .font(.system(size: size * (sound.letters.count > 1 ? 0.4 : 0.5), weight: .regular, design: .serif))
      .foregroundStyle(filled ? Theme.onAccent : color)
      .frame(width: size, height: size)
      .background(Circle().fill(filled ? color : wash))
      .accessibilityHidden(true)
  }

  private var wash: Color {
    color == Theme.clear ? Theme.clearWash : color == Theme.accent ? Theme.accentWash : Theme.wash
  }
}

/// A ring showing a share from 0 to 1.
struct ProgressRing: View {
  let value: Double
  var color: Color = Theme.clear
  var lineWidth: CGFloat = 6

  var body: some View {
    ZStack {
      Circle().stroke(Theme.hairline, lineWidth: lineWidth)
      Circle()
        .trim(from: 0, to: max(0, min(value, 1)))
        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(-90))
    }
    .accessibilityHidden(true)
  }
}

/// A large SF Symbol on a soft disc, used as a screen's graphic.
struct HeroSymbol: View {
  let systemName: String
  var color: Color = Theme.accent
  var size: CGFloat = 120

  var body: some View {
    Image(systemName: systemName)
      .font(.system(size: size * 0.4, weight: .regular))
      .foregroundStyle(color)
      .frame(width: size, height: size)
      .background(Circle().fill(color == Theme.clear ? Theme.clearWash : Theme.accentWash))
      .accessibilityHidden(true)
  }
}

struct PressScaleStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
      .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.3), value: configuration.isPressed)
  }
}

/// A small burst of dots for a clear try. Plays once per trigger; skipped with Reduce Motion.
struct ClearBurst: View {
  let trigger: Int
  @State private var progress: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      ForEach(0..<14, id: \.self) { i in
        let angle = Double(i) / 14 * 2 * .pi + 0.2
        let reach: CGFloat = i.isMultiple(of: 2) ? 70 : 50
        Circle()
          .fill(i.isMultiple(of: 3) ? Theme.accent : Theme.clear)
          .frame(width: i.isMultiple(of: 2) ? 8 : 6, height: i.isMultiple(of: 2) ? 8 : 6)
          .offset(x: cos(angle) * reach * progress * 1.8, y: sin(angle) * reach * progress)
          .opacity(Double(1 - progress) * 1.6)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onChange(of: trigger) {
      guard !reduceMotion else { return }
      progress = 0
      withAnimation(.easeOut(duration: 0.75)) { progress = 1 }
    }
  }
}

/// Left-aligned wrapping layout.
struct FlowLayout: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var widest: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        y += lineHeight + lineSpacing
        x = 0
        lineHeight = 0
      }
      x += size.width + spacing
      widest = max(widest, x - spacing)
      lineHeight = max(lineHeight, size.height)
    }
    return CGSize(width: min(widest, width), height: y + lineHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    var y = bounds.minY
    var lineHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX, x + size.width > bounds.maxX {
        y += lineHeight + lineSpacing
        x = bounds.minX
        lineHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }
  }
}

/// Fills the available height (so Spacers can center things) and scrolls when the content
/// is taller, such as with the mirror on or at the largest text sizes.
struct FitOrScroll<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 0) { content() }
          .frame(maxWidth: .infinity, minHeight: proxy.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }
}
