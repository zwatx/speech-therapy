import SwiftUI

/// The moving side view, and, for a practice word, the word split into its sounds with a
/// Watch control. Tap the drawing to see the sound form again; tap a letter to see that
/// sound; Watch walks through the word, lingering on the sound being practiced; "Hear it"
/// makes the mouth move along with the voice.
struct MouthPlayerView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  let soundID: String
  var word: PracticeWord?
  var diagramHeight: CGFloat = 150
  /// False shows the drawing alone (no letters or Watch), for the practice screen; it still
  /// follows "Hear it" and replays on a tap.
  var showsControls = true
  @State private var player: MouthPlayer?

  private var sound: Sound? { Sounds.sound(id: soundID) }

  private var reduceMotion: Bool {
    #if DEBUG
      // `-cadence-reduce-motion`: screenshots of the still diagram and stepper (the
      // simulator has no quick switch for Reduce Motion).
      if ProcessInfo.processInfo.arguments.contains("-cadence-reduce-motion") { return true }
    #endif
    return systemReduceMotion
  }

  var body: some View {
    // While the mouth moves, everything follows one frame clock so the letters stay in step
    // with the drawing. The outer clock only wakes it up to pause once the mouth rests, so
    // a resting screen does no work.
    TimelineView(.explicit(player?.changeDates ?? [])) { _ in
      TimelineView(.animation(minimumInterval: nil, paused: !(player?.isAnimating(at: .now) ?? false))) {
        frame in
        content(at: frame.date)
      }
    }
    .onAppear {
      if player == nil {
        player = MouthPlayer(soundID: soundID, word: word, reduceMotion: reduceMotion)
      }
    }
    .onChange(of: reduceMotion) { _, on in player?.setReduceMotion(on) }
    .onChange(of: app.speaker.isSpeaking) { _, speaking in
      // Only the practice word, not a read-aloud cue; Watch keeps its own slower walk-through.
      if speaking, let word, app.speaker.spokenText == word.text, player?.activity != .watching {
        player?.followSpeech()
      }
    }
  }

  @ViewBuilder
  private func content(at date: Date) -> some View {
    VStack(spacing: 10) {
      diagram(at: date)
      if !showsControls {
        EmptyView()
      } else if let player, let articulation = player.word {
        wordRow(player, articulation, at: date)
      } else if player != nil, !reduceMotion {
        Button {
          player?.replay()
        } label: {
          Label("Watch again", systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(QuietButtonStyle(color: Theme.muted))
        .font(.subheadline)
        .accessibilityLabel("Watch the mouth make \(sound?.spokenName ?? "the sound") again")
      }
    }
  }

  private func diagram(at date: Date) -> some View {
    // Before the player exists: rest (it will move in) or, with Reduce Motion, the sound.
    let pose =
      player?.pose(at: date)
      ?? (reduceMotion
        ? (word.map { WordArticulation(word: $0).targetPose } ?? ArticulatorPose(.forSound(soundID)))
        : .rest)
    return MouthDiagram(pose: pose, cycle: player?.cycle(at: date))
      .frame(height: diagramHeight)
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { player?.replay() }
      .accessibilityElement()
      .accessibilityLabel("Mouth drawing")
      .accessibilityValue(player?.description(at: date) ?? "")
      .accessibilityHint(
        reduceMotion
          ? "Double-tap to show \(sound?.spokenName ?? "the sound")"
          : "Double-tap to watch the mouth make \(sound?.spokenName ?? "the sound") again")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { player?.replay() }
      .accessibilityIdentifier("diagram")
  }

  // MARK: Word row

  @ViewBuilder
  private func wordRow(_ player: MouthPlayer, _ articulation: WordArticulation, at date: Date)
    -> some View
  {
    let active = player.step(at: date)
    VStack(spacing: 12) {
      if reduceMotion {
        HStack(spacing: 14) {
          stepButton("chevron.left", "Previous sound", enabled: player.canStep(by: -1, now: date)) {
            player.step(by: -1)
          }
          letters(articulation, active: active)
          stepButton("chevron.right", "Next sound", enabled: player.canStep(by: 1, now: date)) {
            player.step(by: 1)
          }
        }
      } else {
        letters(articulation, active: active)
        let playing = player.isPlayingWord(at: date) && player.activity == .watching
        Button {
          if playing {
            player.stop()
            app.speaker.stop()
          } else {
            // Watch says each sound as the mouth reaches it, then the whole word.
            player.watch()
            let said = app.speaker.soundOut(
              articulation.word.text, phones: articulation.steps.map(\.phone),
              starts: articulation.stepStarts(pace: .slow),
              blendAt: articulation.playLength(pace: .slow))
            if !said { app.speaker.say(articulation.word.text, slow: true) }
          }
        } label: {
          // Both labels take space so the letters beside it don't shift when it toggles.
          ZStack {
            Label("Watch", systemImage: "play.fill").opacity(playing ? 0 : 1)
              .accessibilityHidden(playing)
            Label("Stop", systemImage: "stop.fill").opacity(playing ? 1 : 0)
              .accessibilityHidden(!playing)
          }
        }
        .buttonStyle(PillButtonStyle(active: playing))
        .accessibilityLabel(playing ? "Stop" : "Watch the mouth say \(articulation.word.text)")
        .accessibilityIdentifier("diagram.watch")
      }
    }
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private func letters(_ articulation: WordArticulation, active: Int?) -> some View {
    if let segments = articulation.letters {
      // Tight, so the segments still read as one word.
      HStack(alignment: .firstTextBaseline, spacing: 2) {
        ForEach(Array(Self.groups(segments).enumerated()), id: \.offset) { _, group in
          letterGroup(group, articulation, active: active)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Sounds in \(articulation.word.text)")
    } else {
      // Spelling didn't line up: the word, whole, with its target letters.
      PracticeWordText(word: articulation.word, size: 28)
    }
  }

  private func letterGroup(_ group: LetterGroup, _ articulation: WordArticulation, active: Int?)
    -> some View
  {
    let text = articulation.word.text
    let isActive = active.map(group.steps.contains) ?? false
    let target = Spelling.targetLetters(in: articulation.word)
    let isTarget = group.steps.contains(articulation.targetIndex)
    var attributed = AttributedString()
    for index in group.range {
      let character = String(text[text.index(text.startIndex, offsetBy: index)])
      var piece = AttributedString(character)
      if group.silent.contains(index) {
        piece.foregroundColor = Theme.faint
      } else if target?.contains(index) == true || (target == nil && isTarget) {
        piece.foregroundColor = Theme.accent
      } else {
        piece.foregroundColor = isActive ? Theme.ink : Theme.muted
      }
      attributed += piece
    }
    let first = group.steps.first ?? 0
    return Button {
      player?.show(step: first)
    } label: {
      Text(attributed)
        .font(.serif(text.count > 8 ? .title2 : .title))
        .lineLimit(1)
        .fixedSize()
        .frame(minHeight: 44)
        .overlay(alignment: .bottom) {
          Capsule()
            .fill(isTarget ? Theme.accent : Theme.ink)
            .frame(height: 2.5)
            .opacity(isActive ? 1 : 0)
            .offset(y: -2)
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isActive)
    .accessibilityLabel(groupLabel(group, articulation))
    .accessibilityHint("Shows the mouth for this sound")
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }

  private func groupLabel(_ group: LetterGroup, _ articulation: WordArticulation) -> String {
    let text = articulation.word.text
    let spelled = group.range.filter { !group.silent.contains($0) }.map {
      String(text[text.index(text.startIndex, offsetBy: $0)])
    }.joined()
    let names = group.steps.map { index -> String in
      let phone = articulation.steps[index].phone
      return Sounds.sound(phone: phone)?.spokenName ?? PhonePoses.vowelName(phone)
    }
    let target = group.steps.contains(articulation.targetIndex) ? ", the sound you're practicing" : ""
    return "\(spelled), \(names.joined(separator: " and "))\(target)"
  }

  private func stepButton(
    _ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.body.weight(.semibold))
        .foregroundStyle(Theme.ink)
        .frame(width: 44, height: 44)
        .overlay(Circle().strokeBorder(Theme.ink.opacity(0.22)))
        .contentShape(Circle())
    }
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.35)
    .accessibilityLabel(label)
  }

  // MARK: Grouping

  /// One tappable run of letters: a sound's spelling with any silent letters beside it.
  struct LetterGroup: Equatable {
    var steps: [Int]
    var range: Range<Int>
    var silent: Set<Int>
  }

  /// Silent letters join the sound before them (or the first sound when the word starts
  /// with one); letterless weak vowels are left out of the strip.
  static func groups(_ segments: [LetterSegment]) -> [LetterGroup] {
    var groups: [LetterGroup] = []
    var leadingSilent: [Int] = []
    for segment in segments {
      if segment.isSilent {
        if groups.isEmpty {
          leadingSilent += Array(segment.range)
        } else {
          groups[groups.count - 1].range =
            groups[groups.count - 1].range.lowerBound..<segment.range.upperBound
          groups[groups.count - 1].silent.formUnion(segment.range)
        }
      } else if !segment.range.isEmpty {
        let lower = leadingSilent.first ?? segment.range.lowerBound
        groups.append(
          LetterGroup(steps: segment.steps, range: lower..<segment.range.upperBound, silent: Set(leadingSilent)))
        leadingSilent = []
      } else if !groups.isEmpty {
        // A weak vowel heard without its own letter belongs with the letters before it.
        groups[groups.count - 1].steps += segment.steps
      }
    }
    return groups
  }
}
