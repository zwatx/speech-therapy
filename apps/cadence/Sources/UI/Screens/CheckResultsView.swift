import SwiftUI

/// What the sound check heard clearly, what it couldn't confirm yet, and which sounds to
/// practice. Works with positive-only answers (clear or unsure) and with error verdicts.
struct CheckResultsView: View {
  let record: SoundCheckRecord
  let previous: SoundCheckRecord?
  let practice: ([String]) -> Void
  let done: () -> Void

  @State private var selected: Set<String>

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
      VStack(alignment: .leading, spacing: 0) {
        Text("How the check went")
          .font(.system(.largeTitle, design: .serif).weight(.medium))
          .accessibilityAddTraits(.isHeader)
          .padding(.top, 40)
        Text(record.date, format: .dateTime.month(.wide).day())
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .padding(.top, 6)

        if let changes = changesLine {
          Text(changes)
            .font(.body)
            .padding(.top, 20)
            .fixedSize(horizontal: false, vertical: true)
        }

        // Clear is the reliable answer, so it leads.
        Text(lead)
          .font(.serif(.title2))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 32)
          .accessibilityIdentifier("results.lead")
        if !clear.isEmpty {
          LetterRow(soundIDs: clear.map(\.soundID), color: Theme.clear)
            .padding(.top, 12)
        }
        if let leadDetail {
          Text(leadDetail)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }

        if !notYetClear.isEmpty {
          section("Not clear yet")
          Text(
            "Cadence only says a sound is clear when it’s sure, so “not clear yet” doesn’t mean wrong. "
              + (suggested.isEmpty
                ? "Tap the ones you’d like to practice."
                : "We picked a few to start. Tap to change.")
          )
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 4)
          VStack(spacing: 0) {
            ForEach(notYetClear, id: \.soundID) { item in
              choiceRow(item)
              Hairline()
            }
          }
        }
      }
      .foregroundStyle(Theme.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 24)
      .page()
    }
    .background(Theme.paper.ignoresSafeArea())
    .safeAreaInset(edge: .bottom) { actions }
  }

  private var suggested: [String] { NextPractice.suggestedFocus(from: record) }

  private var lead: String {
    if notYetClear.isEmpty { return "Every sound came through clearly." }
    if clear.isEmpty { return "We couldn’t hear a clear sound this time." }
    let total = record.items.count
    return clear.count == 1
      ? "1 of \(total) sounds came through clearly."
      : "\(clear.count) of \(total) sounds came through clearly."
  }

  private var leadDetail: String? {
    if notYetClear.isEmpty { return "You can still practice any sound you like from the home screen." }
    if clear.isEmpty {
      return "A quiet room helps, and so does practice. You can take the check again any time."
    }
    return nil
  }

  private var actions: some View {
    VStack(spacing: 4) {
      if notYetClear.isEmpty {
        Button("Done", action: done).buttonStyle(.primary)
      } else {
        Button(practiceTitle) { practice(orderedSelection) }
          .buttonStyle(.primary)
          .disabled(selected.isEmpty)
          .accessibilityIdentifier("results.practice")
        Button("Not now", action: done).buttonStyle(.quiet)
      }
      ParentNote().padding(.top, 4)
    }
    .padding(.horizontal, Theme.gutter)
    .padding(.vertical, 12)
    .page()
    .background(Theme.paper.opacity(0.96).ignoresSafeArea())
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

  private func section(_ title: String) -> some View {
    Text(title)
      .font(.serif(.title3, weight: .medium))
      .accessibilityAddTraits(.isHeader)
      .padding(.top, 36)
      .padding(.bottom, 6)
  }

  private func choiceRow(_ item: SoundCheckRecord.Item) -> some View {
    let sound = Sounds.sound(id: item.soundID)
    let isOn = selected.contains(item.soundID)
    return Button {
      if isOn { selected.remove(item.soundID) } else { selected.insert(item.soundID) }
    } label: {
      HStack(alignment: .center, spacing: 16) {
        if let sound { SoundMark(sound: sound, style: .largeTitle).frame(minWidth: 44) }
        VStack(alignment: .leading, spacing: 3) {
          Text(sound?.title ?? item.soundID).font(.headline)
          Text(CheckCopy.line(for: item))
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
          .font(.title2)
          .foregroundStyle(isOn ? Theme.ink : Theme.muted)
          .accessibilityHidden(true)
      }
      .padding(.vertical, 14)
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
    return "Since the last check, \(list) came through clearly this time."
  }
}

/// Sound letters in a wrapping row.
struct LetterRow: View {
  let soundIDs: [String]
  let color: Color

  var body: some View {
    FlowLayout(spacing: 18, lineSpacing: 6) {
      ForEach(soundIDs, id: \.self) { id in
        if let sound = Sounds.sound(id: id) {
          Text(sound.letters)
            .font(.serif(.title))
            .foregroundStyle(color)
            .accessibilityLabel(sound.title)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// Left-aligned wrapping layout.
struct FlowLayout: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var widest: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        y += lineHeight + lineSpacing
        x = 0
        lineHeight = 0
      }
      x += size.width + spacing
      widest = max(widest, x - spacing)
      lineHeight = max(lineHeight, size.height)
    }
    return CGSize(width: min(widest, width), height: y + lineHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    var y = bounds.minY
    var lineHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX, x + size.width > bounds.maxX {
        y += lineHeight + lineSpacing
        x = bounds.minX
        lineHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }
  }
}
