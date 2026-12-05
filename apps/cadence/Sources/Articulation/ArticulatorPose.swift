import CoreGraphics

/// One moment of the "How it's made" side view, as plain numbers so any pose can blend into
/// any other: the tongue as a fixed set of Bézier control points, the lips, the jaw, the
/// velum, and how strongly air and voice show. Units are the diagram's 240 × 200 design
/// space, face toward the left.
nonisolated struct ArticulatorPose: Equatable, Sendable {
  /// Tongue top surface: tip, two controls, dorsum (highest point of the body), two
  /// controls, root. Drawn as two cubic segments, then straight down the throat. Every pose
  /// has exactly this many points, so any two poses interpolate point by point.
  static let tonguePointCount = 7

  var tongue: [CGPoint]
  /// How far the jaw has dropped, design units.
  var jaw: CGFloat
  /// x of the lips' front edge (smaller is further forward, i.e. rounded).
  var lipFront: CGFloat
  var upperLipBottom: CGFloat
  var lowerLipTop: CGFloat
  /// x where the lower lip's inner edge sits (larger tucks it under the top teeth).
  var lowerLipBack: CGFloat
  /// 0 raised against the throat (nose closed) … 1 lowered (air can go through the nose).
  var velum: CGFloat
  /// How strongly each cue shows, 0…1: a steady stream out of the mouth, a quick puff, air
  /// out of the nose, and the voice buzz in the throat.
  var mouthAir: CGFloat
  var burst: CGFloat
  var nasalAir: CGFloat
  var voice: CGFloat

  var tip: CGPoint { tongue[0] }
  var dorsum: CGPoint { tongue[3] }

  /// The usual tongue surface through a tip and a dorsum point.
  static func tongue(tip t: CGPoint, dorsum d: CGPoint) -> [CGPoint] {
    [
      t, CGPoint(x: t.x + 10, y: t.y - 10), CGPoint(x: d.x - 34, y: d.y), d,
      CGPoint(x: d.x + 26, y: d.y), CGPoint(x: 192, y: 104), CGPoint(x: 190, y: 140),
    ]
  }

  /// Mouth at rest: jaw a little open, tongue low, velum down for breathing through the nose,
  /// no air or voice shown.
  static let rest: ArticulatorPose = {
    var pose = ArticulatorPose(.rest)
    pose.velum = 1
    pose.mouthAir = 0
    pose.burst = 0
    pose.nasalAir = 0
    pose.voice = 0
    return pose
  }()

  init(
    tongue: [CGPoint], jaw: CGFloat, lipFront: CGFloat, upperLipBottom: CGFloat,
    lowerLipTop: CGFloat, lowerLipBack: CGFloat, velum: CGFloat, mouthAir: CGFloat,
    burst: CGFloat, nasalAir: CGFloat, voice: CGFloat
  ) {
    self.tongue = tongue
    self.jaw = jaw
    self.lipFront = lipFront
    self.upperLipBottom = upperLipBottom
    self.lowerLipTop = lowerLipTop
    self.lowerLipBack = lowerLipBack
    self.velum = velum
    self.mouthAir = mouthAir
    self.burst = burst
    self.nasalAir = nasalAir
    self.voice = voice
  }

  /// A consonant's target pose from its placement.
  init(_ p: Placement) {
    let drop = p.jaw * 26
    let tip: CGPoint =
      switch p.tip {
      case .rest: CGPoint(x: 74, y: 110 + drop)
      case .ridge: CGPoint(x: 80, y: 80)
      case .nearRidge: CGPoint(x: 78, y: 86)
      case .betweenTeeth: CGPoint(x: 57, y: 99 + drop * 0.5)
      case .behindRidge: CGPoint(x: 92, y: 74)
      case .down: CGPoint(x: 72, y: 114 + drop)
      case .floating: CGPoint(x: 100, y: 96)
      }
    let dorsum: CGPoint =
      switch p.body {
      case .rest: CGPoint(x: 134, y: 90 + drop * 0.5)
      case .backUp: CGPoint(x: 164, y: 68)
      case .middleUp: CGPoint(x: 126, y: 64)
      case .bunched: CGPoint(x: 140, y: 72)
      }
    let lips = Self.lips(p.lips, drop: drop)
    let approximant = p.tip == .floating || p.body == .middleUp || p.body == .bunched
      || (p.lips == .rounded && p.body == .backUp) || (p.tip == .ridge && p.air == .mouth)
    self.init(
      tongue: Self.tongue(tip: tip, dorsum: dorsum), jaw: drop, lipFront: lips.front,
      upperLipBottom: lips.upper, lowerLipTop: lips.lower, lowerLipBack: lips.back,
      velum: p.air == .nose ? 1 : 0,
      // Approximants (L, R, W, Y) let air through smoothly: a lighter stream than a hiss.
      mouthAir: p.air == .mouth ? (approximant ? 0.55 : 1) : 0,
      burst: p.air == .burst ? 1 : 0, nasalAir: p.air == .nose ? 1 : 0,
      voice: p.voice ? 1 : 0)
  }

  private static func lips(_ lips: Placement.Lips, drop: CGFloat) -> (
    front: CGFloat, upper: CGFloat, lower: CGFloat, back: CGFloat
  ) {
    switch lips {
    case .closed: (34, 94, 94, 60)
    case .rounded: (24, 92, 97 + drop * 0.3, 60)
    case .spread: (38, 92, 95 + drop, 60)
    case .onTeeth: (40, 92, 91, 64)
    case .relaxed, .open: (34, 92, 96 + drop, 60)
    }
  }

  /// A vowel pose: tongue height and front/back as a dorsum point, jaw opening 0…1, and lips.
  static func vowel(dorsum: CGPoint, jaw: CGFloat, lips: Placement.Lips) -> ArticulatorPose {
    let drop = jaw * 26
    let shape = Self.lips(lips, drop: drop)
    // The tip rests behind the lower teeth and rides down with the jaw.
    let tip = CGPoint(x: 73, y: 112 + drop)
    return ArticulatorPose(
      tongue: tongue(tip: tip, dorsum: CGPoint(x: dorsum.x, y: dorsum.y + drop * 0.35)),
      jaw: drop, lipFront: shape.front, upperLipBottom: shape.upper, lowerLipTop: shape.lower,
      lowerLipBack: shape.back, velum: 0, mouthAir: 0, burst: 0, nasalAir: 0, voice: 1)
  }

  // MARK: Blending

  static func lerp(_ a: ArticulatorPose, _ b: ArticulatorPose, _ t: CGFloat) -> ArticulatorPose {
    ArticulatorPose(vector: zip(a.vector, b.vector).map { $0 + ($1 - $0) * Double(t) })
  }

  /// Every number in a fixed order, for springs and interpolation.
  var vector: [Double] {
    var v: [Double] = []
    v.reserveCapacity(Self.vectorCount)
    for point in tongue {
      v.append(Double(point.x))
      v.append(Double(point.y))
    }
    v += [jaw, lipFront, upperLipBottom, lowerLipTop, lowerLipBack, velum].map(Double.init)
    v += [mouthAir, burst, nasalAir, voice].map(Double.init)
    return v
  }

  static let vectorCount = tonguePointCount * 2 + 10

  init(vector v: [Double]) {
    precondition(v.count == Self.vectorCount, "pose vector has the wrong length")
    let n = Self.tonguePointCount * 2
    tongue = stride(from: 0, to: n, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
    jaw = v[n]
    lipFront = v[n + 1]
    upperLipBottom = v[n + 2]
    lowerLipTop = v[n + 3]
    lowerLipBack = v[n + 4]
    velum = v[n + 5]
    mouthAir = v[n + 6]
    burst = v[n + 7]
    nasalAir = v[n + 8]
    voice = v[n + 9]
  }

  /// Which part of the mouth each vector entry belongs to; parts move at slightly different
  /// speeds so the motion reads as physical rather than one rigid morph.
  enum Part: Sendable, CaseIterable { case jaw, lips, tongueTip, tongueBody, velum, signals }

  static let parts: [Part] = {
    var parts: [Part] = []
    for index in 0..<tonguePointCount {
      let part: Part = index < 2 ? .tongueTip : .tongueBody
      parts += [part, part]
    }
    parts += [.jaw, .lips, .lips, .lips, .lips, .velum]
    parts += [.signals, .signals, .signals, .signals]
    return parts
  }()
}

// MARK: - Phones

/// Poses for every ARPAbet phone the word library uses: the 24 consonants from their
/// placements and simple tongue-height, front/back and lip-rounding poses for the vowels.
nonisolated enum PhonePoses {
  static let vowels: [String] = [
    "AA", "AE", "AH", "AO", "AW", "AY", "EH", "ER", "EY", "IH", "IY", "OW", "OY", "UH", "UW",
  ]

  /// One pose, or two for a gliding vowel (diphthong). nil for an unknown phone.
  static func poses(for phone: String) -> [ArticulatorPose]? {
    let phone = phone.uppercased().filter(\.isLetter)
    if let sound = Sounds.sound(phone: phone) { return [ArticulatorPose(.forSound(sound.id))] }
    switch phone {
    case "IY": return [iy]
    case "IH": return [.vowel(dorsum: CGPoint(x: 122, y: 70), jaw: 0.25, lips: .relaxed)]
    case "EH": return [eh]
    case "AE": return [.vowel(dorsum: CGPoint(x: 128, y: 84), jaw: 0.7, lips: .spread)]
    case "AH": return [.vowel(dorsum: CGPoint(x: 140, y: 82), jaw: 0.5, lips: .relaxed)]
    case "AA": return [aa]
    case "AO": return [ao]
    case "UH": return [.vowel(dorsum: CGPoint(x: 154, y: 72), jaw: 0.3, lips: .rounded)]
    case "UW": return [uw]
    case "ER":
      var er = ArticulatorPose(.forSound("r"))
      er.mouthAir = 0
      return [er]
    case "EY": return [eh, iy]
    case "AY": return [aa, iy]
    case "AW": return [aa, uw]
    case "OW": return [.vowel(dorsum: CGPoint(x: 156, y: 76), jaw: 0.45, lips: .rounded), uw]
    case "OY": return [ao, iy]
    default: return nil
    }
  }

  private static let iy = ArticulatorPose.vowel(
    dorsum: CGPoint(x: 118, y: 66), jaw: 0.12, lips: .spread)
  private static let eh = ArticulatorPose.vowel(
    dorsum: CGPoint(x: 126, y: 76), jaw: 0.45, lips: .relaxed)
  private static let aa = ArticulatorPose.vowel(
    dorsum: CGPoint(x: 156, y: 88), jaw: 0.85, lips: .open)
  private static let ao = ArticulatorPose.vowel(
    dorsum: CGPoint(x: 162, y: 80), jaw: 0.65, lips: .rounded)
  private static let uw = ArticulatorPose.vowel(
    dorsum: CGPoint(x: 164, y: 66), jaw: 0.2, lips: .rounded)

  /// How a vowel is named for VoiceOver ("the long O sound").
  static func vowelName(_ phone: String) -> String {
    switch phone.uppercased() {
    case "AA": "the AH sound"
    case "AE": "the short A sound"
    case "AH": "the UH sound"
    case "AO": "the AW sound"
    case "AW": "the OW sound, as in cow"
    case "AY": "the long I sound"
    case "EH": "the short E sound"
    case "ER": "the ER sound"
    case "EY": "the long A sound"
    case "IH": "the short I sound"
    case "IY": "the long E sound"
    case "OW": "the long O sound"
    case "OY": "the OY sound"
    case "UH": "the short OO sound, as in book"
    case "UW": "the OO sound, as in moon"
    default: "a vowel sound"
    }
  }

  /// Plain words for a vowel's pose, for VoiceOver.
  static func vowelDescription(_ phone: String) -> String {
    switch phone.uppercased() {
    case "IY": "A big smile, teeth nearly together, tongue high at the front."
    case "IH": "Mouth a little open, tongue high and forward."
    case "EH": "Mouth half open, tongue in the middle."
    case "AE": "Mouth open wide, lips a little stretched, tongue low."
    case "AH": "Mouth half open and relaxed, tongue in the middle."
    case "AA": "Mouth open wide, tongue low and back."
    case "AO": "Mouth open, lips round, tongue low and back."
    case "UH": "Lips a little round, tongue back."
    case "UW": "Lips in a small circle, tongue high at the back."
    case "ER": "Tongue pulled back, lips a little round, voice on."
    case "EY": "Mouth half open, then glides into a smile."
    case "AY": "Mouth opens wide, then glides into a smile."
    case "AW": "Mouth opens wide, then lips close into a small circle."
    case "OW": "Lips round, then into a smaller circle."
    case "OY": "Lips round, then glide into a smile."
    default: "Voice on, mouth open."
    }
  }
}
