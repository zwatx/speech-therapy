import Foundation
import Testing

@testable import Cadence

@Suite("Word library")
struct LibraryTests {
  @Test func portedLibraryIsComplete() {
    #expect(PracticeVocabulary.words.count == 892)
    #expect(WordLibrary.entries.count == 2398)
    #expect(Sounds.all.count == 24)
    #expect(Set(WordLibrary.entries.map(\.soundID)) == Set(Sounds.all.map(\.id)))
    #expect(PracticeVocabulary.license.contains("Carnegie Mellon University"))
  }

  @Test func targetIndexMatchesThePosition() {
    for word in WordLibrary.entries {
      #expect(word.targetPhone == word.sound?.phone)
      switch word.position {
      case .beginning: #expect(word.targetIndex == 0)
      case .end: #expect(word.targetIndex == word.phones.count - 1)
      case .middle: #expect(word.targetIndex > 0 && word.targetIndex < word.phones.count - 1)
      }
    }
  }

  @Test func middleUsesFirstInteriorOccurrence() {
    let zigzag = WordLibrary.word("zigzag", soundID: "z")
    #expect(zigzag?.position == .beginning)
    let middle = WordLibrary.words(for: "z", position: .middle).first { $0.text == "zigzag" }
    #expect(middle?.targetIndex == 3)
  }

  @Test(arguments: Sounds.all.map(\.id))
  func sessionWordsAreUniqueAndOnSound(soundID: String) {
    var generator = SeededGenerator(seed: 42)
    let words = WordLibrary.sessionWords(for: soundID, count: 20, using: &generator)
    #expect(!words.isEmpty)
    #expect(words.allSatisfy { $0.soundID == soundID })
    #expect(Set(words.map(\.text)).count == words.count)
  }

  @Test func sessionWordsAreReproducible() {
    var a = SeededGenerator(seed: 7)
    var b = SeededGenerator(seed: 7)
    #expect(
      WordLibrary.sessionWords(for: "r", count: 10, using: &a)
        == WordLibrary.sessionWords(for: "r", count: 10, using: &b))
  }

  @Test(arguments: [
    ("rabbit", "r", 0..<1), ("chair", "ch", 0..<2), ("fish", "sh", 2..<4),
    ("juice", "s", 3..<4), ("thumb", "th", 0..<2), ("key", "k", 0..<1), ("write", "r", 0..<2),
  ])
  func highlightsTheTargetLetters(text: String, soundID: String, expected: Range<Int>) throws {
    let word = try #require(WordLibrary.entries.first { $0.text == text && $0.soundID == soundID })
    #expect(Spelling.targetLetters(in: word) == expected)
  }

  @Test func heardSpellings() throws {
    let sun = try #require(WordLibrary.word("sun", soundID: "s"))
    #expect(Spelling.heardSpelling(of: sun, heardPhone: "TH") == "thun")
    let key = try #require(WordLibrary.word("key", soundID: "k"))
    #expect(Spelling.heardSpelling(of: key, heardPhone: "T") == "tey")
    #expect(Spelling.heardSpelling(of: key, heardPhone: "AA") == nil)
  }

  @Test func everySoundHasCuesAndDiagram() {
    for sound in Sounds.all {
      let guide = SoundGuides.guide(for: sound.id)
      #expect(guide.soundID == sound.id)
      #expect(!guide.howTo.isEmpty && !guide.lips.isEmpty && !guide.tongue.isEmpty)
      if sound.id != "h" { #expect(Placement.forSound(sound.id) != .rest) }
    }
  }
}

@Suite("Lips and jaw")
struct LipCheckTests {
  func frames(_ shapes: [BlendShape: Float], from: Double, to: Double, tracked: Bool = true)
    -> [MouthFrame]
  {
    stride(from: from, through: to, by: 1.0 / 60).map {
      MouthFrame(timestamp: 100 + $0, tracked: tracked, shapes: shapes)
    }
  }

  @Test func soundsTheLipsCantShowHaveNoResult() {
    let track = MouthTrack(frames: frames([:], from: 0, to: 1), audioStart: 100)
    for id in ["k", "g", "t", "d", "n", "l", "y", "h", "ng"] {
      #expect(
        LipCheck.evaluate(soundID: id, track: track, start: 0.1, end: 0.3, calibration: .uncalibrated)
          == nil)
    }
  }

  @Test func closureForP() {
    let open = MouthTrack(frames: frames([.jawOpen: 0.3], from: 0, to: 1), audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "p", track: open, start: 0.2, end: 0.3, calibration: .uncalibrated)
        == .moveToward("Press your lips all the way together."))
    let closed = MouthTrack(frames: frames([.mouthClose: 0.4], from: 0, to: 1), audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "p", track: closed, start: 0.2, end: 0.3, calibration: .uncalibrated)
        == .inZone(look: "Lips together"))
  }

  @Test func onlyFramesInsideTheTargetWindowCount() {
    // Rounded only before the target; flat during it.
    let track = MouthTrack(
      frames: frames([.mouthPucker: 0.6], from: 0, to: 0.19) + frames([:], from: 0.2, to: 0.5),
      audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "w", track: track, start: 0.3, end: 0.45, calibration: .uncalibrated)
        == .moveToward("Round your lips more, like a small circle."))
  }

  @Test func missingTimingOrLostTrackingIsCouldNotSee() {
    let lost = MouthTrack(frames: frames([.mouthPucker: 0.6], from: 0, to: 1, tracked: false), audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "sh", track: lost, start: 0.1, end: 0.3, calibration: .uncalibrated)
        == .couldNotSee)
    let ok = MouthTrack(frames: frames([.mouthPucker: 0.6], from: 0, to: 1), audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "sh", track: ok, start: nil, end: nil, calibration: .uncalibrated)
        == .couldNotSee)
    let unaligned = MouthTrack(frames: ok.frames, audioStart: nil)
    #expect(
      LipCheck.evaluate(soundID: "sh", track: unaligned, start: 0.1, end: 0.3, calibration: .uncalibrated)
        == .couldNotSee)
  }

  @Test func thLooksForTheTongue() {
    let track = MouthTrack(frames: frames([.tongueOut: 0.3], from: 0, to: 1), audioStart: 100)
    #expect(
      LipCheck.evaluate(soundID: "th", track: track, start: 0.1, end: 0.3, calibration: .uncalibrated)
        == .inZone(look: "Tongue peeks out"))
  }

  @Test func calibrationUsesTheChildsRange() throws {
    var poses: [CalibrationPose: [MouthFrame]] = [:]
    poses[.rest] = frames([.mouthPucker: 0.1], from: 0, to: 1)
    poses[.round] = frames([.mouthPucker: 0.3], from: 0, to: 1)
    poses[.open] = frames([.jawOpen: 0.02], from: 0, to: 1)  // not really done: ignored
    var previous = MouthCalibration.uncalibrated
    previous.ranges[.jawOpen] = .init(rest: 0.13, max: 0.72)
    #expect(MouthCalibration.from(poses: [.rest: poses[.rest]!], previous: previous) == nil)
    let calibration = try #require(MouthCalibration.from(poses: poses, previous: previous))
    let rounding = try #require(calibration.ranges[.rounding])
    #expect(abs(rounding.rest - 0.1) < 1e-6 && abs(rounding.max - 0.3) < 1e-6)
    #expect(calibration.ranges[.jawOpen] == previous.ranges[.jawOpen])
    let frame = MouthFrame(timestamp: 0, tracked: true, shapes: [.mouthPucker: 0.2])
    #expect(abs(calibration.normalized(.rounding, frame) - 0.5) < 1e-6)
    #expect(MouthCalibration.from(poses: [:]) == nil)
  }
}

@Suite("Respelling safety")
struct RespellingSafetyTests {
  /// Every vocabulary entry × every consonant substitution and the omission.
  @Test func noRespellingIsEverBlocked() {
    let heard: [String?] = Sounds.all.map(\.phone) + [nil]
    var checked = 0
    var caught = 0
    for word in WordLibrary.entries {
      for phone in heard where phone != word.targetPhone {
        if let raw = Spelling.rawRespelling(of: word, heardPhone: phone),
          SpellingSafety.isBlocked(raw)
        {
          caught += 1
        }
        if let shown = Spelling.heardSpelling(of: word, heardPhone: phone) {
          #expect(!SpellingSafety.isBlocked(shown), "\(word.text) + \(phone ?? "omission") → \(shown)")
          checked += 1
        }
      }
    }
    #expect(checked > 10_000)
    #expect(caught > 0)  // the filter is doing real work
  }

  @Test(arguments: [
    ("sit", "s", "SH" as String?), ("hit", "h", "SH"), ("duck", "d", "F"),
    ("clock", "l", nil), ("pass", "p", nil), ("rhino", "r", "W"),
  ])
  func knownRudeRespellingsFallBack(text: String, soundID: String, heard: String?) throws {
    let word = try #require(WordLibrary.entries.first { $0.text == text && $0.soundID == soundID })
    #expect(Spelling.rawRespelling(of: word, heardPhone: heard) != nil)
    #expect(Spelling.heardSpelling(of: word, heardPhone: heard) == nil)
  }

  @Test func namedSubstituteWithoutRespellingIsNotNamed() throws {
    let sit = try #require(WordLibrary.entries.first { $0.text == "sit" && $0.soundID == "s" })
    let feedback = TryOutcome.Feedback(
      verdict: .substitution, heardPhone: "SH", pattern: "palatalization", confidence: 0.8,
      start: 0, end: 0.1, modelVersion: "m")
    let copy = FeedbackCopy(outcome: .tryAgain(feedback), word: sit)
    #expect(copy.headline == "Let’s try the S again.")
    #expect(!copy.spoken.contains("SH"))
  }

  /// How-sheet rows read as one line after the part name.
  @Test func howRowsReadOnFromThePartName() {
    #expect(HowItsMadeView.continuation(of: "Open a little", after: "Lips") == "open a little")
    #expect(HowItsMadeView.continuation(of: "Voice off, soft air", after: "Voice") == "off, soft air")
    #expect(HowItsMadeView.continuation(of: "Hum through your nose", after: "Voice") == "hum through your nose")
    #expect(HowItsMadeView.continuation(of: "TH sound", after: "Tongue") == "TH sound")
    #expect(HowItsMadeView.continuation(of: "", after: "Lips") == "")
  }

  @Test func selfSubstitutionIsNotNamed() throws {
    let rabbit = try #require(WordLibrary.word("rabbit", soundID: "r"))
    let feedback = TryOutcome.Feedback(
      verdict: .substitution, heardPhone: "R", pattern: "gliding", confidence: 0.8, start: 0,
      end: 0.1, modelVersion: "m")
    #expect(FeedbackCopy(outcome: .tryAgain(feedback), word: rabbit).headline
      == "Let’s try the R again.")
  }
}

@Suite("Age-aware words")
struct AgeWordsTests {
  @Test(arguments: Sounds.all.map(\.id))
  func youngChildrenStartWithPictureWords(soundID: String) {
    var generator = SeededGenerator(seed: 5)
    let words = WordLibrary.sessionWords(for: soundID, count: 20, age: 6, using: &generator)
    let starters = Sounds.starters[soundID] ?? []
    let available = starters.filter { WordLibrary.word($0, soundID: soundID) != nil }
    #expect(Array(words.prefix(available.count).map(\.text)) == available)
  }

  @Test func youngChildrenGetShortWords() {
    var generator = SeededGenerator(seed: 9)
    let words = WordLibrary.sessionWords(for: "r", count: 20, age: 6, using: &generator)
    let rest = words.dropFirst(Sounds.starters["r"]!.count)
    #expect(rest.allSatisfy { $0.phones.count <= 5 })
    #expect(!words.contains { $0.text == "reason" })
  }
}
