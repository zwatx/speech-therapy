import SwiftUI

/// The mirror: the TrueDepth face camera beside a front view of the lips, where the sound's
/// target shape (dashed) sits under the child's own mouth (solid) so the two can be lined up.
/// Display only, never a score; camera images stay on the phone and aren't saved.
struct MirrorPanel: View {
  @Environment(AppModel.self) private var app
  let tracker: FaceTracker
  let soundID: String
  @Environment(\.scenePhase) private var scenePhase
  @State private var gatingSettings = false

  private var calibration: MouthCalibration {
    app.store.data.mouthCalibration ?? .uncalibrated
  }

  var body: some View {
    if Self.simulated {
      #if DEBUG
        SimulatedFace { frame in content(frame: frame, camera: AnyView(SimulatorCameraTile())) }
      #endif
    } else {
      content(frame: tracker.state == .tracking ? tracker.latest : nil, camera: AnyView(cameraTile))
        .task(id: scenePhase == .background) {
          if scenePhase != .background { await tracker.start() }
        }
    }
  }

  private func content(frame: MouthFrame?, camera: AnyView) -> some View {
    let live = frame.map { LipShape(frame: $0, calibration: calibration) }
    let match = frame.flatMap {
      LiveLipMatch.matches(soundID: soundID, frame: $0, calibration: calibration)
    }
    return HStack(spacing: 12) {
      camera
        .frame(width: 136, height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
      VStack(spacing: 10) {
        LipsView(live: live, target: LipShape.target(for: soundID))
          .frame(height: 120)
          .animation(.linear(duration: 0.08), value: live)
        HStack(spacing: 14) {
          legend(dashed: true, "Target")
          legend(dashed: false, "You")
        }
        Text(status(match: match, tracking: frame != nil))
          .font(.footnote.weight(match == true ? .semibold : .regular))
          .foregroundStyle(match == true ? Theme.clear : Theme.muted)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .contentTransition(.opacity)
      }
      .frame(maxWidth: .infinity)
      // The lips side is one element; the camera tile's message and Settings button stay
      // reachable on their own.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Mirror")
      .accessibilityValue(status(match: match, tracking: frame != nil))
      .accessibilityIdentifier("mirror")
    }
    .frame(minHeight: 180)
  }

  private var cameraTile: some View {
    ZStack {
      FaceCameraView(view: tracker.view)
      if let message {
        VStack(spacing: 8) {
          Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
          if tracker.state == .denied {
            Button("Settings") { gatingSettings = true }
              .buttonStyle(PillButtonStyle(active: true))
              .environment(\.colorScheme, .dark)
          }
        }
        .padding(10)
        // A scrim keeps the words readable over live video.
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(8)
      }
    }
    .grownUpGate(
      isPresented: $gatingSettings, message: "Turning on the camera happens in Settings.",
      perform: SystemSettings.open)
  }

  private func legend(dashed: Bool, _ text: String) -> some View {
    HStack(spacing: 5) {
      Capsule()
        .stroke(
          dashed ? Theme.accent : Theme.ink,
          style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 3] : []))
        .frame(width: 16, height: 8)
      Text(text).font(.caption).foregroundStyle(Theme.muted)
    }
  }

  private func status(match: Bool?, tracking: Bool) -> String {
    guard tracking else { return message ?? "Looking for your face" }
    guard let target = MouthTargets.target(for: soundID) else {
      return "Lips don’t show this sound much. Keep your jaw relaxed."
    }
    return match == true ? "Lined up!" : target.look
  }

  private var message: String? {
    switch tracker.state {
    case .off, .starting: "Starting the mirror…"
    case .noFace: "Hold the phone so your face fits"
    case .denied: "The camera is off for Cadence."
    case .interrupted: "Mirror paused"
    case .tracking: nil
    }
  }

  /// Debug only (`-cadence-simulated-face`): a moving stand-in face for the simulator, which
  /// has no TrueDepth camera, so the mirror's layout can be seen and tested.
  static var simulated: Bool {
    #if DEBUG
      ProcessInfo.processInfo.arguments.contains("-cadence-simulated-face")
    #else
      false
    #endif
  }

  /// Whether the mirror can be offered on this device.
  static func isAvailable(_ tracker: FaceTracker) -> Bool { tracker.isSupported || simulated }
}

#if DEBUG
  /// Synthetic blend shapes that drift between rest and a few mouth shapes.
  private struct SimulatedFace<Content: View>: View {
    @ViewBuilder let content: (MouthFrame) -> Content

    var body: some View {
      TimelineView(.animation(minimumInterval: 1 / 20)) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        let wave = (sin(t * 1.3) + 1) / 2
        let frame = MouthFrame(
          timestamp: t, tracked: true,
          shapes: [
            .jawOpen: Float(0.05 + 0.25 * wave),
            .mouthFunnel: Float(0.15 + 0.35 * (sin(t * 0.7) + 1) / 2),
            .mouthSmileLeft: Float(0.1 * (1 - wave)),
            .mouthSmileRight: Float(0.1 * (1 - wave)),
          ])
        content(frame)
      }
    }
  }

  /// Stands in for the camera feed on the simulator.
  private struct SimulatorCameraTile: View {
    var body: some View {
      ZStack {
        Color.black.opacity(0.85)
        VStack(spacing: 8) {
          Image(systemName: "face.smiling")
            .font(.system(size: 40, weight: .light))
          Text("Camera\n(simulator)")
            .font(.caption)
            .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.75))
      }
    }
  }
#endif
