import Foundation

/// Moves the side view between poses with critically damped springs (calm, no overshoot).
/// A pure function of time, so a frame can be computed for any moment and tested.
///
/// A motion starts from a pose (and velocity, so a new motion picks up smoothly from one
/// still moving) and has targets switched on at given times. Each part of the mouth has its
/// own stiffness, and air and voice switch on a little after the shape forms.
nonisolated struct MouthMotion: Sendable {
  /// How quickly parts move. `omega` is the spring's natural frequency (1/s); a critically
  /// damped spring is ~98% of the way there after 5.8 / omega seconds.
  struct Tempo: Sendable, Equatable {
    var omega: [ArticulatorPose.Part: Double]
    /// Air and voice wait this long after the shape starts to form.
    var signalDelay: Double

    /// Into a sound from rest: about 0.6–0.8 s, the tongue tip arriving last.
    static let calm = Tempo(
      omega: [.jaw: 10, .lips: 9, .velum: 8.5, .tongueBody: 8.5, .tongueTip: 7.5, .signals: 7],
      signalDelay: 0.45)
    /// Watching a word sound by sound: each step settles in about half a second.
    static let step = Tempo(
      omega: [.jaw: 13, .lips: 12, .velum: 12, .tongueBody: 11.5, .tongueTip: 11, .signals: 12],
      signalDelay: 0.12)
    /// Along with spoken speech: fast, so the shape keeps up with the voice.
    static let speech = Tempo(
      omega: [.jaw: 30, .lips: 30, .velum: 28, .tongueBody: 27, .tongueTip: 27, .signals: 32],
      signalDelay: 0)
  }

  struct Segment: Sendable, Equatable {
    /// Seconds after the motion begins.
    var start: Double
    var target: ArticulatorPose
    var tempo: Tempo
    /// Which step of a word this segment shows, if any.
    var step: Int?
  }

  let segments: [Segment]
  /// Per vector entry: switch times, targets, stiffness, and the state at each switch.
  private let channels: [Channel]

  private struct Channel: Sendable {
    var times: [Double]
    var targets: [Double]
    var omegas: [Double]
    var positions: [Double]  // state at each switch time
    var velocities: [Double]
  }

  init(from start: ArticulatorPose, velocity: [Double]? = nil, segments: [Segment]) {
    self.segments = segments
    let x0 = start.vector
    let v0 = velocity ?? Array(repeating: 0, count: x0.count)
    let targetVectors = segments.map(\.target.vector)
    channels = x0.indices.map { index in
      let part = ArticulatorPose.parts[index]
      // Switch times for this entry; a later segment that switches earlier wins.
      var events: [(time: Double, target: Double, omega: Double)] = segments.indices.map { s in
        let segment = segments[s]
        let delay = part == .signals ? segment.tempo.signalDelay : 0
        return (segment.start + delay, targetVectors[s][index], segment.tempo.omega[part] ?? 10)
      }
      var kept: [(time: Double, target: Double, omega: Double)] = []
      for (i, event) in events.enumerated()
      where !events[(i + 1)...].contains(where: { $0.time <= event.time }) {
        kept.append(event)
      }
      events = kept
      var channel = Channel(times: [], targets: [], omegas: [], positions: [], velocities: [])
      var x = x0[index]
      var v = v0[index]
      var time = 0.0
      var target = x0[index]
      var omega = 10.0
      for event in events {
        (x, v) = Self.spring(x: x, v: v, target: target, omega: omega, dt: max(0, event.time - time))
        time = event.time
        target = event.target
        omega = event.omega
        channel.times.append(time)
        channel.targets.append(target)
        channel.omegas.append(omega)
        channel.positions.append(x)
        channel.velocities.append(v)
      }
      return channel
    }
    initial = x0
    initialVelocity = v0
  }

  private let initial: [Double]
  private let initialVelocity: [Double]

  /// A motion that just holds a pose.
  static func still(_ pose: ArticulatorPose) -> MouthMotion {
    MouthMotion(from: pose, segments: [])
  }

  /// From rest into a sound's pose.
  static func entrance(to target: ArticulatorPose, from start: ArticulatorPose = .rest)
    -> MouthMotion
  {
    MouthMotion(from: start, segments: [Segment(start: 0.2, target: target, tempo: .calm)])
  }

  /// When the last target switches on.
  var lastSwitch: Double { segments.map(\.start).max() ?? 0 }
  /// When the motion has visibly settled.
  var settleTime: Double { segments.isEmpty ? 0 : lastSwitch + 0.9 }

  func pose(at t: Double) -> ArticulatorPose {
    ArticulatorPose(vector: state(at: t).map(\.x))
  }

  func velocity(at t: Double) -> [Double] { state(at: t).map(\.v) }

  /// The word step shown at `t` (the latest segment started), if any.
  func step(at t: Double) -> Int? {
    segments.last(where: { $0.start <= t })?.step ?? segments.first?.step
  }

  private func state(at t: Double) -> [(x: Double, v: Double)] {
    channels.indices.map { index in
      let channel = channels[index]
      guard let i = channel.times.lastIndex(where: { $0 <= t }) else {
        // Before the first switch: easing off any velocity it started with.
        return Self.spring(
          x: initial[index], v: initialVelocity[index], target: initial[index], omega: 10, dt: t)
      }
      return Self.spring(
        x: channel.positions[i], v: channel.velocities[i], target: channel.targets[i],
        omega: channel.omegas[i], dt: t - channel.times[i])
    }
  }

  /// Closed-form critically damped spring step.
  static func spring(x: Double, v: Double, target: Double, omega: Double, dt: Double) -> (
    x: Double, v: Double
  ) {
    guard dt > 0 else { return (x, v) }
    let c1 = x - target
    let c2 = v + omega * c1
    let decay = exp(-omega * dt)
    return (target + (c1 + c2 * dt) * decay, (c2 - omega * (c1 + c2 * dt)) * decay)
  }
}

// MARK: - Words

/// One sound of a word, as the mouth makes it.
nonisolated struct PhoneStep: Equatable, Sendable {
  let phone: String
  /// One pose, or two for a gliding vowel.
  let poses: [ArticulatorPose]
  let isTarget: Bool

  var isVowel: Bool { PhonePoses.vowels.contains(phone) }
  var isStop: Bool { ["P", "B", "T", "D", "K", "G", "CH", "JH"].contains(phone) }
}

/// The steps of a practice word and the motions that play them.
nonisolated struct WordArticulation: Equatable, Sendable {
  let word: PracticeWord
  let steps: [PhoneStep]
  /// Letters per step, for the word strip; nil when the spelling couldn't be lined up.
  let letters: [LetterSegment]?

  init(word: PracticeWord) {
    self.word = word
    steps = word.phones.enumerated().map { index, phone in
      PhoneStep(
        phone: phone, poses: PhonePoses.poses(for: phone) ?? [.rest],
        isTarget: index == word.targetIndex)
    }
    letters = PhoneSpelling.segments(for: word)
  }

  var targetIndex: Int { word.targetIndex }
  var targetPose: ArticulatorPose { steps[targetIndex].poses[0] }

  enum Pace: Sendable { case slow, speech }

  /// Seconds each step is shown. Slow: long enough to watch each shape form, lingering on
  /// the target sound. Speech: approximate phone lengths for the "Hear it" voice (rate 0.42,
  /// a little slower than normal speech). No forced alignment.
  func duration(of step: PhoneStep, pace: Pace) -> Double {
    switch pace {
    case .slow:
      if step.isTarget { return 1.6 }
      if step.poses.count > 1 { return 0.85 }
      return step.isVowel ? 0.65 : 0.6
    case .speech:
      let base: Double =
        step.poses.count > 1 ? 0.24 : step.isVowel ? 0.16 : step.isStop ? 0.08 : 0.1
      return base * 1.25
    }
  }

  /// Plays the word from `start` (picking up `velocity`), then settles back on the target.
  func motion(
    pace: Pace, from start: ArticulatorPose, velocity: [Double]? = nil, lead: Double? = nil
  ) -> MouthMotion {
    let tempo: MouthMotion.Tempo = pace == .slow ? .step : .speech
    var time = lead ?? (pace == .slow ? 0.35 : 0)
    var segments: [MouthMotion.Segment] = []
    if pace == .slow {
      // Start each slow run from a neutral mouth so the first sound's shape is visible.
      segments.append(.init(start: 0, target: .rest, tempo: .step, step: nil))
    }
    for (index, step) in steps.enumerated() {
      let length = duration(of: step, pace: pace)
      let share = length / Double(step.poses.count)
      for (k, pose) in step.poses.enumerated() {
        segments.append(.init(start: time + share * Double(k), target: pose, tempo: tempo, step: index))
      }
      time += length
    }
    // Back to the sound being practiced, shown as it was before the word played.
    segments.append(
      .init(start: time + (pace == .slow ? 0.5 : 0.3), target: targetPose, tempo: .step,
        step: targetIndex))
    return MouthMotion(from: start, velocity: velocity, segments: segments)
  }

  /// When each step starts in `motion(pace:)`, in seconds from the start of the motion.
  func stepStarts(pace: Pace) -> [Double] {
    var time = pace == .slow ? 0.35 : 0
    return steps.map { step in
      defer { time += duration(of: step, pace: pace) }
      return time
    }
  }

  /// When the word itself has finished (before settling back on the target).
  func playLength(pace: Pace) -> Double {
    let lead = pace == .slow ? 0.35 : 0
    return lead + steps.reduce(0) { $0 + duration(of: $1, pace: pace) }
      + (pace == .slow ? 0.5 : 0.3)
  }

  /// VoiceOver words for one step.
  func description(ofStep index: Int) -> String {
    let step = steps[index]
    if let sound = Sounds.sound(phone: step.phone) {
      return "\(sound.name): \(SoundGuides.guide(for: sound.id).howTo)"
    }
    let name = PhonePoses.vowelName(step.phone)
    return name.prefix(1).uppercased() + name.dropFirst() + ": " + PhonePoses.vowelDescription(step.phone)
  }
}

/// A run of letters in the word: the spelling of one or more steps, or silent letters.
nonisolated struct LetterSegment: Equatable, Sendable {
  /// Steps this spelling belongs to (two for "x" = K S); empty for silent letters.
  let steps: [Int]
  /// Character offsets in the word's text.
  let range: Range<Int>

  var isSilent: Bool { steps.isEmpty }
}

/// Lines up a word's letters with its phones, using common English spellings. The target's
/// letters always match `Spelling.targetLetters` when that is known.
nonisolated enum PhoneSpelling {
  static let vowelSpellings: [String: [String]] = [
    "AA": ["augh", "al", "au", "aw", "ah", "a", "o", "ea"],
    "AE": ["ai", "au", "a"],
    "AH": ["ou", "oo", "io", "a", "e", "i", "o", "u", "y"],
    "AO": ["ough", "augh", "aw", "au", "al", "oa", "ou", "oo", "o", "a"],
    "AW": ["ough", "ou", "ow"],
    "AY": ["eye", "igh", "uy", "ye", "ie", "ai", "ei", "i", "y"],
    "EH": ["ea", "ai", "ie", "ue", "e", "a"],
    "ER": ["ear", "our", "er", "ir", "ur", "or", "ar", "yr", "re", "r"],
    "EY": ["eigh", "ai", "ay", "ey", "ei", "ea", "a", "e"],
    "IH": ["ui", "ee", "i", "y", "e", "u", "a"],
    "IY": ["ee", "ea", "ie", "ei", "ey", "eo", "ae", "e", "y", "i"],
    "OW": ["ough", "eau", "oa", "ow", "oe", "ou", "ew", "o"],
    "OY": ["oy", "oi"],
    "UH": ["oo", "ou", "u", "o"],
    "UW": ["ough", "oo", "ew", "ue", "ui", "ou", "oe", "wo", "u", "o"],
  ]

  static func options(for phone: String) -> [String] {
    (Spelling.spellings[phone] ?? []) + (extraConsonants[phone] ?? []) + (vowelSpellings[phone] ?? [])
  }

  /// Spellings the feedback respeller doesn't need but lining up does.
  private static let extraConsonants: [String: [String]] = [
    "K": ["cc", "qu"], "W": ["u", "o"], "Y": ["i", "j"], "S": ["st"], "Z": ["ss"],
    "T": ["ed", "th"], "D": ["ed"], "F": ["v"], "N": ["gn"], "M": ["mn"], "CH": ["c"],
    "HH": ["j"], "L": ["le"], "JH": ["d"], "ZH": ["ss", "j"], "SH": ["ss", "sc", "c"],
  ]

  static func segments(for word: PracticeWord) -> [LetterSegment]? {
    let target = Spelling.targetLetters(in: word)
    return segments(
      text: word.text, phones: word.phones,
      fixed: target.map { (word.targetIndex, $0) })
      ?? segments(text: word.text, phones: word.phones, fixed: nil)
  }

  /// Fewest silent letters wins. `fixed` pins one phone to a letter range.
  static func segments(text: String, phones: [String], fixed: (index: Int, range: Range<Int>)?)
    -> [LetterSegment]?
  {
    let letters = Array(text.lowercased())
    let n = letters.count
    let m = phones.count
    guard m > 0 else { return nil }
    // best[i][j]: fewest silent letters to spell phones[..<j] with letters[..<i].
    struct Move { let from: (Int, Int); let steps: [Int]; let length: Int }
    let unreachable = Int.max / 4
    var best = Array(repeating: Array(repeating: unreachable, count: m + 1), count: n + 1)
    var back = Array(repeating: Array(repeating: Move?.none, count: m + 1), count: n + 1)
    best[0][0] = 0

    func matches(_ option: String, at i: Int) -> Bool {
      let chars = Array(option)
      return i + chars.count <= n && Array(letters[i..<(i + chars.count)]) == chars
    }
    func allowed(phone j: Int, range: Range<Int>) -> Bool {
      guard let fixed else { return true }
      if j == fixed.index { return range == fixed.range }
      return !range.overlaps(fixed.range)
    }
    func relax(_ i: Int, _ j: Int, to ni: Int, _ nj: Int, cost: Int, move: Move) {
      let total = best[i][j] + cost
      if total < best[ni][nj] {
        best[ni][nj] = total
        back[ni][nj] = move
      }
    }

    for i in 0...n {
      for j in 0...m where best[i][j] < unreachable {
        if i < n {
          // A silent letter (or a hyphen); never inside the target's letters.
          if fixed.map({ !$0.range.contains(i) }) ?? true {
            relax(i, j, to: i + 1, j, cost: 1, move: Move(from: (i, j), steps: [], length: 1))
          }
        }
        guard j < m else { continue }
        for option in options(for: phones[j]) where matches(option, at: i) {
          let range = i..<(i + option.count)
          if allowed(phone: j, range: range) {
            relax(i, j, to: range.upperBound, j + 1, cost: 0,
              move: Move(from: (i, j), steps: [j], length: option.count))
          }
        }
        // "x" spells K S or G Z.
        if j + 1 < m, i < n, letters[i] == "x",
          ["K S", "G Z"].contains("\(phones[j]) \(phones[j + 1])"),
          fixed.map({ $0.index != j && $0.index != j + 1 }) ?? true
        {
          relax(i, j, to: i + 1, j + 2, cost: 0, move: Move(from: (i, j), steps: [j, j + 1], length: 1))
        }
        // A weak vowel can be heard without its own letter ("apple" → a-pp-le).
        if ["AH", "ER", "IH"].contains(phones[j]), fixed?.index != j {
          relax(i, j, to: i, j + 1, cost: 2, move: Move(from: (i, j), steps: [j], length: 0))
        }
      }
    }
    guard best[n][m] < unreachable else { return nil }

    var segments: [LetterSegment] = []
    var cursor = (n, m)
    while cursor != (0, 0) {
      guard let move = back[cursor.0][cursor.1] else { return nil }
      let start = move.from.0
      segments.append(LetterSegment(steps: move.steps, range: start..<(start + move.length)))
      cursor = move.from
    }
    segments.reverse()
    // Merge neighbouring silent letters into one run.
    var merged: [LetterSegment] = []
    for segment in segments {
      if segment.isSilent, let last = merged.last, last.isSilent {
        merged[merged.count - 1] = LetterSegment(steps: [], range: last.range.lowerBound..<segment.range.upperBound)
      } else {
        merged.append(segment)
      }
    }
    return merged
  }
}
