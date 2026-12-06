@preconcurrency import ARKit
import SceneKit
import SwiftUI

/// Owns the optional front-camera mirror and ARKit face tracking. Frames stay in memory:
/// the live value drives the mirror indicator, and frames captured during a recording are
/// handed to the lips check, then discarded. Nothing is saved or sent.
@Observable
final class FaceTracker {
  enum State: Equatable { case off, starting, tracking, noFace, denied, interrupted }

  private(set) var state: State = .off
  /// The latest tracked frame, refreshed about 20 times a second for display.
  private(set) var latest: MouthFrame?

  /// Face tracking with a TrueDepth camera. The simulator never qualifies.
  let isSupported: Bool

  @ObservationIgnored private(set) var view: ARSCNView?
  @ObservationIgnored private var delegate: SessionDelegate?
  @ObservationIgnored private var captured: [MouthFrame] = []
  @ObservationIgnored private var capturing = false
  @ObservationIgnored private var lastPublished: TimeInterval = 0

  private let requestAccess: () async -> Bool

  init(isSupported: Bool = FaceTracker.deviceSupportsTracking,
    requestAccess: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }) {
    self.requestAccess = requestAccess
    self.isSupported = isSupported
  }

  static var deviceSupportsTracking: Bool {
    #if targetEnvironment(simulator)
      false
    #else
      ARFaceTrackingConfiguration.isSupported
    #endif
  }

  var isOn: Bool { state != .off && state != .denied }

  func start() async {
    guard isSupported, state == .off || state == .denied || state == .interrupted else { return }
    state = .starting
    let granted = await requestAccess()
    guard !Task.isCancelled, state == .starting else { return }
    guard granted else {
      state = .denied
      return
    }
    // Never run two camera sessions.
    self.view?.session.pause()
    self.view?.session.delegate = nil
    let view = ARSCNView(frame: .zero)
    view.scene = SCNScene()
    view.automaticallyUpdatesLighting = false
    view.isAccessibilityElement = false
    let delegate = SessionDelegate { [weak self] event in self?.handle(event) }
    view.session.delegateQueue = .main
    view.session.delegate = delegate
    self.view = view
    self.delegate = delegate
    view.session.run(Self.configuration(), options: [.resetTracking, .removeExistingAnchors])
    state = .noFace
  }

  /// Runs the face session again after an interruption (another app took the camera, a call,
  /// Split View on return). Called when ARKit says the interruption ended and when the app is
  /// active again.
  func resumeAfterInterruption() {
    guard state == .interrupted, let view else { return }
    view.session.run(Self.configuration(), options: [.resetTracking, .removeExistingAnchors])
    state = .noFace
  }

  private static func configuration() -> ARFaceTrackingConfiguration {
    let configuration = ARFaceTrackingConfiguration()
    configuration.maximumNumberOfTrackedFaces = 1
    configuration.isLightEstimationEnabled = false
    return configuration
  }

  func stop() {
    view?.session.pause()
    view?.session.delegate = nil
    view = nil
    delegate = nil
    captured = []
    capturing = false
    latest = nil
    if state != .denied { state = .off }
  }

  /// Starts buffering every frame for the attempt being recorded.
  func beginCapture() {
    captured = []
    capturing = isOn
  }

  /// Ends buffering and hands the frames over. The tracker keeps no copy.
  func endCapture(audioStart: TimeInterval?) -> MouthTrack? {
    defer {
      captured = []
      capturing = false
    }
    guard capturing, !captured.isEmpty else { return nil }
    return MouthTrack(frames: captured, audioStart: audioStart)
  }

  private func handle(_ event: SessionDelegate.Event) {
    switch event {
    case .frame(let frame):
      if capturing { captured.append(frame) }
      if frame.timestamp - lastPublished >= 0.05 {
        lastPublished = frame.timestamp
        latest = frame.tracked ? frame : nil
        let next: State = frame.tracked ? .tracking : .noFace
        if state != next { state = next }
      }
    case .interrupted:
      state = .interrupted
      latest = nil
    case .interruptionEnded:
      resumeAfterInterruption()
    }
  }

  private final class SessionDelegate: NSObject, ARSessionDelegate {
    enum Event { case frame(MouthFrame), interrupted, interruptionEnded }
    let handler: @MainActor (Event) -> Void
    init(handler: @escaping @MainActor (Event) -> Void) { self.handler = handler }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
      let face = frame.anchors.lazy.compactMap { $0 as? ARFaceAnchor }.first { $0.isTracked }
      var shapes: [BlendShape: Float] = [:]
      if let face {
        for shape in BlendShape.allCases {
          let key = ARFaceAnchor.BlendShapeLocation(rawValue: shape.rawValue)
          if let value = face.blendShapes[key]?.floatValue { shapes[shape] = value }
        }
      }
      let sample = MouthFrame(timestamp: frame.timestamp, tracked: face != nil, shapes: shapes)
      // The session delivers on the main queue (delegateQueue = .main).
      MainActor.assumeIsolated { handler(.frame(sample)) }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
      MainActor.assumeIsolated { handler(.interrupted) }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
      MainActor.assumeIsolated { handler(.interruptionEnded) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: any Error) {
      MainActor.assumeIsolated { handler(.interrupted) }
    }
  }
}

/// The live camera surface for the mirror.
struct FaceCameraView: UIViewRepresentable {
  /// The tracker's camera view, passed by value: the tracker creates it when the session
  /// starts, and a new value is what makes SwiftUI call `updateUIView` to attach it.
  let view: ARSCNView?

  func makeUIView(context: Context) -> UIView {
    let container = UIView()
    container.backgroundColor = .black
    container.clipsToBounds = true
    attach(to: container)
    return container
  }

  func updateUIView(_ container: UIView, context: Context) { attach(to: container) }

  private func attach(to container: UIView) {
    guard let view, view.superview !== container else { return }
    container.subviews.forEach { $0.removeFromSuperview() }
    view.frame = container.bounds
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.addSubview(view)
  }
}
