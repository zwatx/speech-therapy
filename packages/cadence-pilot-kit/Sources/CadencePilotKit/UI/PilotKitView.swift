import SwiftUI
import AVFoundation

/// How the app sets up the pilot kit.
public struct PilotKitConfiguration {
  public enum AudioSource {
    case microphone
    /// Generated takes, for demos and UI tests. Never use for a real visit.
    case synthetic([SyntheticCapture.Take])
  }

  public enum Share {
    /// The system share sheet. Success means the adult completed an activity (AirDrop, Files…).
    case systemSheet
    /// A replacement, for UI tests: returns whether the export was handed off.
    case custom(@MainActor (URL) async -> Bool)
  }

  /// The frozen `cadence-pilot-words/1` list. nil uses the bundled sample, which is not for real visits.
  public var wordListURL: URL?
  /// The consent wording (the protocol team's `strings.json`). nil uses the bundled copy.
  public var consentURL: URL?
  public var approvedBuild: String?
  public var approvedConsentVersion: String?
  public var storeRoot: URL
  public var studyID: String
  /// Recorded as `app_build`, e.g. "1.0 (42)".
  public var appBuild: String
  /// Recorded as `device_model`, e.g. "iPhone17,1".
  public var deviceModel: String
  public var audio: AudioSource
  public var share: Share
  public var now: () -> Date

  public init(
    wordListURL: URL? = nil, consentURL: URL? = nil, storeRoot: URL = PilotStore.defaultRoot,
    approvedBuild: String? = nil, approvedConsentVersion: String? = nil,
    studyID: String = ExportManifest.defaultStudyID, appBuild: String = Device.appBuild,
    deviceModel: String = Device.model, audio: AudioSource = .microphone,
    share: Share = .systemSheet, now: @escaping () -> Date = Date.init
  ) {
    self.wordListURL = wordListURL
    self.consentURL = consentURL
    self.approvedBuild = approvedBuild
    self.approvedConsentVersion = approvedConsentVersion
    self.storeRoot = storeRoot
    self.studyID = studyID
    self.appBuild = appBuild
    self.deviceModel = deviceModel
    self.audio = audio
    self.share = share
    self.now = now
  }
}

/// How the pilot ended, for the app.
public enum PilotKitResult: Equatable, Sendable {
  /// The adult closed the kit before a visit was started.
  case closed
  /// A visit was saved on the device to resume later. Carries the visit folder name.
  case savedForLater(String)
  /// A visit was exported. `deleted` says whether it was then removed from the phone.
  case exported(String, deleted: Bool)
}

/// The single entry point: an adult-run pilot visit, from setup to export.
public struct PilotKitView: View {
  @State private var flow: PilotFlow?
  @State private var loadError: String?
  private let configuration: PilotKitConfiguration
  private let onFinish: (PilotKitResult) -> Void

  public init(configuration: PilotKitConfiguration = PilotKitConfiguration(), onFinish: @escaping (PilotKitResult) -> Void) {
    self.configuration = configuration
    self.onFinish = onFinish
  }

  public var body: some View {
    Group {
      if let flow {
        PilotFlowView(flow: flow)
      } else if let loadError {
        LoadErrorView(message: loadError) { onFinish(.closed) }
      } else {
        Theme.paper.ignoresSafeArea()
      }
    }
    .task {
      guard flow == nil else { return }
      do { flow = try PilotFlow(configuration: configuration, onFinish: onFinish) } catch {
        loadError = String(describing: error)
      }
    }
  }
}

struct PilotFlowView: View {
  @Bindable var flow: PilotFlow
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      Theme.paper.ignoresSafeArea()
      switch flow.screen {
      case .start: StartView(flow: flow)
      case .setup: SetupView(flow: flow)
      case .consent: ConsentView(flow: flow)
      case .assent: AssentView(flow: flow)
      case .micCheck: MicCheckView(flow: flow)
      case .session: SessionView(flow: flow)
      case .finish: FinishView(flow: flow)
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: flow.screen)
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { flow.suspend() }
      if phase == .active { flow.becameActive() }
    }
    .onDisappear { flow.suspend() }
    #if os(iOS)
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
      if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt {
        flow.audioInterruption(began: type == AVAudioSession.InterruptionType.began.rawValue)
      }
    }
    #endif
    .tint(Theme.ink)
    .alert("Something went wrong", isPresented: Binding(get: { flow.error != nil }, set: { if !$0 { flow.error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(flow.error ?? "")
    }
  }
}

struct LoadErrorView: View {
  let message: String
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("The pilot can't start").font(.serif(.title))
      Text(message).font(.body).foregroundStyle(Theme.muted)
      Spacer()
      Button("Close", action: close).buttonStyle(.primary)
    }
    .padding(Theme.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Theme.paper.ignoresSafeArea())
    .foregroundStyle(Theme.ink)
  }
}

/// Build and device details for the manifest.
public enum Device {
  public static var appBuild: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "0"
    let build = info["CFBundleVersion"] as? String ?? "0"
    return "\(version) (\(build))"
  }

  /// The hardware identifier, such as "iPhone17,1".
  public static var model: String {
    if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
  }
}
