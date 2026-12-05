import AVFoundation
import SwiftUI

@main
struct CadenceApp: App {
  @State private var app = AppModel.launch()

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(app)
        .tint(Theme.ink)
        .preferredColorScheme(Self.forcedColorScheme)
    }
  }
}

extension CadenceApp {
  /// Screenshot tests can force an appearance without changing the simulator (Debug only).
  static var forcedColorScheme: ColorScheme? {
    #if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("-cadence-dark") { return .dark }
      if arguments.contains("-cadence-light") { return .light }
    #endif
    return nil
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    @Bindable var app = app
    Group {
      if app.profile == nil {
        SetupView()
      } else {
        NavigationStack { HomeView() }
      }
    }
    .background(Theme.paper.ignoresSafeArea())
    .fullScreenCover(item: $app.cover) { cover in
      switch cover {
      case .soundCheck: SoundCheckView()
      case .practice(let soundID): PracticeView(soundID: soundID)
      case .calibration: CalibrationView()
      }
    }
    .task { await app.refreshServiceStatus() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await app.refreshServiceStatus() } }
      if phase == .background {
        app.faceTracker.stop()
        app.speaker.stop()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
      app.speaker.stop()
    }
  }
}
