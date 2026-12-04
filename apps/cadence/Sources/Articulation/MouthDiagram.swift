import SwiftUI

// Layer 3, "How it's made": a side view of the mouth showing where the lips, teeth and
// tongue usually go for a sound. Reference drawing, not feedback.

/// Key points of the drawing in a 240 × 200 design space, face toward the left.
struct MouthGeometry: Equatable {
  var tip: CGPoint
  var dorsum: CGPoint
  var jaw: CGFloat  // how far the jaw has dropped, design units
  var lipFront: CGFloat  // x of the lips' front edge
  var upperLipBottom: CGFloat
  var lowerLipTop: CGFloat
  var lowerLipBack: CGFloat  // x where the lower lip's inner edge sits

  init(_ p: Placement) {
    let drop = p.jaw * 26
    jaw = drop
    tip =
      switch p.tip {
      case .rest: CGPoint(x: 74, y: 110 + drop)
      case .ridge: CGPoint(x: 80, y: 80)
      case .nearRidge: CGPoint(x: 78, y: 86)
      case .betweenTeeth: CGPoint(x: 57, y: 99 + drop * 0.5)
      case .behindRidge: CGPoint(x: 92, y: 74)
      case .down: CGPoint(x: 72, y: 114 + drop)
      case .floating: CGPoint(x: 100, y: 96)
      }
    dorsum =
      switch p.body {
      case .rest: CGPoint(x: 134, y: 90 + drop * 0.5)
      case .backUp: CGPoint(x: 164, y: 68)
      case .middleUp: CGPoint(x: 126, y: 64)
      case .bunched: CGPoint(x: 140, y: 72)
      }
    upperLipBottom = 92
    lowerLipBack = 60
    switch p.lips {
    case .closed:
      lipFront = 34
      upperLipBottom = 94
      lowerLipTop = 94
    case .rounded:
      lipFront = 24
      lowerLipTop = 97 + drop * 0.3
    case .spread:
      lipFront = 38
      lowerLipTop = 95 + drop
    case .onTeeth:
      lipFront = 40
      lowerLipTop = 91
      lowerLipBack = 64
    case .relaxed, .open:
      lipFront = 34
      lowerLipTop = 96 + drop
    }
  }

  static func lerp(_ a: MouthGeometry, _ b: MouthGeometry, _ t: CGFloat) -> MouthGeometry {
    func l(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
    func p(_ x: CGPoint, _ y: CGPoint) -> CGPoint { CGPoint(x: l(x.x, y.x), y: l(x.y, y.y)) }
    var g = a
    g.tip = p(a.tip, b.tip)
    g.dorsum = p(a.dorsum, b.dorsum)
    g.jaw = l(a.jaw, b.jaw)
    g.lipFront = l(a.lipFront, b.lipFront)
    g.upperLipBottom = l(a.upperLipBottom, b.upperLipBottom)
    g.lowerLipTop = l(a.lowerLipTop, b.lowerLipTop)
    g.lowerLipBack = l(a.lowerLipBack, b.lowerLipBack)
    return g
  }
}

/// Draws the side view, moving from `rest` (progress 0) to the sound's placement (1).
struct MouthDiagram: View, Animatable {
  let placement: Placement
  var progress: Double

  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / 240, size.height / 200)
      context.translateBy(x: (size.width - 240 * scale) / 2, y: (size.height - 200 * scale) / 2)
      context.scaleBy(x: scale, y: scale)
      let g = MouthGeometry.lerp(
        MouthGeometry(.rest), MouthGeometry(placement), CGFloat(progress))
      draw(g, in: &context)
    }
    .aspectRatio(240 / 200, contentMode: .fit)
  }

  private func draw(_ g: MouthGeometry, in context: inout GraphicsContext) {
    let ink = GraphicsContext.Shading.color(Theme.ink)
    let faint = GraphicsContext.Shading.color(Theme.faint)
    let line = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    let fine = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
    let j = g.jaw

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
    context.stroke(nasal, with: faint, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [2, 4]))

    // Roof of the mouth: ridge behind the teeth, hard palate, soft palate.
    var palate = Path()
    palate.move(to: CGPoint(x: 70, y: 80))
    palate.addQuadCurve(to: CGPoint(x: 84, y: 72), control: CGPoint(x: 74, y: 70))
    palate.addCurve(
      to: CGPoint(x: 160, y: 60), control1: CGPoint(x: 104, y: 56), control2: CGPoint(x: 136, y: 52))
    palate.addCurve(
      to: CGPoint(x: 186, y: 90), control1: CGPoint(x: 176, y: 64), control2: CGPoint(x: 184, y: 76))
    context.stroke(palate, with: ink, style: line)

    // Back of the throat.
    var back = Path()
    back.move(to: CGPoint(x: 204, y: 52))
    back.addCurve(
      to: CGPoint(x: 206, y: 200), control1: CGPoint(x: 214, y: 100), control2: CGPoint(x: 206, y: 150))
    context.stroke(back, with: ink, style: line)

    // Tongue: filled mass, outlined along its top surface only.
    let t = g.tip
    let d = g.dorsum
    var surface = Path()
    surface.move(to: t)
    surface.addCurve(
      to: d, control1: CGPoint(x: t.x + 10, y: t.y - 10),
      control2: CGPoint(x: d.x - 34, y: d.y))
    surface.addCurve(
      to: CGPoint(x: 190, y: 140), control1: CGPoint(x: d.x + 26, y: d.y),
      control2: CGPoint(x: 192, y: 104))
    surface.addLine(to: CGPoint(x: 190, y: 200))
    var mass = surface
    // Floor of the mouth, just inside the jaw line.
    mass.addLine(to: CGPoint(x: 172, y: 200))
    mass.addCurve(
      to: CGPoint(x: 76, y: 126 + j), control1: CGPoint(x: 150, y: 168 + j * 0.5),
      control2: CGPoint(x: 96, y: 146 + j))
    mass.addQuadCurve(to: t, control: CGPoint(x: t.x - 6, y: (t.y + 126 + j) / 2))
    mass.closeSubpath()
    context.fill(mass, with: .color(Theme.accentWash))
    context.stroke(surface, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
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

    // Air and voice, faded in once the sound has formed.
    let shown = max(0, (progress - 0.6) / 0.4)
    guard shown > 0 else { return }
    var marks = context
    marks.opacity = shown
    let air = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4])
    switch placement.air {
    case .nose:
      for dy in [-5.0, 0, 5] {
        var stream = Path()
        stream.move(to: CGPoint(x: 26, y: 62 + dy * 0.5))
        stream.addLine(to: CGPoint(x: 6, y: 62 + dy * 1.6))
        marks.stroke(stream, with: .color(Theme.muted), style: air)
      }
    case .mouth, .burst:
      let y = (g.upperLipBottom + g.lowerLipTop) / 2
      let spread = placement.air == .burst ? 8.0 : 4.0
      for dy in [-spread, 0, spread] {
        var stream = Path()
        stream.move(to: CGPoint(x: g.lipFront - 5, y: y + dy * 0.3))
        stream.addLine(to: CGPoint(x: g.lipFront - 24, y: y + dy))
        marks.stroke(stream, with: .color(Theme.muted), style: air)
      }
    }
    if placement.voice {
      var buzz = Path()
      buzz.move(to: CGPoint(x: 196, y: 160))
      for i in 1...6 {
        buzz.addLine(to: CGPoint(x: i.isMultiple(of: 2) ? 196 : 202, y: 160 + Double(i) * 5))
      }
      marks.stroke(
        buzz, with: .color(Theme.accent),
        style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
    }
  }
}

/// The diagram with its plain-language legend and a replay control.
struct HowItsMadeView: View {
  let soundID: String
  @State private var progress = 0.0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var guide: SoundGuide { SoundGuides.guide(for: soundID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      MouthDiagram(placement: .forSound(soundID), progress: progress)
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
        .onTapGesture(perform: play)
        .accessibilityLabel("Side view of the mouth making this sound")
        .accessibilityHint("Double-tap to watch it again")
        .accessibilityAddTraits(.isButton)

      Text(guide.howTo)
        .font(.body)
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)

      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
        legendRow("Lips", guide.lips)
        legendRow("Tongue", guide.tongue)
        legendRow("Voice", guide.air)
      }
      .font(.subheadline)
    }
    .onAppear(perform: play)
  }

  private func legendRow(_ title: String, _ value: String) -> some View {
    GridRow {
      Text(title).foregroundStyle(Theme.muted)
      Text(value).foregroundStyle(Theme.ink)
    }
  }

  private func play() {
    if reduceMotion {
      progress = 1
      return
    }
    progress = 0
    withAnimation(.spring(duration: 0.9, bounce: 0.1).delay(0.25)) { progress = 1 }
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
