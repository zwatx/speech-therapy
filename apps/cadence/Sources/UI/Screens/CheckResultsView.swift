import SwiftUI

/// What the sound check heard clearly, what it couldn't confirm yet, and which sounds to
/// practice. Works with positive-only answers (clear or unsure) and with error verdicts.
struct CheckResultsView: View {
  let record: SoundCheckRecord
  let previous: SoundCheckRecord?
  let practice: ([String]) -> Void
  let done: () -> Void

  @State private var selected: Set<String>
  @State private var showingNote = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    record: SoundCheckRecord, previous: SoundCheckRecord?,
    practice: @escaping ([String]) -> Void, done: @escaping () -> Void
  ) {
    self.record = record
    self.previous = previous
    self.practice = practice
    self.done = done
    _selected = State(initialValue: Set(NextPractice.suggestedFocus(from: record)))
  }

  private var clear: [SoundCheckRecord.Item] { record.clearItems }
  /// Everything not confirmed clear (any error verdicts first), in the order offered.
  private var notYetClear: [SoundCheckRecord.Item] { record.notYetClear }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        summary
        if let changes = changesLine {
          Label(changes, systemImage: "arrow.up.right")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.clear)
            .frame(maxWidth: .infinity, alignment: .leading)

        }
        if !clear.isEmpty { clearCard }
        if !notYetClear.isEmpty { chooseCard }
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.top, 24)
      .padding(.bottom, 24)
      .page()
    }
    .safeAreaInset(edge: .bottom) { actions }
    .sheet(isPresented: $showingNote) { NotClearYetSheet() }
  }

  private var summary: some View {
    VStack(spacing: 14) {
      ZStack {
        ProgressRing(value: Double(clear.count) / Double(max(record.items.count, 1)), lineWidth: 14)
        VStack(spacing: 0) {
          Text("\(clear.count)")
            .font(.system(size: 44, weight: .medium, design: .serif))
          Text("of \(record.items.count)")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.muted)
        }
      }
      .frame(width: 150, height: 150)
      .accessibilityHidden(true)
      Text(lead)
        .font(.serif(.title2))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("results.lead")
      Button {
        showingNote = true
      } label: {
        Label("What “not clear yet” means", systemImage: "info.circle")
          .font(.subheadline)
      }
      .buttonStyle(.quiet)
    }
    .frame(maxWidth: .infinity)
  }

  private var clearCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle("Clear")
      FlowLayout(spacing: 10, lineSpacing: 10) {
        ForEach(clear, id: \.soundID) { item in
          if let sound = Sounds.sound(id: item.soundID) {
            SoundBubble(sound: sound, size: 50, color: Theme.clear)
              .accessibilityElement()
              .accessibilityLabel(sound.title)
          }
        }
      }
    }
    .padding(.vertical, 18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .ruled()
  }

  private var chooseCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      SectionTitle("Not clear yet")
      Text(suggestedLine)
        .font(.subheadline)
        .foregroundStyle(Theme.muted)
        .padding(.bottom, 6)
      ForEach(notYetClear, id: \.soundID) { item in
        choiceRow(item)
        if item.soundID != notYetClear.last?.soundID { Hairline().padding(.leading, 62) }
      }
    }
    .padding(.vertical, 18)
    .ruled()
  }

  private var suggestedLine: String {
    switch NextPractice.suggestedFocus(from: record).count {
    case 0: "Pick sounds to practice."
    case 1: "We picked one. Tap to change."
    case 2: "We picked two. Tap to change."
    default: "We picked three. Tap to change."
    }
  }

  private var lead: String {
    if notYetClear.isEmpty { return "Every sound came through clearly." }
    if clear.isEmpty { return "Let’s practice a few sounds." }
    return clear.count == 1
      ? "1 sound came through clearly." : "\(clear.count) sounds came through clearly."
  }

  private var actions: some View {
    VStack(spacing: 6) {
      if notYetClear.isEmpty {
        Button("Done", action: done).buttonStyle(.primary)
      } else {
        Button(practiceTitle) { practice(orderedSelection) }
          .buttonStyle(.primary)
          .disabled(selected.isEmpty)
          .accessibilityIdentifier("results.practice")
        Button("Not now", action: done).buttonStyle(.quiet)
      }
    }
    .padding(.horizontal, Theme.gutter)
    .padding(.vertical, 10)
    .page()
  }

  private var orderedSelection: [String] {
    notYetClear.map(\.soundID).filter(selected.contains)
  }

  private var practiceTitle: String {
    let names = orderedSelection.compactMap { Sounds.sound(id: $0)?.name }
    switch names.count {
    case 0: return "Choose a sound to practice"
    case 1: return "Practice \(names[0])"
    default: return "Practice \(names.dropLast().joined(separator: ", ")) and \(names.last!)"
    }
  }

  private func choiceRow(_ item: SoundCheckRecord.Item) -> some View {
    let sound = Sounds.sound(id: item.soundID)
    let isOn = selected.contains(item.soundID)
    return Button {
      withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) {
        if isOn { selected.remove(item.soundID) } else { selected.insert(item.soundID) }
      }
    } label: {
      HStack(spacing: 14) {
        if let sound { SoundBubble(sound: sound, size: 48, filled: isOn) }
        VStack(alignment: .leading, spacing: 2) {
          Text(sound.map { "\($0.name) sound" } ?? item.soundID).font(.headline)
          Text(CheckCopy.line(for: item))
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
          .font(.title2)
          .foregroundStyle(isOn ? Theme.accent : Theme.faint)
          .contentTransition(.symbolEffect(.replace))
          .accessibilityHidden(true)
      }
      .padding(.vertical, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .accessibilityHint("Choose whether to practice this sound")
    .accessibilityIdentifier("results.choice.\(item.soundID)")
    .sensoryFeedback(.selection, trigger: isOn)
  }

  /// One sentence comparing with the previous check, when there was one.
  private var changesLine: String? {
    guard let previous else { return nil }
    let nowClear = record.items.filter {
      guard $0.finding == .clear, let before = previous.finding(for: $0.soundID) else {
        return false
      }
      return before != .clear
    }
    .compactMap { Sounds.sound(id: $0.soundID)?.name }
    guard !nowClear.isEmpty else { return nil }
    let list =
      nowClear.count == 1
      ? nowClear[0] : nowClear.dropLast().joined(separator: ", ") + " and " + nowClear.last!
    return "New since last time: \(list) came through clearly."
  }
}

/// What "not clear yet" means, for the grown-up.
struct NotClearYetSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          Label("Cadence only says “clear” when it’s sure.", systemImage: "checkmark.seal")
          Label("“Not clear yet” means it couldn’t confirm the sound. It may have been right.", systemImage: "ear")
          Label("It never means wrong. Practice and check again any time.", systemImage: "arrow.counterclockwise")
        }
        Section {
          Text("Cadence is practice, not a diagnosis. If you’re worried, talk with a speech-language pathologist.")
            .foregroundStyle(Theme.muted)
        }
      }
      .navigationTitle("Not clear yet")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", systemImage: "checkmark") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }
}
