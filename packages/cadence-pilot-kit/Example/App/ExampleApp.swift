import CadencePilotKit
import SwiftUI

/// A stand-in for the Cadence app: a settings-style screen with an adult-gated
/// "Research pilot" entry that presents `PilotKitView` full screen.
///
/// Launch arguments (UI tests and demos):
///   -pilot-demo        open the kit at once, with synthetic audio and a fresh, temporary store
///   -pilot-share-ok    replace the share sheet with an immediate "handed off"
///   -pilot-dark        dark appearance
@main
struct ExampleApp: App {
  var body: some Scene {
    WindowGroup { RootView() }
  }
}

struct RootView: View {
  private let arguments = ProcessInfo.processInfo.arguments
  @State private var showPilot = ProcessInfo.processInfo.arguments.contains("-pilot-demo")
  @State private var holdProgress = false
  @State private var lastResult = "No pilot run yet."

  var body: some View {
    NavigationStack {
      List {
        Section {
          Label("Research pilot", systemImage: "waveform")
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            // Adult gate: a deliberate two-second hold, not a tap a child would make by accident.
            .onLongPressGesture(minimumDuration: 2) { showPilot = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Touch and hold for two seconds. For adults running the study.")
            .accessibilityAction { showPilot = true }
        } footer: {
          Text("Touch and hold to open. For the adult running the study.")
        }
        Section("Last result") { Text(lastResult) }
      }
      .navigationTitle("Settings")
    }
    .fullScreenCover(isPresented: $showPilot) {
      PilotKitView(configuration: configuration) { result in
        lastResult = String(describing: result)
        showPilot = false
      }
    }
    .preferredColorScheme(arguments.contains("-pilot-dark") ? .dark : nil)
  }

  private var configuration: PilotKitConfiguration {
    guard arguments.contains("-pilot-demo") else { return PilotKitConfiguration() }
    let root = FileManager.default.temporaryDirectory.appending(path: "pilot-demo-\(UUID().uuidString)")
    // Mic check, then the first word: one silent take that is re-asked, then speech.
    let script: [SyntheticCapture.Take] = [.speech, .speech, .silence, .speech]
    return PilotKitConfiguration(
      storeRoot: root,
      appBuild: "1.0 (demo)",
      audio: .synthetic(script),
      share: arguments.contains("-pilot-share-ok") ? .custom({ _ in true }) : .systemSheet,
      now: { Date(timeIntervalSince1970: 1_796_914_800) })  // 2026-12-10, fixed for screenshots
  }
}
