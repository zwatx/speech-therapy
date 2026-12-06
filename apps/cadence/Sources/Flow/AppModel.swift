import Foundation
import SwiftUI

/// The main app's tabs.
enum AppTab: Hashable {
  case today, sounds, progress, settings
}

/// Whether the feedback service is answering right now.
enum ServiceStatus: Equatable {
  case checking
  case available(modelVersion: String?)
  case unavailable
}

/// Long-lived dependencies and app-wide state.
@Observable
final class AppModel {
  enum Cover: Identifiable, Equatable {
    /// From first-run setup, whose last page already explains the check, the intro is skipped.
    case soundCheck(skipIntro: Bool)
    case practice(soundID: String)
    case calibration

    var id: String {
      switch self {
      case .soundCheck: "check"
      case .practice(let id): "practice-\(id)"
      case .calibration: "calibration"
      }
    }
  }

  let store: AppStore
  let faceTracker: FaceTracker
  let speaker = WordSpeaker()
  private(set) var service: any AnalysisService
  private(set) var serviceStatus: ServiceStatus = .checking
  var cover: Cover?
  /// The selected tab in the main app.
  var tab: AppTab = .today
  /// The press-and-hold gate in front of Settings and other grown-up actions.
  var grownUp = GrownUpLock()
  #if DEBUG
    /// Debug end-to-end tests: start practice with this word, and expose the raw verdict.
    var debugFirstWord: String?
    var showsDebugVerdict = false
  #endif

  private let makeRecorder: () -> any Recorder
  private let usesConfigurableEndpoint: Bool

  init(
    store: AppStore, service: (any AnalysisService)? = nil,
    makeRecorder: @escaping () -> any Recorder = { MicrophoneRecorder() },
    faceTracker: FaceTracker = FaceTracker(),
    // The live acoustic bar is off: families found a Lower/Higher bar during practice
    // confusing (2026-12-05). The seam and package stay for a clearer design later.
    acousticGuide: (any AcousticGuide)? = nil
  ) {
    self.acousticGuide = acousticGuide
    self.store = store
    usesConfigurableEndpoint = service == nil
    self.service = service ?? HTTPAnalysisService(baseURL: AnalysisEndpoint.baseURL())
    self.makeRecorder = makeRecorder
    self.faceTracker = faceTracker
  }

  /// Builds the app for a normal launch, or for the UI smoke test in Debug builds.
  static func launch(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppModel {
    let model = build(arguments: arguments)
    #if DEBUG
      // UI tests walk Settings and erase without the grown-up gate.
      model.grownUp.bypassed = arguments.contains("-cadence-skip-gate")
    #endif
    return model
  }

  private static func build(arguments: [String]) -> AppModel {
    #if DEBUG
      func value(after flag: String) -> String? {
        arguments.firstIndex(of: flag).flatMap {
          arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
        }
      }
      // A fixed WAV and the real HTTP service: the end-to-end test against a live service.
      if let fixture = value(after: "-CadenceFixtureAudio").flatMap(FixtureRecorder.resolve) {
        let model = AppModel(
          store: .inMemory(),
          service: value(after: "-cadence-service-url").flatMap(AnalysisEndpoint.parse).map {
            HTTPAnalysisService(baseURL: $0)
          },
          makeRecorder: { FixtureRecorder(fixture: fixture) },
          faceTracker: FaceTracker(isSupported: false), acousticGuide: nil)
        model.debugFirstWord = value(after: "-CadencePracticeWord")
        model.showsDebugVerdict = true
        return model
      }
      // Real recorder and HTTP service, but nothing saved: for UI tests of the live paths.
      if arguments.contains("-cadence-memory-store") {
        let url = arguments.firstIndex(of: "-cadence-service-url").flatMap {
          arguments.indices.contains($0 + 1) ? AnalysisEndpoint.parse(arguments[$0 + 1]) : nil
        }
        return AppModel(
          store: .inMemory(),
          service: url.map { HTTPAnalysisService(baseURL: $0) })
      }
      if arguments.contains("-cadence-ui-test") {
        let service = PreviewAnalysisService(
          script: arguments.contains("-cadence-ui-test-errors")
            ? UITestScript.errorScript : UITestScript.script)
        let model = AppModel(
          store: .inMemory(), service: service, makeRecorder: { SilentRecorder() },
          faceTracker: FaceTracker(isSupported: false), acousticGuide: nil)
        // Straight into practice on one word (`-CadencePracticeSound r -CadencePracticeWord
        // robe`), for recording the diagram animation.
        if let soundID = value(after: "-CadencePracticeSound") {
          model.store.saveProfile(Profile(name: "", age: 8))
          model.debugFirstWord = value(after: "-CadencePracticeWord")
          model.cover = .practice(soundID: soundID)
        }
        return model
      }
    #endif
    // Anything left from a session that ended abruptly.
    RecordingFiles.removeAll()
    return AppModel(store: .live())
  }

  /// Layer 2 ("Your sound"), from the CadenceAcousticGuide package. nil shows no guide.
  let acousticGuide: (any AcousticGuide)?

  func newTry(withGuide: Bool = true) -> TryController {
    TryController(
      recorder: makeRecorder(), faceTracker: faceTracker,
      acousticGuide: withGuide ? acousticGuide : nil)
  }

  var profile: Profile? { store.data.profile }

  func refreshServiceStatus() async {
    serviceStatus = .checking
    do {
      let health = try await service.health()
      serviceStatus = health.ok ? .available(modelVersion: health.modelVersion) : .unavailable
    } catch {
      serviceStatus = .unavailable
    }
  }

  /// Any answer from the service proves it is up; a failure proves it isn't.
  func noteServiceAnswer(_ result: TryController.Result) {
    if result.serviceError {
      serviceStatus = .unavailable
    } else {
      serviceStatus = .available(modelVersion: result.modelVersion)
    }
  }

  /// Points the app at another feedback service (Settings › Feedback service). nil goes back
  /// to this iPhone.
  func setServiceBaseURL(_ url: URL?) {
    guard usesConfigurableEndpoint else { return }
    AnalysisEndpoint.setBaseURL(url)
    reconnectService()
  }

  /// Removes the profile, history, calibration, recordings and the feedback-service address.
  func eraseEverything() throws {
    try store.eraseEverything()
    reconnectService()
  }

  private func reconnectService() {
    guard usesConfigurableEndpoint else { return }
    service = HTTPAnalysisService(baseURL: AnalysisEndpoint.baseURL())
    Task { await refreshServiceStatus() }
  }

  var serviceBaseURL: URL { AnalysisEndpoint.baseURL() }
}

#if DEBUG
  /// Canned answers for UI tests and screenshots.
  enum UITestScript {
    /// Positive-only, like cadence-phone-v3-positive-only: only clear or unsure, plus
    /// recording and word-match rejections. The check gets a quiet retry, eight clear sounds,
    /// S unsure, one unmatched L before an unsure L, and R and TH unsure. Practice then
    /// starts with unsure, clear, an unmatched word, unsure, clear.
    static let script: [PreviewAnalysisService.Script] =
      [.unusable(.tooQuiet)]
      + Array(repeating: .correct, count: 4) + [.unsure]
      + Array(repeating: .correct, count: 4) + [.wrongWord, .unsure, .unsure, .unsure]
      + [.unsure, .correct, .wrongWord, .unsure, .correct]

    /// A model that returns error verdicts (`-cadence-ui-test-errors`): a retry, ten clear
    /// check words, R named as gliding and TH unnamed (contract v1.1), then practice that
    /// starts with an unnamed error and later a named one.
    static let errorScript: [PreviewAnalysisService.Script] =
      [.unusable(.tooQuiet)]
      + Array(repeating: .correct, count: 10)
      + [.substitution(heard: "W", pattern: "gliding"), .tryAgain]
      + [.tryAgain, .correct, .unsure, .substitution(heard: "W", pattern: "gliding"), .correct]
  }
#endif
