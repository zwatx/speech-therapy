import SwiftUI

/// First run, for the grown-up: who's practicing, then straight into the sound check.
struct SetupView: View {
  @Environment(AppModel.self) private var app
  @State private var name = ""
  @State private var age: Int?
  @FocusState private var nameFocused: Bool

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text("Cadence")
          .font(.system(.largeTitle, design: .serif).weight(.medium))
          .foregroundStyle(Theme.ink)
          .accessibilityAddTraits(.isHeader)
          .padding(.top, 48)
        Text("Speech-sound practice for kids, a few minutes at a time.")
          .font(.title3)
          .foregroundStyle(Theme.muted)
          .padding(.top, 8)

        Text("Who’s practicing?")
          .font(.serif(.title2))
          .foregroundStyle(Theme.ink)
          .accessibilityAddTraits(.isHeader)
          .padding(.top, 48)

        VStack(alignment: .leading, spacing: 8) {
          TextField("First name (optional)", text: $name)
            .font(.title3)
            .textContentType(.givenName)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($nameFocused)
            .padding(.vertical, 10)
            .accessibilityIdentifier("setup.name")
          Hairline()
        }
        .padding(.top, 16)

        Text("Age")
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .padding(.top, 28)
        AgePicker(age: $age)
          .padding(.top, 10)

        Text("Next: a two-minute sound check to find the sounds worth practicing.")
        .font(.body)
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 40)
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 24)
      .page()
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Theme.paper.ignoresSafeArea())
    .safeAreaInset(edge: .bottom) { actions }
  }

  private var actions: some View {
    VStack(spacing: 4) {
      Button("Start the sound check") { save(thenCheck: true) }
        .buttonStyle(.primary)
        .disabled(age == nil)
        .accessibilityIdentifier("setup.start")
      Button("Skip and choose a sound") { save(thenCheck: false) }
        .buttonStyle(.quiet)
        .disabled(age == nil)
      if age == nil {
        Text("Choose an age to continue.")
          .font(.footnote)
          .foregroundStyle(Theme.muted)
      }
      ParentNote()
        .padding(.top, 8)
    }
    .padding(.horizontal, Theme.gutter)
    .padding(.top, 12)
    .padding(.bottom, 8)
    .page()
    .background(Theme.paper.opacity(0.96).ignoresSafeArea())
  }

  private func save(thenCheck: Bool) {
    guard let age else { return }
    nameFocused = false
    app.store.saveProfile(Profile(name: name, age: age))
    if thenCheck { app.cover = .soundCheck } else { app.pickerRequested = true }
  }
}

/// Ages 6 to 12 as a row of round choices; wraps onto two rows at large text sizes.
struct AgePicker: View {
  @Binding var age: Int?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 0) {
        ForEach(Array(Profile.ages), id: \.self) { choice($0).frame(maxWidth: .infinity) }
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
        ForEach(Array(Profile.ages), id: \.self) { choice($0) }
      }
    }
    .sensoryFeedback(.selection, trigger: age)
  }

  private func choice(_ value: Int) -> some View {
    Button {
      age = value
    } label: {
      Text("\(value)")
        .font(.serif(.title3, weight: age == value ? .semibold : .regular))
        .monospacedDigit()
        .padding(8)
        .frame(minWidth: 44, minHeight: 44)
        .foregroundStyle(age == value ? Theme.paper : Theme.ink)
        .background(Circle().fill(age == value ? Theme.ink : Color.clear))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(value) years old")
    .accessibilityAddTraits(age == value ? .isSelected : [])
    .accessibilityIdentifier("age.\(value)")
  }
}

/// The quiet parent-facing note.
struct ParentNote: View {
  var alignment: TextAlignment = .center

  var body: some View {
    Text(
      "Cadence is practice, not a diagnosis, and its listening is still learning, so it can be wrong. If you’re worried about your child’s speech, talk with a speech-language pathologist. Practice history stays on this iPhone."
    )
    .font(.footnote)
    .foregroundStyle(Theme.muted)
    .multilineTextAlignment(alignment)
    .fixedSize(horizontal: false, vertical: true)
  }
}

#Preview {
  SetupView().environment(AppModel(store: .inMemory()))
}
