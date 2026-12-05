import Foundation
import Testing

@testable import Cadence

@Suite("Mouth poses")
struct MouthPoseTests {
  /// Every pose the app can show: the 24 sounds, every vowel (both ends of a glide), rest.
  static let allPoses: [(name: String, pose: ArticulatorPose)] = {
    var poses: [(String, ArticulatorPose)] = [("rest", .rest)]
    for sound in Sounds.all { poses.append((sound.id, ArticulatorPose(.forSound(sound.id)))) }
    for vowel in PhonePoses.vowels {
      for (k, pose) in (PhonePoses.poses(for: vowel) ?? []).enumerated() {
        poses.append(("\(vowel)\(k)", pose))
      }
    }
    return poses
  }()

  @Test func everyPoseHasTheSameControlPoints() {
    #expect(Self.allPoses.count == 1 + 24 + 15 + 5)  // five vowels glide between two poses
    for (name, pose) in Self.allPoses {
      #expect(pose.tongue.count == ArticulatorPose.tonguePointCount, "\(name)")
      #expect(pose.vector.count == ArticulatorPose.vectorCount, "\(name)")
      #expect(pose.vector.allSatisfy { $0.isFinite }, "\(name)")
      #expect(ArticulatorPose(vector: pose.vector) == pose, "\(name) round-trips")
    }
  }

  @Test func everyVowelHasAPose() {
    for vowel in PhonePoses.vowels {
      let poses = PhonePoses.poses(for: vowel)
      #expect(poses != nil && !poses!.isEmpty, "\(vowel)")
      #expect(poses?.allSatisfy { $0.voice == 1 } == true, "\(vowel) is voiced")
    }
  }

  @Test func nasalsLowerTheVelumAndOthersRaiseIt() {
    for sound in Sounds.all {
      let pose = ArticulatorPose(.forSound(sound.id))
      let nasal = ["m", "n", "ng"].contains(sound.id)
      #expect(pose.velum == (nasal ? 1 : 0), "\(sound.id)")
      #expect(pose.nasalAir == (nasal ? 1 : 0), "\(sound.id)")
    }
    #expect(ArticulatorPose.rest.velum == 1)  // breathing through the nose at rest
  }

  /// Any pose can blend into any other without leaving the mouth or pushing the tongue
  /// through the roof of the mouth.
  @Test func interpolationBetweenAnyTwoPosesIsWellFormed() {
    for (aName, a) in Self.allPoses {
      for (bName, b) in Self.allPoses {
        for step in 0...10 {
          let t = CGFloat(step) / 10
          let pose = ArticulatorPose.lerp(a, b, t)
          #expect(pose.tongue.count == ArticulatorPose.tonguePointCount)
          let tip = pose.tip
          let dorsum = pose.dorsum
          let ok =
            tip.x >= 50 && tip.x <= 110 && tip.y >= 70 && tip.y <= 150
            && dorsum.x >= 110 && dorsum.x <= 170 && dorsum.y >= 62 && dorsum.y <= 110
            && pose.jaw >= 0 && pose.jaw <= 26 && (0...1).contains(pose.velum)
            && pose.lipFront >= 20 && pose.lipFront <= 42
            && pose.upperLipBottom <= pose.lowerLipTop + 1
          if !ok {
            Issue.record("\(aName) → \(bName) at \(t) leaves the mouth: tip \(tip) dorsum \(dorsum)")
            return
          }
        }
        let start = ArticulatorPose.lerp(a, b, 0)
        let end = ArticulatorPose.lerp(a, b, 1)
        #expect(zip(start.vector, a.vector).allSatisfy { abs($0 - $1) < 1e-9 })
        #expect(zip(end.vector, b.vector).allSatisfy { abs($0 - $1) < 1e-9 })
      }
    }
  }

  @Test func staticDiagramStillMatchesThePlacement() {
    // The still frame used by screenshots and tests is the placement's own pose.
    let r = ArticulatorPose(.forSound("r"))
    #expect(r.tip == CGPoint(x: 100, y: 96))
    #expect(r.dorsum == CGPoint(x: 140, y: 72))
    #expect(r.lipFront == 24)
    let f = ArticulatorPose(.forSound("f"))
    #expect(f.lowerLipBack == 64 && f.lowerLipTop == 91)  // lower lip tucked under the teeth
  }
}

@Suite("Mouth motion")
struct MouthMotionSuite {
  let shape = ArticulatorPose.parts.indices.filter { ArticulatorPose.parts[$0] != .signals }

  @Test(arguments: Sounds.all.map(\.id))
  func entranceSettlesCalmlyIntoThePose(soundID: String) {
    let target = ArticulatorPose(.forSound(soundID))
    let motion = MouthMotion.entrance(to: target)
    let start = ArticulatorPose.rest.vector
    let goal = target.vector
    #expect(motion.pose(at: 0) == .rest)
    // No overshoot: every part moves only between where it began and where it's going.
    for step in 0...60 {
      let now = motion.pose(at: Double(step) * 0.025).vector
      for i in now.indices {
        let low = min(start[i], goal[i]) - 1e-6
        let high = max(start[i], goal[i]) + 1e-6
        #expect((low...high).contains(now[i]), "\(soundID) entry \(i) overshoots")
      }
    }
    // Into the pose in about 0.5–0.9 s after it starts moving (0.2 s in).
    func progress(at t: Double) -> Double {
      let now = motion.pose(at: t).vector
      return shape.compactMap { i -> Double? in
        let total = goal[i] - start[i]
        return abs(total) < 0.5 ? nil : (now[i] - start[i]) / total
      }.min() ?? 1
    }
    #expect(progress(at: 0.2 + 0.3) < 0.9, "\(soundID) visibly moves")
    #expect(progress(at: 0.2 + 0.9) > 0.95, "\(soundID) arrives")
    // Air and voice come in after the shape.
    if let signal = ArticulatorPose.parts.firstIndex(of: .signals) {
      #expect(motion.pose(at: 0.5).vector[signal] <= goal[signal] * 0.2 + 1e-9)
    }
  }

  @Test func aNewMotionPicksUpWhereTheLastOneWas() throws {
    let first = MouthMotion.entrance(to: ArticulatorPose(.forSound("s")))
    let t = 0.45
    let word = try #require(WordLibrary.word("robe", soundID: "r"))
    let second = WordArticulation(word: word).motion(
      pace: .slow, from: first.pose(at: t), velocity: first.velocity(at: t))
    let a = first.pose(at: t).vector
    let b = second.pose(at: 0).vector
    #expect(zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 })
    // And keeps moving smoothly: a tiny step later is close by.
    let c = second.pose(at: 1.0 / 120).vector
    #expect(zip(b, c).allSatisfy { abs($0 - $1) < 2 })
  }
}

@Suite("Word sounds")
struct WordSoundsTests {
  @Test func robeIsRThenOThenB() throws {
    let word = try #require(WordLibrary.word("robe", soundID: "r"))
    let articulation = WordArticulation(word: word)
    #expect(articulation.steps.map(\.phone) == ["R", "OW", "B"])
    #expect(articulation.steps.map(\.isTarget) == [true, false, false])
    #expect(articulation.steps[1].poses.count == 2)  // OW glides into a smaller circle
    #expect(articulation.targetPose == ArticulatorPose(.forSound("r")))
    let groups = MouthPlayerView.groups(try #require(articulation.letters))
    #expect(groups.map(\.steps) == [[0], [1], [2]])
    #expect(groups.map(\.range) == [0..<1, 1..<2, 2..<4])
    #expect(groups[2].silent == [3])  // the final e
  }

  @Test(arguments: [
    ("sun", "s", ["S", "AH", "N"], [0..<1, 1..<2, 2..<3]),
    ("thumb", "th", ["TH", "AH", "M"], [0..<2, 2..<3, 3..<5]),
    ("ship", "sh", ["SH", "IH", "P"], [0..<2, 2..<3, 3..<4]),
    ("box", "b", ["B", "AA", "K", "S"], [0..<1, 1..<2, 2..<3]),
    ("finger", "f", ["F", "IH", "NG", "G", "ER"], [0..<1, 1..<2, 2..<3, 3..<4, 4..<6]),
  ])
  func libraryWordsSplitIntoTheirSounds(
    text: String, soundID: String, phones: [String], ranges: [Range<Int>]
  ) throws {
    let word = try #require(WordLibrary.entries.first { $0.text == text && $0.soundID == soundID })
    let articulation = WordArticulation(word: word)
    #expect(articulation.steps.map(\.phone) == phones)
    let groups = MouthPlayerView.groups(try #require(articulation.letters))
    #expect(groups.map(\.range) == ranges)
  }

  @Test func everyLibraryPhoneHasAPose() {
    for entry in WordLibrary.entries {
      for phone in entry.phones {
        #expect(PhonePoses.poses(for: phone) != nil, "\(entry.text): \(phone)")
      }
    }
  }

  /// The strip lines up for nearly every word, and its target letters agree with the big
  /// word's highlight wherever that highlight fits the phones.
  @Test func spellingLinesUpWithThePhones() {
    var lined = 0
    var mismatched: [String] = []
    for entry in WordLibrary.entries {
      let articulation = WordArticulation(word: entry)
      #expect(articulation.steps.count == entry.phones.count)
      guard let segments = articulation.letters else { continue }
      lined += 1
      // Covers every letter once, in order.
      var cursor = 0
      for segment in segments {
        #expect(segment.range.lowerBound == cursor, "\(entry.text)")
        cursor = segment.range.upperBound
      }
      #expect(cursor == entry.text.count, "\(entry.text)")
      // Every phone appears once.
      #expect(segments.flatMap(\.steps) == Array(entry.phones.indices), "\(entry.text)")
      if let target = Spelling.targetLetters(in: entry) {
        let segment = segments.first { $0.steps.contains(entry.targetIndex) }
        if segment?.range != target { mismatched.append("\(entry.text)/\(entry.soundID)") }
      }
    }
    // Where the word's existing highlight (Spelling.targetLetters, a first-match heuristic)
    // can't be squared with the phones, the strip follows the phones instead: "finger" is
    // F IH NG G ER, so its NG is the "n" and the "g" is a G. 25 of 2,398 entries today.
    #expect(mismatched.count <= 25, "target letters differ: \(mismatched)")
    #expect(mismatched.contains("finger/ng"))
    print("Word strip lined up \(lined) of \(WordLibrary.entries.count); highlight differs: \(mismatched)")
    #expect(Double(lined) / Double(WordLibrary.entries.count) > 0.97, "lined up \(lined)")
  }

  @Test func watchingVisitsEachSoundInOrderAndLingersOnTheTarget() throws {
    let word = try #require(WordLibrary.word("robe", soundID: "r"))
    let articulation = WordArticulation(word: word)
    let motion = articulation.motion(pace: .slow, from: .rest)
    var visited: [Int] = []
    var t = 0.0
    while t < articulation.playLength(pace: .slow) {
      if let step = motion.step(at: t), visited.last != step { visited.append(step) }
      t += 0.02
    }
    #expect(visited == [0, 1, 2])
    let lengths = articulation.steps.map { articulation.duration(of: $0, pace: .slow) }
    #expect(lengths[0] == lengths.max())
    // Ends back on the target sound.
    #expect(motion.step(at: 10) == 0)
    let end = motion.pose(at: 10).vector
    #expect(zip(end, articulation.targetPose.vector).allSatisfy { abs($0 - $1) < 0.05 })
    // At speaking speed, the same word takes well under a second.
    #expect(articulation.playLength(pace: .speech) < 1)
  }
}

@Suite("Mouth player")
struct MouthPlayerTests {
  let start = Date(timeIntervalSinceReferenceDate: 1_000)

  @Test func movesFromRestIntoTheSoundAndLoopsAirAndVoice() throws {
    let word = try #require(WordLibrary.word("robe", soundID: "r"))
    let player = MouthPlayer(soundID: "r", word: word, reduceMotion: false, now: start)
    #expect(player.pose(at: start) == .rest)
    let settled = player.pose(at: start + 2).vector
    let target = ArticulatorPose(.forSound("r")).vector
    #expect(zip(settled, target).allSatisfy { abs($0 - $1) < 0.05 })
    #expect(player.cycle(at: start + 2) == 2)
    #expect(player.step(at: start + 2) == 0)

    player.watch(now: start + 3)
    #expect(player.isPlayingWord(at: start + 3.5))
    #expect(player.step(at: start + 3 + 0.35 + 1.7) == 1)  // past the lingering R, on the O
    #expect(!player.isPlayingWord(at: start + 10))
    #expect(player.step(at: start + 10) == 0)
  }

  @Test func reduceMotionShowsTheTargetStillWithAStepper() throws {
    let word = try #require(WordLibrary.word("robe", soundID: "r"))
    let player = MouthPlayer(soundID: "r", word: word, reduceMotion: true, now: start)
    let target = ArticulatorPose(.forSound("r"))
    // Static from the first frame: no entrance, no loop.
    #expect(player.pose(at: start) == target)
    #expect(player.pose(at: start + 5) == target)
    #expect(player.cycle(at: start + 5) == nil)
    #expect(player.step(at: start) == 0)

    // No automatic walk-through or speech-following.
    player.watch(now: start + 1)
    player.followSpeech(now: start + 1)
    #expect(player.activity == .showing)
    #expect(player.pose(at: start + 1.3) == target)

    // The stepper changes the pose in place, without motion, and stops at the ends.
    #expect(!player.canStep(by: -1, now: start + 2))
    player.step(by: 1, now: start + 2)
    #expect(player.step(at: start + 2) == 1)
    let o = try #require(PhonePoses.poses(for: "OW")?.first)
    #expect(player.pose(at: start + 2) == o)
    player.step(by: 1, now: start + 3)
    #expect(player.pose(at: start + 3) == ArticulatorPose(.forSound("b")))
    #expect(!player.canStep(by: 1, now: start + 3))
    player.step(by: 1, now: start + 4)
    #expect(player.step(at: start + 4) == 2)

    // Replay returns to the sound being practiced, still.
    player.replay(now: start + 5)
    #expect(player.pose(at: start + 5) == target)
    #expect(player.step(at: start + 5) == 0)
  }

  @Test func turningOnReduceMotionFreezesOnTheCurrentSound() throws {
    let word = try #require(WordLibrary.word("sun", soundID: "s"))
    let player = MouthPlayer(soundID: "s", word: word, reduceMotion: false, now: start)
    player.show(step: 1, now: start + 1)
    player.setReduceMotion(true, now: start + 1.1)
    let vowel = try #require(PhonePoses.poses(for: "AH")?.first)
    #expect(player.pose(at: start + 1.1) == vowel)
    #expect(player.pose(at: start + 3) == vowel)
    #expect(player.cycle(at: start + 3) == nil)
  }

  @Test func withoutAWordItJustShowsTheSound() {
    let player = MouthPlayer(soundID: "th", word: nil, reduceMotion: false, now: start)
    player.watch(now: start + 1)
    #expect(player.activity == .entering)
    #expect(player.step(at: start + 1) == nil)
    #expect(player.description(at: start).hasPrefix("TH: "))
  }
}

@Suite("Mouth player rests")
struct MouthPlayerRestTests {
  let start = Date(timeIntervalSinceReferenceDate: 2_000)

  @Test func theLoopRestsAfterAWhileAndATapWakesIt() {
    let player = MouthPlayer(soundID: "p", word: nil, reduceMotion: false, now: start)
    #expect(player.isAnimating(at: start + 3))
    let rest = player.restsAt
    #expect(rest.timeIntervalSince(start) > MouthPlayer.loopLength)
    #expect(!player.isAnimating(at: rest + 0.1))
    let frozen = player.cycle(at: rest + 1)
    #expect(frozen != nil && frozen == player.cycle(at: rest + 30))
    player.replay(now: rest + 40)
    #expect(player.isAnimating(at: rest + 40.5))
  }

  @Test func reduceMotionNeverAnimates() {
    let player = MouthPlayer(soundID: "p", word: nil, reduceMotion: true, now: start)
    #expect(!player.isAnimating(at: start))
    #expect(!player.isAnimating(at: start + 1))
  }
}
