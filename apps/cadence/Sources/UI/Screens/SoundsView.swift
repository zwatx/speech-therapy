import SwiftUI

/// The catalog: every sound, grouped by where it's made, with the family's sounds on top.
struct SoundsView: View {
  @Environment(AppModel.self) private var app

  private var data: AppData { app.store.data }
  private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

  /// Where in the mouth each sound is made, front to back, with the sound whose side view
  /// stands for the group.
  static let groups: [(title: String, picture: String, ids: [String])] = [
    ("Lips", "p", ["p", "b", "m", "w", "f", "v"]),
    ("Tongue tip", "t", ["t", "d", "n", "l", "th", "voiced-th"]),
    ("Hissy and buzzy", "s", ["s", "z", "sh", "zh", "ch", "j"]),
    ("Back of the mouth", "k", ["k", "g", "ng"]),
    ("More sounds", "r", ["r", "y", "h"]),
  ]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 28) {
          if !data.focusSounds.isEmpty {
            section("Your sounds", ids: data.focusSounds, identifierPrefix: "yours")
          }
          ForEach(Self.groups, id: \.title) { group in
            section(group.title, picture: group.picture, ids: group.ids, identifierPrefix: "sound")
          }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 4)
        .padding(.bottom, 24)
        .page()
      }
      .background(AmbientBackground(intensity: 0.6))
      .scrollEdgeEffectStyle(.soft, for: .top)
      .navigationTitle("Sounds")
      .navigationDestination(for: String.self) { SoundDetailView(soundID: $0) }
    }
  }

  private func section(
    _ title: String, picture: String? = nil, ids: [String], identifierPrefix: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        if let picture {
          // A tiny side view of where the group's sounds are made.
          MouthDiagram(placement: .forSound(picture), progress: 1)
            .frame(width: 36, height: 30)
            .accessibilityHidden(true)
        }
        Text(title)
          .font(.serif(.title3))
          .accessibilityAddTraits(.isHeader)
      }
      LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
        ForEach(ids, id: \.self) { id in
          if let sound = Sounds.sound(id: id) {
            NavigationLink(value: id) {
              SoundCell(
                sound: sound, progress: SoundProgress(soundID: id, attempts: data.attempts),
                isYours: data.focusSounds.contains(id))
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityIdentifier("\(identifierPrefix).\(id)")
          }
        }
      }
    }
    .padding(.top, 14)
    .ruled()
  }
}

/// One sound in the catalog: its letters, its example word, and a ring once a recent try
/// was clear. The family's sounds are filled.
struct SoundCell: View {
  let sound: Sound
  let progress: SoundProgress
  let isYours: Bool

  var body: some View {
    VStack(spacing: 6) {
      ZStack {
        if progress.recentClear > 0, let rate = progress.recentClearRate {
          ProgressRing(value: rate, lineWidth: 3).frame(width: 62, height: 62)
        }
        SoundBubble(sound: sound, size: 52, filled: isYours)
      }
      .frame(width: 62, height: 62)
      Text(sound.example)
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(sound.title), as in \(sound.example)")
    .accessibilityValue(progress.totalTries > 0 ? progress.summary : (isYours ? "In your sounds" : ""))
    .accessibilityAddTraits(.isButton)
  }
}

/// Choose a sound (from the sound check when the service is down).
struct SoundPickerView: View {
  let exclude: Set<String>
  let pick: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  private let columns = [GridItem(.adaptive(minimum: 88), spacing: 12)]

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVGrid(columns: columns, spacing: 16) {
          ForEach(Sounds.all.filter { !exclude.contains($0.id) }) { sound in
            Button {
              pick(sound.id)
              dismiss()
            } label: {
              VStack(spacing: 8) {
                SoundBubble(sound: sound, size: 64)
                Text(sound.name).font(.headline).foregroundStyle(Theme.ink)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 8)
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(sound.title)
            .accessibilityIdentifier("pick.\(sound.id)")
          }
        }
        .padding(Theme.gutter)
      }
      .navigationTitle("Choose a sound")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") { dismiss() }
        }
      }
    }
  }
}
