import AVFoundation
import SwiftUI
import UIKit

@main
struct CadenceApp: App {
  @State private var app = AppModel.launch()

  init() {
    Self.useSerifNavigationTitles()
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(app)
        .tint(Theme.accent)
        .preferredColorScheme(Self.forcedColorScheme)
    }
  }
}

extension CadenceApp {
  /// Navigation titles in New York, like the rest of the app's headings.
  static func useSerifNavigationTitles() {
    func serif(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
      let base = UIFont.preferredFont(forTextStyle: style)
      let weighted = base.fontDescriptor.addingAttributes([
        .traits: [UIFontDescriptor.TraitKey.weight: weight]
      ])
      let descriptor = weighted.withDesign(.serif) ?? weighted
      return UIFont(descriptor: descriptor, size: 0)
    }
    // A transparent bar keeps iOS 26's soft scroll-edge fade instead of a hard-edged,
    // opaque bar that cuts content off under the title.
    let look = UINavigationBarAppearance()
    look.configureWithTransparentBackground()
    look.largeTitleTextAttributes = [.font: serif(.largeTitle, .medium)]
    look.titleTextAttributes = [.font: serif(.headline, .semibold)]
    let bar = UINavigationBar.appearance()
    bar.standardAppearance = look
    bar.scrollEdgeAppearance = look
    bar.compactAppearance = look
  }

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
        OnboardingView()
      } else {
        MainTabView()
      }
    }
    .fullScreenCover(item: $app.cover) { cover in
      switch cover {
      case .soundCheck(let skipIntro): SoundCheckView(skipIntro: skipIntro)
      case .practice(let soundID): PracticeView(soundID: soundID)
      case .calibration: CalibrationView()
      }
    }
    .task { await app.refreshServiceStatus() }
    .onChange(of: scenePhase) { _, phase in
      app.grownUp.scenePhaseChanged(to: phase)
      if phase == .active {
        Task { await app.refreshServiceStatus() }
        app.faceTracker.resumeAfterInterruption()
      }
      if phase == .background {
        app.faceTracker.stop()
        app.speaker.stop()
      }
    }
    .alert(
      "Saved practice couldn’t be read",
      isPresented: Binding(
        get: { app.store.foundUnreadableData }, set: { if !$0 { app.store.acknowledgeUnreadableData() } })
    ) {
      Button("OK") { app.store.acknowledgeUnreadableData() }
    } message: {
      Text("Cadence is starting fresh. The old file is kept on this iPhone.")
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
      app.speaker.stop()
    }
  }
}
