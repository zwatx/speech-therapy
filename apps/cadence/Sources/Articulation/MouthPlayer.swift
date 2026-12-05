import Foundation

/// What the "How it's made" diagram is showing and how it moves. Time comes in from the
/// caller (a `TimelineView` date), so every behaviour here is testable without a screen.
///
/// - Appearing or a tap: the mouth moves from rest into the sound and holds it.
/// - Watch: it walks through the practice word sound by sound, lingering on the target.
/// - Hear it: it moves along with the spoken word, at speaking speed.
/// - A tapped letter: it shows that sound and holds it.
/// With Reduce Motion nothing moves or loops: the pose changes in place, and the word is
/// explored one sound at a time with a stepper.
@Observable
final class MouthPlayer {
  enum Activity: Equatable {
    case entering
    case watching
    case speaking
    /// Holding one step of the word (tapped or stepped to), or the sound itself.
    case showing
  }

  let soundID: String
  let word: WordArticulation?
  private(set) var reduceMotion: Bool
  private(set) var activity: Activity
  private(set) var motion: MouthMotion
  private(set) var startedAt: Date
  /// The step held by a tap or the stepper; nil follows the motion.
  private(set) var pinnedStep: Int?
  /// Start of the running clock for the air and voice cycle; never reset, so the cycle
  /// doesn't jump when a new motion starts.
  let clockStart: Date

  init(soundID: String, word: PracticeWord?, reduceMotion: Bool, now: Date = .now) {
    self.soundID = soundID
    self.word = word.map(WordArticulation.init)
    self.reduceMotion = reduceMotion
    let target = self.word?.targetPose ?? ArticulatorPose(.forSound(soundID))
    motion = reduceMotion ? .still(target) : .entrance(to: target)
    activity = reduceMotion ? .showing : .entering
    pinnedStep = reduceMotion ? self.word?.targetIndex : nil
    startedAt = now
    clockStart = now
  }

  var target: ArticulatorPose { word?.targetPose ?? ArticulatorPose(.forSound(soundID)) }

  // MARK: Reading

  func pose(at date: Date) -> ArticulatorPose {
    motion.pose(at: date.timeIntervalSince(startedAt))
  }

  /// How long the air and voice keep cycling once the mouth has settled. Then the drawing
  /// rests (no redraws, nothing moving beside the record button) until the next tap.
  static let loopLength = 8.0

  /// When the drawing stops moving.
  var restsAt: Date {
    let pace: WordArticulation.Pace = activity == .speaking ? .speech : .slow
    let busy = max(
      motion.settleTime,
      activity == .watching || activity == .speaking ? word?.playLength(pace: pace) ?? 0 : 0)
    return startedAt + busy + Self.loopLength
  }

  /// True while frames need drawing.
  func isAnimating(at date: Date) -> Bool { !reduceMotion && date < restsAt }

  /// Seconds for the air and voice cycle, or nil when it shouldn't move. After the loop
  /// ends it holds a frame where a stop's puff is fully out.
  func cycle(at date: Date) -> Double? {
    if reduceMotion { return nil }
    let now = date.timeIntervalSince(clockStart)
    let end = restsAt.timeIntervalSince(clockStart)
    guard now > end else { return now }
    return end - end.truncatingRemainder(dividingBy: 1.8) + 0.25
  }

  /// Moments the word strip, the Watch control or VoiceOver's description can change.
  var changeDates: [Date] {
    var dates = motion.segments.map { startedAt + $0.start }
    if let word {
      dates.append(startedAt + word.playLength(pace: activity == .speaking ? .speech : .slow))
    }
    dates.append(restsAt)
    return dates.sorted()
  }

  /// The word step to highlight: the one being shown, or the target when holding the sound.
  func step(at date: Date) -> Int? {
    guard let word else { return nil }
    if let pinnedStep { return pinnedStep }
    switch activity {
    case .watching, .speaking:
      return motion.step(at: date.timeIntervalSince(startedAt))
    case .entering, .showing:
      return word.targetIndex
    }
  }

  /// True while the word is being walked through (the Watch control shows Stop).
  func isPlayingWord(at date: Date) -> Bool {
    guard let word, activity == .watching || activity == .speaking else { return false }
    let pace: WordArticulation.Pace = activity == .watching ? .slow : .speech
    return date.timeIntervalSince(startedAt) < word.playLength(pace: pace)
  }

  /// Plain words for what the diagram shows, for VoiceOver.
  func description(at date: Date) -> String {
    if let word, let step = step(at: date), step != word.targetIndex {
      return word.description(ofStep: step)
    }
    let sound = Sounds.sound(id: soundID)
    return "\(sound?.name ?? "This sound"): \(SoundGuides.guide(for: soundID).howTo)"
  }

  // MARK: Actions

  /// Into the sound from rest again (Reduce Motion: shows the sound).
  func replay(now: Date = .now) {
    pinnedStep = reduceMotion ? word?.targetIndex : nil
    if reduceMotion {
      start(.still(target), .showing, now)
    } else {
      start(.entrance(to: target, from: pose(at: now)), .entering, now)
    }
  }

  /// Walks through the word slowly. Not offered with Reduce Motion.
  func watch(now: Date = .now) {
    guard let word, !reduceMotion else { return }
    pinnedStep = nil
    start(word.motion(pace: .slow, from: pose(at: now), velocity: velocity(at: now)), .watching, now)
  }

  /// Moves along with the "Hear it" voice, which has just started. Still with Reduce Motion.
  func followSpeech(now: Date = .now) {
    guard let word, !reduceMotion else { return }
    pinnedStep = nil
    start(word.motion(pace: .speech, from: pose(at: now), velocity: velocity(at: now)), .speaking, now)
  }

  /// Stops a word walk-through and returns to the sound.
  func stop(now: Date = .now) {
    pinnedStep = nil
    if reduceMotion {
      replay(now: now)
      return
    }
    start(
      MouthMotion(
        from: pose(at: now), velocity: velocity(at: now),
        segments: [.init(start: 0, target: target, tempo: .step, step: word?.targetIndex)]),
      .showing, now)
  }

  /// Shows one sound of the word and holds it.
  func show(step index: Int, now: Date = .now) {
    guard let word, word.steps.indices.contains(index) else { return }
    pinnedStep = index
    let poses = word.steps[index].poses
    if reduceMotion {
      start(.still(poses[0]), .showing, now)
      return
    }
    // A gliding vowel plays its glide, then holds the end.
    let segments = poses.enumerated().map { k, pose in
      MouthMotion.Segment(start: Double(k) * 0.45, target: pose, tempo: .step, step: index)
    }
    start(MouthMotion(from: pose(at: now), velocity: velocity(at: now), segments: segments), .showing, now)
  }

  /// The stepper: the next or previous sound of the word.
  func step(by offset: Int, now: Date = .now) {
    guard let word else { return }
    let current = step(at: now) ?? word.targetIndex
    let next = min(max(current + offset, 0), word.steps.count - 1)
    show(step: next, now: now)
  }

  func canStep(by offset: Int, now: Date = .now) -> Bool {
    guard let word else { return false }
    let next = (step(at: now) ?? word.targetIndex) + offset
    return word.steps.indices.contains(next)
  }

  /// Reduce Motion switched while showing: settle on the current sound without moving.
  func setReduceMotion(_ on: Bool, now: Date = .now) {
    guard on != reduceMotion else { return }
    reduceMotion = on
    if on {
      let shown = step(at: now)
      pinnedStep = shown ?? word?.targetIndex
      let pose = shown.flatMap { word?.steps[$0].poses.first } ?? target
      start(.still(pose), .showing, now)
    }
  }

  private func velocity(at date: Date) -> [Double] {
    motion.velocity(at: date.timeIntervalSince(startedAt))
  }

  private func start(_ motion: MouthMotion, _ activity: Activity, _ now: Date) {
    self.motion = motion
    self.activity = activity
    startedAt = now
  }
}
