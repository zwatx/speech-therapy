import SwiftUI

/// A plain screen: a top bar, scrolling content at a readable width, and actions pinned at
/// the bottom.
struct Screen<Content: View, Actions: View, Bar: View>: View {
  @ViewBuilder var bar: Bar
  @ViewBuilder var content: Content
  @ViewBuilder var actions: Actions

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) { bar }
        .frame(minHeight: 44)
        .padding(.horizontal, Theme.gutter - 8)
        .padding(.top, 4)
      ScrollView {
        VStack(alignment: .leading, spacing: 20) { content }
          .frame(maxWidth: Theme.readableWidth, alignment: .leading)
          .frame(maxWidth: .infinity)
          .padding(.horizontal, Theme.gutter)
          .padding(.top, 8)
          .padding(.bottom, 24)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)
      VStack(spacing: 8) { actions }
        .frame(maxWidth: Theme.readableWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
    .foregroundStyle(Theme.ink)
    .background(Theme.paper.ignoresSafeArea())
  }
}

/// A close (×) button for the top bar.
struct CloseButton: View {
  var label = "Close"
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.body.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(Theme.muted)
    .accessibilityLabel(label)
  }
}

/// A screen title in serif.
struct Title: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.serif(.largeTitle))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
  }
}

/// A labeled row of mutually exclusive choices, as capsules.
struct ChoiceRow<Value: Hashable>: View {
  let label: String
  let options: [(Value, String)]
  @Binding var selection: Value
  var note: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(label).font(.headline)
      FlowLayout(spacing: 8) {
        ForEach(options, id: \.0) { value, title in
          let selected = value == selection
          Button { selection = value } label: {
            Text(title)
              .font(.body.weight(selected ? .semibold : .regular))
              .padding(.horizontal, 18)
              .frame(minWidth: 52, minHeight: 48)
              .foregroundStyle(selected ? Theme.paper : Theme.ink)
              .background {
                if selected {
                  Capsule().fill(Theme.ink)
                } else {
                  Capsule().strokeBorder(Theme.ink.opacity(0.2), lineWidth: 1)
                }
              }
              .contentShape(Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(title)
          .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
      }
      if let note {
        Text(note).font(.footnote).foregroundStyle(Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
  }
}

/// Wraps children onto new lines as needed (age chips at large text sizes).
struct FlowLayout: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
    return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.items {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + spacing
    }
  }

  private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows = [Row()]
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
        rows.append(Row())
      }
      var row = rows[rows.count - 1]
      row.width += (row.items.isEmpty ? 0 : spacing) + size.width
      row.height = max(row.height, size.height)
      row.items.append(index)
      rows[rows.count - 1] = row
    }
    return rows
  }
}

/// The practice word, large, in serif, with the target letters in tomato.
struct TargetWordView: View {
  let word: PilotWord
  var highlight = true
  @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 76

  var body: some View {
    Text(attributed)
      .font(.system(size: size, weight: .medium, design: .serif))
      .lineLimit(1)
      .minimumScaleFactor(0.4)
      .frame(maxWidth: .infinity)
      .accessibilityLabel(word.word)
      .accessibilityHint("Target sound \(word.targetPhone)")
  }

  private var attributed: AttributedString {
    var text = AttributedString(word.word)
    guard highlight, let range = TargetLetters.range(in: word) else { return text }
    let chars = text.characters
    let start = chars.index(chars.startIndex, offsetBy: range.lowerBound)
    let end = chars.index(chars.startIndex, offsetBy: range.upperBound)
    text[start..<end].foregroundColor = Theme.accent
    return text
  }
}

/// One mark per try: filled once recorded, a dash when skipped.
struct TryMarks: View {
  let block: Block

  var body: some View {
    let total = VisitRecord.tries(for: block.kind)
    let kept = block.attempts.filter { $0.status != .retryUnusable }
    HStack(spacing: 10) {
      ForEach(0..<total, id: \.self) { i in
        Group {
          if i < kept.count, kept[i].status == .recorded {
            Circle().fill(Theme.ink)
          } else if i < kept.count {
            Capsule().fill(Theme.faint).frame(height: 3)
          } else {
            Circle().strokeBorder(Theme.ink.opacity(i == kept.count ? 0.6 : 0.2), lineWidth: 1.5)
          }
        }
        .frame(width: 14, height: 14)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Try \(min(kept.count + 1, total)) of \(total)")
  }
}

/// The big tomato button the child taps to talk. Tap again to stop early.
struct RecordButton: View {
  let isRecording: Bool
  let level: Float
  var label = "Record"
  let action: () -> Void
  @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 104
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle()
          .stroke(Theme.accent.opacity(0.35), lineWidth: 6)
          .scaleEffect(isRecording ? 1 + CGFloat(level) * (reduceMotion ? 0 : 0.28) : 1)
          .opacity(isRecording ? 1 : 0)
        Circle().fill(isEnabled ? Theme.accent : Theme.faint)
        Image(systemName: isRecording ? "stop.fill" : "mic.fill")
          .font(.system(size: size * 0.36, weight: .semibold))
          .foregroundStyle(Theme.onAccent)
      }
      .frame(width: size, height: size)
      .contentShape(Circle())
      .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isRecording ? "Cancel recording" : label)
    .accessibilityHint(isRecording ? "" : "Records one try. It stops by itself.")
  }
}

/// A horizontal level bar for the mic check.
struct LevelBar: View {
  let level: Float

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.wash)
        Capsule().fill(Theme.ink).frame(width: geo.size.width * CGFloat(level))
          .opacity(level > 0 ? 1 : 0)
      }
    }
    .frame(height: 12)
    .accessibilityHidden(true)
  }
}

/// The draft notice shown on consent screens until the wording is reviewed.
struct DraftNotice: View {
  let text: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
      Text(text).fixedSize(horizontal: false, vertical: true)
    }
    .font(.footnote.weight(.medium))
    .foregroundStyle(Theme.accent)
    .accessibilityElement(children: .combine)
  }
}
