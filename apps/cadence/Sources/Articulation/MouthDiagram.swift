import SwiftUI

// Layer 3, "How it's made": a side view of the mouth showing where the lips, teeth and
// tongue usually go for a sound. Reference drawing, not feedback.

/// Draws the side view for one pose. `cycle` is a running clock in seconds for the gentle
/// repeating air and voice marks; nil draws them still (screenshots, Reduce Motion).
struct MouthDiagram: View {
  let pose: ArticulatorPose
  var cycle: Double?

  init(pose: ArticulatorPose, cycle: Double? = nil) {
    self.pose = pose
    self.cycle = cycle
  }

  /// A still frame part way from rest (0) to the sound's placement (1).
  init(placement: Placement, progress: Double) {
    self.init(pose: .lerp(.rest, ArticulatorPose(placement), CGFloat(progress)))
  }

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / 240, size.height / 200)
      context.translateBy(x: (size.width - 240 * scale) / 2, y: (size.height - 200 * scale) / 2)
      context.scaleBy(x: scale, y: scale)
      // Thicker strokes when drawn small (a section icon), so lines stay visible.
      draw(pose, in: &context, weight: max(1, 0.8 / (2 * scale)))
    }
    .aspectRatio(240 / 200, contentMode: .fit)
  }

  private func draw(_ g: ArticulatorPose, in context: inout GraphicsContext, weight w: CGFloat) {
    let ink = GraphicsContext.Shading.color(Theme.ink)
    let faint = GraphicsContext.Shading.color(Theme.faint)
    let line = StrokeStyle(lineWidth: 2 * w, lineCap: .round, lineJoin: .round)
    let fine = StrokeStyle(lineWidth: 1.25 * w, lineCap: .round, lineJoin: .round)
    let j = g.jaw
    let clock = cycle ?? 0

    // Forehead and nose.
    var nose = Path()
    nose.move(to: CGPoint(x: 62, y: 0))
    nose.addCurve(
      to: CGPoint(x: 28, y: 56), control1: CGPoint(x: 56, y: 26), control2: CGPoint(x: 34, y: 44))
    nose.addQuadCurve(to: CGPoint(x: 48, y: 68), control: CGPoint(x: 26, y: 68))
    context.stroke(nose, with: ink, style: line)

    // Nose passage (faint) above the roof of the mouth.
    var nasal = Path()
    nasal.move(to: CGPoint(x: 44, y: 62))
    nasal.addCurve(
      to: CGPoint(x: 200, y: 54), control1: CGPoint(x: 90, y: 50), control2: CGPoint(x: 160, y: 44))
    context.stroke(nasal, with: faint, style: StrokeStyle(lineWidth: 1.25 * w, lineCap: .round, dash: [2, 4]))

    // Roof of the mouth: ridge behind the teeth, hard palate, and the soft palate (velum),
    // which lifts against the back of the throat to close the nose, or hangs down to open it.
    func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
      CGPoint(x: a.x + (b.x - a.x) * g.velum, y: a.y + (b.y - a.y) * g.velum)
    }
    var palate = Path()
    palate.move(to: CGPoint(x: 70, y: 80))
    palate.addQuadCurve(to: CGPoint(x: 84, y: 72), control: CGPoint(x: 74, y: 70))
    palate.addCurve(
      to: CGPoint(x: 160, y: 60), control1: CGPoint(x: 104, y: 56), control2: CGPoint(x: 136, y: 52))
    palate.addCurve(
      to: mix(CGPoint(x: 203, y: 70), CGPoint(x: 186, y: 92)),
      control1: mix(CGPoint(x: 178, y: 62), CGPoint(x: 176, y: 64)),
      control2: mix(CGPoint(x: 194, y: 62), CGPoint(x: 184, y: 78)))
    context.stroke(palate, with: ink, style: line)

    // Back of the throat.
    var back = Path()
    back.move(to: CGPoint(x: 204, y: 52))
    back.addCurve(
      to: CGPoint(x: 206, y: 200), control1: CGPoint(x: 214, y: 100), control2: CGPoint(x: 206, y: 150))
    context.stroke(back, with: ink, style: line)

    // Tongue: filled mass, outlined along its top surface only.
    let k = g.tongue
    let t = k[0]
    var surface = Path()
    surface.move(to: t)
    surface.addCurve(to: k[3], control1: k[1], control2: k[2])
    surface.addCurve(to: k[6], control1: k[4], control2: k[5])
    surface.addLine(to: CGPoint(x: k[6].x, y: 200))
    var mass = surface
    // Floor of the mouth, just inside the jaw line.
    mass.addLine(to: CGPoint(x: 172, y: 200))
    mass.addCurve(
      to: CGPoint(x: 76, y: 126 + j), control1: CGPoint(x: 150, y: 168 + j * 0.5),
      control2: CGPoint(x: 96, y: 146 + j))
    mass.addQuadCurve(to: t, control: CGPoint(x: t.x - 6, y: (t.y + 126 + j) / 2))
    mass.closeSubpath()
    context.fill(mass, with: .color(Theme.accentWash))
    context.stroke(surface, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2.5 * w, lineCap: .round, lineJoin: .round))
    var underside = Path()
    underside.move(to: t)
    underside.addQuadCurve(to: CGPoint(x: 76, y: 126 + j), control: CGPoint(x: t.x - 6, y: (t.y + 126 + j) / 2))
    context.stroke(underside, with: .color(Theme.accent.opacity(0.5)), style: fine)

    // Teeth.
    let enamel = GraphicsContext.Shading.color(Theme.paper)
    var upperTooth = Path()
    upperTooth.move(to: CGPoint(x: 64, y: 74))
    upperTooth.addLine(to: CGPoint(x: 72, y: 78))
    upperTooth.addLine(to: CGPoint(x: 66, y: 97))
    upperTooth.addQuadCurve(to: CGPoint(x: 60, y: 95), control: CGPoint(x: 62, y: 98))
    upperTooth.closeSubpath()
    context.fill(upperTooth, with: enamel)
    context.stroke(upperTooth, with: ink, style: fine)

    var lowerTooth = Path()
    lowerTooth.move(to: CGPoint(x: 61, y: 101 + j))
    lowerTooth.addQuadCurve(to: CGPoint(x: 67, y: 100 + j), control: CGPoint(x: 64, y: 98 + j))
    lowerTooth.addLine(to: CGPoint(x: 72, y: 122 + j))
    lowerTooth.addLine(to: CGPoint(x: 64, y: 124 + j))
    lowerTooth.closeSubpath()
    context.fill(lowerTooth, with: enamel)
    context.stroke(lowerTooth, with: ink, style: fine)

    // Lips, chin and jaw.
    let lipFill = GraphicsContext.Shading.color(Theme.wash)
    var upperLip = Path()
    upperLip.move(to: CGPoint(x: 48, y: 68))
    upperLip.addCurve(
      to: CGPoint(x: g.lipFront, y: g.upperLipBottom - 6),
      control1: CGPoint(x: 46, y: 74), control2: CGPoint(x: g.lipFront - 2, y: 78))
    upperLip.addQuadCurve(
      to: CGPoint(x: 58, y: g.upperLipBottom),
      control: CGPoint(x: g.lipFront + 2, y: g.upperLipBottom + 1))
    upperLip.addLine(to: CGPoint(x: 64, y: 74))
    upperLip.closeSubpath()
    context.fill(upperLip, with: lipFill)
    context.stroke(upperLip, with: ink, style: line)

    var lowerLip = Path()
    lowerLip.move(to: CGPoint(x: g.lowerLipBack, y: g.lowerLipTop))
    lowerLip.addQuadCurve(
      to: CGPoint(x: g.lipFront + 1, y: g.lowerLipTop + 7),
      control: CGPoint(x: g.lipFront + 1, y: g.lowerLipTop - 1))
    lowerLip.addCurve(
      to: CGPoint(x: 52, y: 120 + j), control1: CGPoint(x: g.lipFront + 2, y: g.lowerLipTop + 16),
      control2: CGPoint(x: 50, y: 112 + j))
    lowerLip.addLine(to: CGPoint(x: 64, y: 124 + j))
    lowerLip.closeSubpath()
    context.fill(lowerLip, with: lipFill)
    context.stroke(lowerLip, with: ink, style: line)

    var chin = Path()
    chin.move(to: CGPoint(x: 52, y: 120 + j))
    chin.addCurve(
      to: CGPoint(x: 58, y: 150 + j), control1: CGPoint(x: 44, y: 130 + j),
      control2: CGPoint(x: 46, y: 146 + j))
    chin.addCurve(
      to: CGPoint(x: 150, y: 176 + j * 0.4), control1: CGPoint(x: 80, y: 160 + j),
      control2: CGPoint(x: 120, y: 164 + j * 0.6))
    chin.addQuadCurve(to: CGPoint(x: 160, y: 200), control: CGPoint(x: 160, y: 184))
    context.stroke(chin, with: ink, style: line)

    // Air and voice. With a clock they move gently: air streams drift outward, a stop's
    // puff repeats, and the voice zigzag travels up the throat.
    let muted = GraphicsContext.Shading.color(Theme.muted)
    func air(flow: Double) -> StrokeStyle {
      StrokeStyle(lineWidth: 1.5 * w, lineCap: .round, dash: [3, 4], dashPhase: CGFloat(flow))
    }
    if g.nasalAir > 0.01 {
      var marks = context
      marks.opacity = Double(min(1, g.nasalAir))
      if cycle != nil {
        // Air rising through the nose passage.
        marks.stroke(nasal, with: muted, style: air(flow: clock * 9))
      }
      for dy in [-5.0, 0, 5] {
        var stream = Path()
        stream.move(to: CGPoint(x: 26, y: 62 + dy * 0.5))
        stream.addLine(to: CGPoint(x: 6, y: 62 + dy * 1.6))
        marks.stroke(stream, with: muted, style: air(flow: -clock * 9))
      }
    }
    let mouthY = (g.upperLipBottom + g.lowerLipTop) / 2
    if g.mouthAir > 0.01 {
      var marks = context
      marks.opacity = Double(min(1, g.mouthAir))
      for dy in [-4.0, 0, 4] {
        var stream = Path()
        stream.move(to: CGPoint(x: g.lipFront - 5, y: mouthY + dy * 0.3))
        stream.addLine(to: CGPoint(x: g.lipFront - 24, y: mouthY + dy))
        marks.stroke(stream, with: muted, style: air(flow: -clock * 9))
      }
    }
    if g.burst > 0.01 {
      // A puff every 1.8 s: out quickly, then fading. Still: drawn at full length.
      let pulse: Double
      if cycle != nil {
        let p = clock.truncatingRemainder(dividingBy: 1.8)
        pulse = p < 0.25 ? p / 0.25 : max(0, 1 - (p - 0.25) / 0.7)
      } else {
        pulse = 1
      }
      var marks = context
      marks.opacity = Double(min(1, g.burst)) * (0.3 + 0.7 * pulse)
      let reach = 11 + 8 * pulse
      for dy in [-8.0, 0, 8] {
        var stream = Path()
        stream.move(to: CGPoint(x: g.lipFront - 5, y: mouthY + dy * 0.3))
        stream.addLine(to: CGPoint(x: g.lipFront - 5 - reach, y: mouthY + dy * reach / 19))
        marks.stroke(stream, with: muted, style: StrokeStyle(lineWidth: 1.5 * w, lineCap: .round, dash: [3, 4]))
      }
    }
    if g.voice > 0.01 {
      // Triangle wave down the throat; with a clock its phase drifts so it hums.
      func wave(_ u: Double) -> Double {
        let f = u - (u / 1).rounded(.down)
        return f < 0.5 ? -1 + 4 * f : 3 - 4 * f
      }
      let phase = cycle.map { $0 * 1.2 } ?? 0
      var buzz = Path()
      for step in 0...60 {
        let y = 160 + Double(step) * 0.5
        let point = CGPoint(x: 199 + 3 * wave((y - 160) / 10 - phase), y: y)
        if step == 0 { buzz.move(to: point) } else { buzz.addLine(to: point) }
      }
      var marks = context
      marks.opacity = Double(min(1, g.voice))
      marks.stroke(
        buzz, with: .color(Theme.accent),
        style: StrokeStyle(lineWidth: 1.75 * w, lineCap: .round, lineJoin: .round))
    }
  }
}

/// The animated diagram with its plain-language legend.
struct HowItsMadeView: View {
  let soundID: String
  /// The practice word, when there is one, so the mouth can also play the whole word.
  var word: PracticeWord?

  private var guide: SoundGuide { SoundGuides.guide(for: soundID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      MouthPlayerView(soundID: soundID, word: word, diagramHeight: 210)
        .frame(maxWidth: .infinity)

      Text(guide.howTo)
        .font(.serif(.title3))
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)

      VStack(spacing: 0) {
        if !guide.lips.isEmpty {
          step("Lips", guide.lips) {
            LipsView(live: LipShape.target(for: soundID)).frame(width: 52, height: 28)
          }
        }
        if !guide.tongue.isEmpty {
          step("Tongue", guide.tongue) {
            // A tiny side view of this sound's tongue position.
            MouthDiagram(placement: .forSound(soundID), progress: 1).padding(3)
          }
        }
        if !guide.air.isEmpty {
          step("Voice", guide.air) { symbol(guide.voice == .on ? "waveform" : "wind") }
        }
      }
    }
  }

  /// One placement part: a small picture, then one line, "**Lips** open a little".
  private func step<Graphic: View>(
    _ title: String, _ value: String, @ViewBuilder graphic: () -> Graphic
  ) -> some View {
    HStack(alignment: .center, spacing: 14) {
      graphic()
        .frame(width: 56, height: 36)
        .background(Theme.wash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
      Text("\(Text(title).fontWeight(.semibold)) \(Self.continuation(of: value, after: title))")
        .font(.body)
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.vertical, 10)
    .ruled()
    .accessibilityElement(children: .combine)
  }

  /// The guide's value read on from the part name: "Open a little" → "open a little", and
  /// "Voice off, soft air" after "Voice" → "off, soft air". Letter names (TH) stay capitals.
  static func continuation(of value: String, after title: String) -> String {
    var rest = Substring(value)
    let prefix = title + " "
    if rest.lowercased().hasPrefix(prefix.lowercased()) { rest = rest.dropFirst(prefix.count) }
    guard let first = rest.first else { return String(rest) }
    if let second = rest.dropFirst().first, second.isUppercase { return String(rest) }
    return first.lowercased() + rest.dropFirst()
  }

  private func symbol(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 18, weight: .medium))
      .foregroundStyle(Theme.accent)
  }
}

#Preview("Diagrams") {
  ScrollView {
    VStack(spacing: 24) {
      ForEach(["p", "f", "th", "s", "sh", "r", "k"], id: \.self) { id in
        VStack {
          Text(id).font(.serif(.title))
          MouthDiagram(placement: .forSound(id), progress: 1).frame(height: 180)
        }
      }
    }
    .padding()
  }
  .background(Theme.paper)
}
