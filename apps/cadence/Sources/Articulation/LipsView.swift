import SwiftUI

/// A front view of the lips as a few relative amounts, 0…1. Display only: the live one comes
/// from ARKit blend shapes normalized to the child's own range, never millimetres.
nonisolated struct LipShape: Equatable, Sendable {
  var open: Double = 0.2
  var spread: Double = 0.2
  var round: Double = 0
  var closed: Double = 0
  var tuck: Double = 0
  var tongue: Double = 0

  /// The child's mouth right now, from one face-tracking frame.
  init(frame: MouthFrame, calibration: MouthCalibration) {
    open = calibration.normalized(.jawOpen, frame)
    spread = calibration.normalized(.spread, frame)
    round = calibration.normalized(.rounding, frame)
    closed = calibration.normalized(.lipClosure, frame)
    tuck = calibration.normalized(.lowerLipTuck, frame)
    tongue = calibration.normalized(.tongueOut, frame)
  }

  init(open: Double = 0.2, spread: Double = 0.2, round: Double = 0, closed: Double = 0,
    tuck: Double = 0, tongue: Double = 0)
  {
    self.open = open
    self.spread = spread
    self.round = round
    self.closed = closed
    self.tuck = tuck
    self.tongue = tongue
  }

  /// An illustrative lip shape for each sound, following the same phonetic descriptions
  /// as `MouthTargets`. Sounds made inside the mouth get a relaxed, slightly open mouth.
  static func target(for soundID: String) -> LipShape {
    switch soundID {
    case "p", "b", "m": LipShape(open: 0, spread: 0.2, closed: 1)
    case "f", "v": LipShape(open: 0.15, spread: 0.25, tuck: 0.85)
    case "th", "voiced-th": LipShape(open: 0.3, spread: 0.25, tongue: 0.6)
    case "sh", "ch", "j", "zh": LipShape(open: 0.25, spread: 0, round: 0.75)
    case "s", "z": LipShape(open: 0.1, spread: 0.65)
    case "w": LipShape(open: 0.15, spread: 0, round: 1)
    case "r": LipShape(open: 0.25, spread: 0.05, round: 0.35)
    default: LipShape(open: 0.3, spread: 0.25)
    }
  }
}

/// Front-view lips. With `target`, the sound's shape is drawn as a dashed outline under the
/// live mouth, so a child can line the two up.
struct LipsView: View {
  let live: LipShape?
  var target: LipShape?

  var body: some View {
    Canvas { context, size in
      let targetOutline = target.map { Self.outer($0, in: size) }
      if let targetOutline { context.fill(targetOutline, with: .color(Theme.accentWash)) }
      if let live { Self.draw(live, in: &context, size: size) }
      // The target outline goes on top so it stays visible over the live lips.
      if let targetOutline {
        context.stroke(
          targetOutline, with: .color(Theme.accent),
          style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5]))
      }
    }
    .accessibilityHidden(true)
  }

  // MARK: Geometry

  private static func metrics(_ s: LipShape, _ size: CGSize) -> (center: CGPoint, width: CGFloat, gap: CGFloat, lip: CGFloat) {
    let center = CGPoint(x: size.width / 2, y: size.height / 2)
    let base = min(size.width * 0.86, size.height * 1.9)
    let width = base * CGFloat(0.8 + 0.25 * s.spread - 0.32 * s.round)
    let closedness = max(s.closed, 0)
    let gap = max(0, size.height * CGFloat(0.06 + 0.4 * s.open) * CGFloat(1 - closedness))
    let lip = size.height * CGFloat(0.16 + 0.05 * s.round)
    return (center, width, gap, lip)
  }

  /// The outside of both lips.
  static func outer(_ s: LipShape, in size: CGSize) -> Path {
    let m = metrics(s, size)
    let halfW = m.width / 2
    let top = m.center.y - m.gap / 2 - m.lip
    let bottom = m.center.y + m.gap / 2 + m.lip * CGFloat(1.15 - 0.5 * s.tuck)
    let left = CGPoint(x: m.center.x - halfW, y: m.center.y)
    let right = CGPoint(x: m.center.x + halfW, y: m.center.y)
    let corner = CGFloat(0.45 + 0.3 * s.round)  // rounder lips have fuller corners
    var path = Path()
    path.move(to: left)
    // Upper lip with a soft cupid's bow.
    path.addCurve(
      to: CGPoint(x: m.center.x - halfW * 0.18, y: top),
      control1: CGPoint(x: left.x + halfW * 0.1, y: m.center.y - (m.center.y - top) * corner),
      control2: CGPoint(x: m.center.x - halfW * 0.55, y: top))
    path.addQuadCurve(
      to: CGPoint(x: m.center.x + halfW * 0.18, y: top),
      control: CGPoint(x: m.center.x, y: top + m.lip * 0.18))
    path.addCurve(
      to: right,
      control1: CGPoint(x: m.center.x + halfW * 0.55, y: top),
      control2: CGPoint(x: right.x - halfW * 0.1, y: m.center.y - (m.center.y - top) * corner))
    // Lower lip.
    path.addCurve(
      to: left,
      control1: CGPoint(x: right.x - halfW * 0.15, y: bottom),
      control2: CGPoint(x: left.x + halfW * 0.15, y: bottom))
    path.closeSubpath()
    return path
  }

  /// The opening between the lips.
  static func inner(_ s: LipShape, in size: CGSize) -> Path? {
    let m = metrics(s, size)
    guard m.gap > 1.5 else { return nil }
    let w = m.width * CGFloat(0.8 - 0.25 * s.round)
    let rect = CGRect(x: m.center.x - w / 2, y: m.center.y - m.gap / 2, width: w, height: m.gap)
    return Path(roundedRect: rect, cornerRadius: min(rect.height, rect.width) / 2)
  }

  /// The inside of the mouth stays dark in both appearances, so it never reads as a
  /// light hole in Dark Mode.
  private static let mouthInside = Color(red: 0.2, green: 0.12, blue: 0.1)

  private static func draw(_ s: LipShape, in context: inout GraphicsContext, size: CGSize) {
    let m = metrics(s, size)
    let outline = outer(s, in: size)
    context.fill(outline, with: .color(Theme.accent.opacity(0.45)))
    if let opening = inner(s, in: size) {
      context.fill(opening, with: .color(Self.mouthInside))
      var inside = context
      inside.clip(to: opening)
      // Top teeth.
      let teeth = CGRect(
        x: m.center.x - m.width * 0.25, y: m.center.y - m.gap / 2, width: m.width * 0.5,
        height: max(3, min(m.gap * 0.32, 9)))
      inside.fill(Path(roundedRect: teeth, cornerRadius: 2), with: .color(.white))
      // Tongue tip.
      if s.tongue > 0.12 {
        let tw = m.width * 0.34
        let th = m.gap * CGFloat(0.35 + 0.4 * s.tongue)
        let tongue = CGRect(x: m.center.x - tw / 2, y: m.center.y + m.gap / 2 - th, width: tw, height: th * 1.4)
        inside.fill(Path(ellipseIn: tongue), with: .color(Color(red: 0.89, green: 0.45, blue: 0.45)))
      }
    } else {
      // Lips together: one line where they meet.
      var seam = Path()
      seam.move(to: CGPoint(x: m.center.x - m.width * 0.4, y: m.center.y))
      seam.addQuadCurve(
        to: CGPoint(x: m.center.x + m.width * 0.4, y: m.center.y),
        control: CGPoint(x: m.center.x, y: m.center.y + 2))
      context.stroke(seam, with: .color(Theme.ink.opacity(0.7)), lineWidth: 1.5)
    }
    context.stroke(outline, with: .color(Theme.ink), lineWidth: 2)
  }
}

/// Whether the live lips are inside every target band for the sound right now. Display
/// only; the per-try lip result still comes from the recorded window (`LipCheck`).
nonisolated enum LiveLipMatch {
  static func matches(soundID: String, frame: MouthFrame, calibration: MouthCalibration) -> Bool? {
    guard let target = MouthTargets.target(for: soundID), frame.tracked else { return nil }
    return target.rules.allSatisfy { rule in
      rule.band.contains(calibration.normalized(rule.feature, frame))
    }
  }
}

#Preview("Lips") {
  VStack(spacing: 20) {
    ForEach(["m", "f", "th", "sh", "s", "w", "r", "k"], id: \.self) { id in
      HStack {
        Text(id).frame(width: 30)
        LipsView(live: LipShape.target(for: id), target: nil).frame(height: 70)
        LipsView(live: LipShape(open: 0.3), target: LipShape.target(for: id)).frame(height: 70)
      }
    }
  }
  .padding()
}
