import SwiftUI

/// Choose a sound to add to "Your sounds".
struct SoundPickerView: View {
  let exclude: Set<String>
  let pick: (String) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        ForEach(Sounds.all.filter { !exclude.contains($0.id) }) { sound in
          Button {
            pick(sound.id)
            dismiss()
          } label: {
            HStack(spacing: 16) {
              SoundMark(sound: sound, style: .title)
                .frame(minWidth: 40)
              VStack(alignment: .leading, spacing: 2) {
                Text(sound.title).font(.headline).foregroundStyle(Theme.ink)
                Text("as in “\(sound.example)”")
                  .font(.subheadline)
                  .foregroundStyle(Theme.muted)
              }
            }
            .padding(.vertical, 4)
          }
          .listRowBackground(Theme.paper)
          .accessibilityIdentifier("pick.\(sound.id)")
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(Theme.paper)
      .navigationTitle("Add a sound")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
  }
}

/// Profile, mirror calibration, about, and (hidden) developer settings. Plain paper rows,
/// like the rest of the app.
struct SettingsView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var age: Int?
  @State private var showingDeveloper = false
  @State private var confirmErase = false
  @State private var eraseFailed = false
  @State private var erased = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          section("Who’s practicing") {
            VStack(alignment: .leading, spacing: 8) {
              TextField("First name (optional)", text: $name)
                .font(.title3)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .padding(.vertical, 8)
              Hairline()
            }
            AgePicker(age: $age).padding(.top, 14)
          }

          section("Mouth mirror") {
            if app.faceTracker.isSupported {
              Text(mirrorStatus).foregroundStyle(Theme.muted)
              Button(app.store.data.mouthCalibration == nil ? "Set up the mirror" : "Set it up again") {
                app.pendingCover = .calibration
                dismiss()
              }
              .buttonStyle(.quiet)
              Text(
                "A 15-second setup learns how wide your child’s mouth opens, rounds and smiles, so the mirror shows their own range. Only those few numbers are kept, on this iPhone. Camera images are never saved."
              )
              .font(.footnote)
              .foregroundStyle(Theme.muted)
            } else {
              Text("The mouth mirror needs an iPhone with Face ID.").foregroundStyle(Theme.muted)
            }
          }

          section("Feedback") {
            HStack {
              Text("Listening service")
              Spacer()
              Text(statusText).foregroundStyle(Theme.muted)
            }
          }

          section("About") {
            Text(
              "Cadence is practice support for speech sounds, not a diagnosis or treatment. Its listening is still learning and can be wrong, especially when it says a sound needs another try. If you’re worried about your child’s speech, talk with a speech-language pathologist."
            )
            Text(
              "Practice history stays on this iPhone. Recordings go only to the feedback service you use, and are deleted from the phone after each session."
            )
            .padding(.top, 8)
            NavigationLink("Word list and licenses") { LicensesView() }
              .buttonStyle(.quiet)
          }

          section("Erase") {
            Button("Erase all practice data", role: .destructive) { confirmErase = true }
              .buttonStyle(QuietButtonStyle(color: Theme.accent))
          }

          Text(versionText)
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 1.5) { showingDeveloper = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Developer settings") { showingDeveloper = true }
            .padding(.top, 32)
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 24)
        .page()
      }
      .background(Theme.paper.ignoresSafeArea())
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(Theme.paper, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .navigationDestination(isPresented: $showingDeveloper) { DeveloperSettingsView() }
      .confirmationDialog(
        "Erase all practice data?", isPresented: $confirmErase, titleVisibility: .visible
      ) {
        Button("Erase everything", role: .destructive) {
          do {
            try app.store.eraseEverything()
            erased = true
            dismiss()
          } catch {
            eraseFailed = true
          }
        }
      } message: {
        Text("This removes the profile, sound checks and every saved try from this iPhone.")
      }
      .alert("Couldn’t erase all practice data. Please try again.", isPresented: $eraseFailed) {}
      .onAppear {
        name = app.profile?.name ?? ""
        age = app.profile?.age
      }
      // Swiping the sheet away keeps edits too.
      .onDisappear(perform: saveProfile)
    }
  }

  private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 10) {
      Text(title)
        .font(.serif(.title3, weight: .medium))
        .accessibilityAddTraits(.isHeader)
      content()
    }
    .padding(.top, 32)
  }

  private var mirrorStatus: String {
    guard let calibration = app.store.data.mouthCalibration else { return "Not set up yet." }
    return "Set up on \(calibration.date.formatted(.dateTime.month(.wide).day()))."
  }

  private var statusText: String {
    switch app.serviceStatus {
    case .checking: "Checking…"
    case .available: "On"
    case .unavailable: "Off right now"
    }
  }

  private var versionText: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
    return "Cadence \(version)"
  }

  private func saveProfile() {
    guard !erased, let age, app.profile != nil else { return }
    let profile = Profile(name: name, age: age)
    if profile != app.profile { app.store.saveProfile(profile) }
  }
}

struct LicensesView: View {
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text(
          "Practice words use pronunciations from the CMU Pronouncing Dictionary (US English), \(WordLibrary.entries.count) sound-and-position entries."
        )
        Text(PracticeVocabulary.license)
          .font(.footnote.monospaced())
          .foregroundStyle(Theme.muted)
      }
      .padding(Theme.gutter)
    }
    .background(Theme.paper)
    .navigationTitle("Licenses")
  }
}

/// Hidden: where the feedback service lives. Reached by long-pressing the version line.
struct DeveloperSettingsView: View {
  @Environment(AppModel.self) private var app
  @State private var address = ""
  @State private var invalid = false

  var body: some View {
    Form {
      Section {
        TextField("http://127.0.0.1:8765", text: $address)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("developer.address")
        Button("Save and check") {
          guard let url = AnalysisEndpoint.parse(address) else {
            invalid = true
            return
          }
          invalid = false
          app.setServiceBaseURL(url)
        }
        Button("Use the default") {
          address = AnalysisEndpoint.defaultBaseURL.absoluteString
          app.setServiceBaseURL(nil)
        }
      } header: {
        Text("Feedback service")
      } footer: {
        if invalid {
          Text("Use an address on this iPhone or your local network, like 192.168.1.20:8765.")
            .foregroundStyle(Theme.accent)
        }
      }
      Section("Status") {
        switch app.serviceStatus {
        case .checking: Text("Checking…")
        case .available(let version): Text("Answering · model \(version ?? "unknown")")
        case .unavailable: Text("Not answering")
        }
        Button("Check again") { Task { await app.refreshServiceStatus() } }
      }
    }
    .textCase(nil)
    .scrollContentBackground(.hidden)
    .background(Theme.paper)
    .navigationTitle("Developer")
    .onAppear { address = app.serviceBaseURL.absoluteString }
  }
}
