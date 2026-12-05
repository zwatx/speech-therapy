import AVFoundation
import SwiftUI

/// Settings, in the app's own style: who's practicing, then plain ruled sections.
struct SettingsView: View {
  @Environment(AppModel.self) private var app
  @AppStorage(Preferences.holdToTalkKey) private var holdToTalk = true
  @AppStorage(Preferences.speakResultsKey) private var speakResults = false
  @AppStorage(Preferences.speechRateKey) private var speechRate = Preferences.defaultSpeechRate
  @AppStorage(Preferences.voiceKey) private var voiceID = ""
  @State private var editingProfile = false
  @State private var confirmErase = false
  @State private var eraseFailed = false
  @State private var showingDeveloper = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          profile

          section("Practice") {
            row("Microphone") {
              Picker("Microphone", selection: $holdToTalk) {
                Text("Hold").tag(true)
                Text("Tap").tag(false)
              }
              .pickerStyle(.segmented)
              .frame(width: 150)
            }
            Hairline()
            Toggle(isOn: $speakResults) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Say results out loud")
                Text("For children still learning to read")
                  .font(.footnote)
                  .foregroundStyle(Theme.muted)
              }
            }
            .tint(Theme.accent)
            .padding(.vertical, 12)
          }

          section("Example voice") {
            NavigationLink {
              VoicePickerView()
            } label: {
              row("Voice") {
                Text(voiceID.isEmpty ? "Cadence" : WordSpeaker.voice(identifier: voiceID)?.name ?? "Cadence")
                  .foregroundStyle(Theme.muted)
                chevron
              }
            }
            .buttonStyle(.plain)
            Hairline()
            row("Speed") {
              Picker("Speed", selection: speedBinding) {
                Text("Slow").tag(0.36)
                Text("Normal").tag(0.45)
                Text("Fast").tag(0.52)
              }
              .pickerStyle(.segmented)
              .frame(width: 210)
            }
          }

          if app.faceTracker.isSupported {
            section("Mouth mirror") {
              Button {
                app.cover = .calibration
              } label: {
                row(app.store.data.mouthCalibration == nil ? "Set up the mirror" : "Set it up again") {
                  if let date = app.store.data.mouthCalibration?.date {
                    Text(date, format: .dateTime.month(.abbreviated).day())
                      .foregroundStyle(Theme.muted)
                  }
                  chevron
                }
              }
              .buttonStyle(.plain)
            }
          }

          section("Feedback") {
            row("Listening service") {
              Circle().fill(statusColor).frame(width: 8, height: 8)
              Text(statusText).foregroundStyle(Theme.muted)
            }
          }

          section("About") {
            NavigationLink {
              AboutView()
            } label: {
              row("About Cadence") { chevron }
            }
            .buttonStyle(.plain)
            Hairline()
            NavigationLink {
              LicensesView()
            } label: {
              row("Word list and licenses") { chevron }
            }
            .buttonStyle(.plain)
            Hairline()
            Button {
              confirmErase = true
            } label: {
              row("Erase all practice data", color: Theme.accent) { EmptyView() }
            }
            .buttonStyle(.plain)
          }

          Text(versionText)
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 1.5) { showingDeveloper = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Developer settings") { showingDeveloper = true }
            .padding(.top, 28)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 24)
        .page()
      }
      .background(AmbientBackground())
      .scrollEdgeEffectStyle(.soft, for: .top)
      .navigationTitle("Settings")
      .navigationDestination(isPresented: $showingDeveloper) { DeveloperSettingsView() }
      .sheet(isPresented: $editingProfile) { ProfileEditor() }
      .confirmationDialog(
        "Erase all practice data?", isPresented: $confirmErase, titleVisibility: .visible
      ) {
        Button("Erase everything", role: .destructive) {
          do {
            try app.store.eraseEverything()
          } catch {
            eraseFailed = true
          }
        }
      } message: {
        Text("This removes the profile, sound checks and every saved try from this iPhone.")
      }
      .alert("Couldn’t erase all practice data. Please try again.", isPresented: $eraseFailed) {}
    }
  }

  // MARK: Parts

  private var profile: some View {
    Button {
      editingProfile = true
    } label: {
      HStack(spacing: 16) {
        Text(initial)
          .font(.system(size: 30, design: .serif))
          .foregroundStyle(Theme.accent)
          .frame(width: 64, height: 64)
          .background(Circle().fill(Theme.accentWash))
        VStack(alignment: .leading, spacing: 2) {
          Text(app.profile?.displayName ?? "Your child")
            .font(.serif(.title2))
          Text("Age \(app.profile?.age ?? 8)")
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
        }
        Spacer()
        Text("Edit")
          .font(.body.weight(.medium))
          .foregroundStyle(Theme.accent)
      }
      .padding(.vertical, 12)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(app.profile?.displayName ?? "Your child"), age \(app.profile?.age ?? 8)")
    .accessibilityHint("Edit name and age")
    .accessibilityIdentifier("settings.profile")
  }

  private var initial: String {
    app.profile?.displayName?.first.map { String($0).uppercased() } ?? "?"
  }

  private var chevron: some View {
    Image(systemName: "chevron.right")
      .font(.footnote.weight(.semibold))
      .foregroundStyle(Theme.faint)
      .accessibilityHidden(true)
  }

  private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .font(.serif(.title3))
        .accessibilityAddTraits(.isHeader)
        .padding(.bottom, 4)
      content()
    }
    .padding(.top, 18)
    .padding(.bottom, 6)
    .ruled()
    .padding(.top, 10)
  }

  private func row<Trailing: View>(
    _ title: String, color: Color = Theme.ink, @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    HStack(spacing: 10) {
      Text(title).foregroundStyle(color)
      Spacer(minLength: 12)
      trailing()
    }
    .frame(minHeight: 48)
    .contentShape(Rectangle())
  }

  /// Snaps an older free-form speed to the nearest of the three choices.
  private var speedBinding: Binding<Double> {
    Binding(
      get: { [0.36, 0.45, 0.52].min { abs($0 - speechRate) < abs($1 - speechRate) } ?? 0.45 },
      set: {
        speechRate = $0
        app.speaker.say("rabbit")
      })
  }

  private var statusText: String {
    switch app.serviceStatus {
    case .checking: "Checking…"
    case .available: "On"
    case .unavailable: "Off"
    }
  }

  private var statusColor: Color {
    switch app.serviceStatus {
    case .checking: Theme.faint
    case .available: Theme.clear
    case .unavailable: Theme.again
    }
  }

  private var versionText: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
    return "Cadence \(version)"
  }
}

/// Edit name and age with the same large field and dial as first run.
struct ProfileEditor: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var age = 8

  var body: some View {
    NavigationStack {
      VStack(spacing: 28) {
        TextField("First name", text: $name)
          .font(.system(size: 28, design: .serif))
          .multilineTextAlignment(.center)
          .textContentType(.givenName)
          .textInputAutocapitalization(.words)
          .autocorrectionDisabled()
          .padding(.horizontal, 24)
          .frame(height: 64)
          .background(Capsule().fill(Theme.wash))
          .padding(.horizontal, Theme.gutter)
          .accessibilityIdentifier("settings.name")
        VStack(spacing: 6) {
          Text("Age").font(.subheadline).foregroundStyle(Theme.muted)
          AgeDial(age: $age)
        }
        Spacer()
      }
      .padding(.top, 24)
      .background(Theme.paper.ignoresSafeArea())
      .navigationTitle("Who’s practicing")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", systemImage: "checkmark") {
            app.store.saveProfile(Profile(name: name, age: age))
            dismiss()
          }
          .accessibilityIdentifier("settings.save")
        }
      }
      .onAppear {
        name = app.profile?.name ?? ""
        age = app.profile?.age ?? 8
      }
    }
    .presentationDetents([.medium])
  }
}

/// Pick the voice used for examples. Premium and Enhanced voices sound far more natural.
struct VoicePickerView: View {
  @Environment(AppModel.self) private var app
  @AppStorage(Preferences.voiceKey) private var voiceID = ""
  private let voices = WordSpeaker.englishVoices()

  var body: some View {
    List {
      Section {
        row(title: "Cadence", detail: "Natural recordings of every practice word", id: "")
      } footer: {
        Text("Other phrases use the most natural voice on this iPhone.")
      }
      ForEach(qualities, id: \.self) { quality in
        Section(title(for: quality)) {
          ForEach(voices.filter { $0.quality == quality }, id: \.identifier) { voice in
            row(title: voice.name, detail: region(voice.language), id: voice.identifier)
          }
        }
      }
      Section {
      } footer: {
        Text(
          "For the most natural voices, download a Premium voice in the Settings app: Accessibility › Read & Speak › Voices › English."
        )
      }
    }
    .scrollContentBackground(.hidden)
    .background(Theme.paper)
    .navigationTitle("Voice")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var qualities: [AVSpeechSynthesisVoiceQuality] {
    [.premium, .enhanced, .default].filter { q in voices.contains { $0.quality == q } }
  }

  private func title(for quality: AVSpeechSynthesisVoiceQuality) -> String {
    switch quality {
    case .premium: "Premium"
    case .enhanced: "Enhanced"
    default: "Standard"
    }
  }

  private func region(_ language: String) -> String {
    Locale.current.localizedString(forIdentifier: language) ?? language
  }

  private func row(title: String, detail: String?, id: String) -> some View {
    Button {
      voiceID = id
      // Cadence's voice speaks practice words; a system voice previews a full phrase.
      app.speaker.say(id.isEmpty ? "rabbit" : "Let’s practice. Rabbit.", voiceIdentifier: id)
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).foregroundStyle(Theme.ink)
          if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted) }
        }
        Spacer()
        if voiceID == id {
          Image(systemName: "checkmark").foregroundStyle(Theme.accent).fontWeight(.semibold)
        }
      }
    }
  }
}

struct AboutView: View {
  var body: some View {
    List {
      Section {
        Label("Practice support, not a diagnosis or treatment", systemImage: "heart.text.square")
        Label("Still learning to listen, so it can be wrong", systemImage: "ear")
        Label("Only says “clear” when it’s sure", systemImage: "checkmark.seal")
      }
      Section("Privacy") {
        Label("Practice history stays on this iPhone", systemImage: "lock.iphone")
        Label("Recordings go only to your feedback service and are deleted from this iPhone after each session", systemImage: "trash.slash")
        Label("Camera images are never saved", systemImage: "camera.metering.none")
      }
      Section {
        Text("If you’re worried about your child’s speech, talk with a speech-language pathologist.")
          .foregroundStyle(Theme.muted)
      }
    }
    .scrollContentBackground(.hidden)
    .background(Theme.paper)
    .navigationTitle("About")
    .navigationBarTitleDisplayMode(.inline)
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
        Text(
          "Practice words are spoken with Kokoro-82M (hexgrad, Apache License 2.0), rendered ahead of time from each word's dictionary pronunciation."
        )
      }
      .padding(Theme.gutter)
    }
    .background(Theme.paper)
    .navigationTitle("Licenses")
    .navigationBarTitleDisplayMode(.inline)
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
            .foregroundStyle(Theme.again)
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
    .scrollContentBackground(.hidden)
    .background(Theme.paper)
    .navigationTitle("Developer")
    .onAppear { address = app.serviceBaseURL.absoluteString }
  }
}
