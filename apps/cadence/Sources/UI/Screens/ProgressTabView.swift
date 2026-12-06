import SwiftUI

/// Progress: totals, a practice calendar, each sound's recent tries, and past sound checks.
struct ProgressTabView: View {
  @Environment(AppModel.self) private var app

  private var data: AppData { app.store.data }
  /// Sounds with any stored try, most recently practiced first.
  private var practiced: [String] {
    var seen: [String] = []
    for attempt in data.attempts.sorted(by: { $0.date > $1.date })
    where !seen.contains(attempt.soundID) {
      seen.append(attempt.soundID)
    }
    return seen
  }

  var body: some View {
    NavigationStack {
      Group {
        if data.attempts.isEmpty && data.checks.isEmpty {
          VStack(spacing: 24) {
            // Twelve small bubbles, four to a row: about 96 pt tall.
            CheckSoundsCloud(bubbleSize: 26, spacing: 6, maxWidth: 26 * 4 + 6 * 3)
            Text("Nothing here yet")
              .font(.serif(.title2))
              .accessibilityAddTraits(.isHeader)
            Button("Start sound check") { app.cover = .soundCheck(skipIntro: false) }
              .buttonStyle(.primary)
              .accessibilityIdentifier("progress.start")
          }
          .padding(.horizontal, Theme.gutter)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .page()
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              totals
              PracticeCalendar(attempts: data.attempts)
                .padding(.vertical, 20)
                .ruled()
              if !practiced.isEmpty { sounds }
              if !data.checks.isEmpty { checks }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 24)
            .page()
          }
        }
      }
      .background(AmbientBackground(intensity: 0.6))
      .scrollEdgeEffectStyle(.soft, for: .top)
      .navigationTitle("Progress")
      .navigationDestination(for: String.self) { SoundDetailView(soundID: $0) }
    }
  }

  // MARK: Sections

  private var totals: some View {
    let clear = data.attempts.filter { $0.verdict == .correct }.count
    let days = Set(data.attempts.map { Calendar.current.startOfDay(for: $0.date) }).count
    return HStack(spacing: 0) {
      stat("\(data.attempts.count)", data.attempts.count == 1 ? "try" : "tries", Theme.ink)
      Rectangle().fill(Theme.hairline).frame(width: 1, height: 44)
      stat("\(clear)", "clear", Theme.clear)
      Rectangle().fill(Theme.hairline).frame(width: 1, height: 44)
      stat("\(days)", days == 1 ? "day" : "days", Theme.ink)
    }
    .padding(.vertical, 16)
  }

  private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
    VStack(spacing: 2) {
      Text(value)
        .font(.system(.largeTitle, design: .serif))
        .foregroundStyle(color)
        .monospacedDigit()
        .contentTransition(.numericText())
      Text(label)
        .font(.subheadline)
        .foregroundStyle(Theme.muted)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
  }

  private var sounds: some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionTitle("By sound").padding(.bottom, 6)
      ForEach(practiced, id: \.self) { id in
        if let sound = Sounds.sound(id: id) {
          let p = SoundProgress(soundID: id, attempts: data.attempts)
          NavigationLink(value: id) {
            HStack(spacing: 14) {
              SoundBubble(sound: sound, size: 44)
              VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                  Text(sound.example).font(.serif(.headline))
                  Spacer(minLength: 8)
                  Text(p.parentSummary)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                }
                VerdictDots(verdicts: p.recent, withoutFeedback: p.withoutFeedback)
              }
              Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.faint)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(sound.title)
          .accessibilityValue(p.parentSummary)
          .accessibilityAddTraits(.isButton)
        }
      }
    }
    .padding(.vertical, 20)
    .ruled()
  }

  private var checks: some View {
    VStack(alignment: .leading, spacing: 18) {
      SectionTitle("Sound checks")
      ForEach(data.checks.sorted { $0.date > $1.date }.prefix(3)) { check in
        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .firstTextBaseline) {
            Text(check.date, format: .dateTime.month(.wide).day())
              .font(.serif(.headline))
            Spacer()
            Text("\(check.clearItems.count) of \(check.items.count) clear")
              .font(.subheadline)
              .foregroundStyle(Theme.muted)
          }
          CheckLetters(check: check)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .padding(.vertical, 20)
    .ruled()
  }
}

/// The weeks since the first try (up to five), one square per day, darker on days with more
/// tries.
struct PracticeCalendar: View {
  let attempts: [Attempt]
  static let maxWeeks = 5

  /// The first day of the week containing `date`, by the person's calendar.
  static func weekStart(of date: Date, calendar: Calendar = .current) -> Date {
    let day = calendar.startOfDay(for: date)
    let weekday = calendar.component(.weekday, from: day) - calendar.firstWeekday
    return calendar.date(byAdding: .day, value: -((weekday + 7) % 7), to: day) ?? day
  }

  /// Calendar weeks from the first try's week through this one, from 1 to `maxWeeks`.
  static func weeks(attempts: [Attempt], now: Date = .now, calendar: Calendar = .current) -> Int {
    guard let first = attempts.map(\.date).min() else { return 1 }
    let days =
      calendar.dateComponents(
        [.day], from: weekStart(of: first, calendar: calendar),
        to: weekStart(of: now, calendar: calendar)
      ).day ?? 0
    return min(max(days / 7 + 1, 1), maxWeeks)
  }

  var body: some View {
    let calendar = Calendar.current
    let counts = Dictionary(grouping: attempts) { calendar.startOfDay(for: $0.date) }
      .mapValues(\.count)
    let today = calendar.startOfDay(for: .now)
    let weeks = Self.weeks(attempts: attempts)
    let thisWeekStart = Self.weekStart(of: today, calendar: calendar)
    let start = calendar.date(byAdding: .day, value: -7 * (weeks - 1), to: thisWeekStart) ?? today
    let practicedDays = counts.count

    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        SectionTitle("Practice days")
        Text(practicedDays == 1 ? "1 day so far" : "\(practicedDays) days so far")
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .fixedSize()
      }
      Grid(horizontalSpacing: 6, verticalSpacing: 6) {
        GridRow {
          ForEach(0..<7, id: \.self) { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: start) ?? start
            Text(day.formatted(.dateTime.weekday(.narrow)))
              .font(.caption2)
              .foregroundStyle(Theme.muted)
              .frame(maxWidth: .infinity)
          }
        }
        ForEach(0..<weeks, id: \.self) { week in
          GridRow {
            ForEach(0..<7, id: \.self) { offset in
              let day =
                calendar.date(byAdding: .day, value: week * 7 + offset, to: start) ?? start
              cell(count: counts[day] ?? 0, isToday: day == today, isFuture: day > today)
            }
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      "Practiced on \(practicedDays == 1 ? "1 day" : "\(practicedDays) days") so far")
  }

  private func cell(count: Int, isToday: Bool, isFuture: Bool) -> some View {
    RoundedRectangle(cornerRadius: 6, style: .continuous)
      .fill(isFuture ? Color.clear : fill(count))
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(isToday ? Theme.ink : .clear, lineWidth: 1.5)
      )
      .aspectRatio(1, contentMode: .fit)
      .frame(maxWidth: .infinity)
  }

  private func fill(_ count: Int) -> Color {
    switch count {
    case 0: Theme.wash
    case 1...5: Theme.accent.opacity(0.35)
    case 6...15: Theme.accent.opacity(0.65)
    default: Theme.accent
    }
  }
}

/// The most recent tries for a sound, oldest on the left. Shape and color tell them apart:
/// filled green for clear, an ochre ring to try again, a dashed ring for not clear yet.
struct VerdictDots: View {
  let verdicts: [Verdict]  // newest first
  var withoutFeedback = 0

  var body: some View {
    HStack(spacing: 5) {
      ForEach(Array(verdicts.reversed().enumerated()), id: \.offset) { _, verdict in
        Group {
          switch verdict {
          case .correct: Circle().fill(Theme.clear)
          case .unsure:
            Circle().strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
          default: Circle().strokeBorder(Theme.again, lineWidth: 2.5)
          }
        }
        .frame(width: 10, height: 10)
      }
      if verdicts.isEmpty, withoutFeedback > 0 {
        Text("No feedback yet").font(.caption).foregroundStyle(Theme.faint)
      }
    }
    .accessibilityHidden(true)
  }
}

/// A sound check as its twelve sounds: clear ones in green.
struct CheckLetters: View {
  let check: SoundCheckRecord

  var body: some View {
    FlowLayout(spacing: 6, lineSpacing: 6) {
      ForEach(check.items, id: \.soundID) { item in
        if let sound = Sounds.sound(id: item.soundID) {
          SoundBubble(
            sound: sound, size: 30, color: item.finding == .clear ? Theme.clear : Theme.faint,
            filled: item.finding == .clear)
        }
      }
    }
  }
}
