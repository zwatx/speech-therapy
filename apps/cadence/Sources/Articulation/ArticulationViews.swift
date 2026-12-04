import SwiftUI

/// The optional mirror: the front camera with a simple live mouth indicator under it.
struct MirrorPanel: View {
  @Environment(AppModel.self) private var app
  let tracker: FaceTracker
  let soundID: String
  @Environment(\.scenePhase) private var scenePhase

  private var calibration: MouthCalibration {
    app.store.data.mouthCalibration ?? .uncalibrated
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ZStack {
        FaceCameraView(tracker: tracker)
        if let message {
          VStack(spacing: 10) {
            Text(message)
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.white)
              .multilineTextAlignment(.center)
            if tracker.state == .denied {
              Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
              .buttonStyle(PillButtonStyle(active: true))
              .environment(\.colorScheme, .dark)
            }
          }
          .padding(12)
          // A scrim keeps the words readable over live video.
          .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .padding()
        }
      }
      .frame(height: 220)
      .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
      .accessibilityElement()
      .accessibilityLabel("Mirror")
      .accessibilityValue(message ?? "Showing your face")

      MouthIndicator(frame: tracker.latest, calibration: calibration)
        .onChange(of: scenePhase) { _, phase in
          // The tracker stops in the background; bring the mirror back when we return.
          if phase == .active, tracker.state == .off { Task { await tracker.start() } }
        }

      Text(lookLine)
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var message: String? {
    switch tracker.state {
    case .off, .starting: "Starting the mirror…"
    case .noFace: "Hold the phone so your face fits"
    case .denied: "The camera is turned off for Cadence."
    case .interrupted: "Mirror paused"
    case .tracking: nil
    }
  }

  private var lookLine: String {
    if let target = MouthTargets.target(for: soundID) {
      return "Look for: \(target.look.lowercased()). Camera images stay on this phone and aren’t saved."
    }
    return "The lips don’t show much for this sound, so watch your jaw stay relaxed. Camera images aren’t saved."
  }
}

/// Three plain meters: how open, how round, how closed the lips are, relative to the
/// child's own range. Display only, not a score.
struct MouthIndicator: View {
  let frame: MouthFrame?
  let calibration: MouthCalibration
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let features: [MouthFeature] = [.jawOpen, .rounding, .lipClosure]

  var body: some View {
    HStack(spacing: 16) {
      ForEach(features, id: \.self) { feature in
        VStack(alignment: .leading, spacing: 6) {
          Text(feature.label)
            .font(.caption)
            .foregroundStyle(Theme.muted)
          GeometryReader { proxy in
            let value = frame.map { calibration.normalized(feature, $0) } ?? 0
            ZStack(alignment: .leading) {
              Capsule().fill(Theme.hairline)
              Capsule()
                .fill(frame == nil ? Theme.faint : Theme.ink)
                .frame(width: max(4, proxy.size.width * value))
                .animation(reduceMotion ? nil : .linear(duration: 0.08), value: value)
            }
          }
          .frame(height: 6)
        }
        .accessibilityElement()
        .accessibilityLabel(feature.label)
        .accessibilityValue(accessibilityValue(feature))
      }
    }
  }

  private func accessibilityValue(_ feature: MouthFeature) -> String {
    guard let frame else { return "Not tracking" }
    let value = calibration.normalized(feature, frame)
    return value < 0.25 ? "A little" : value < 0.6 ? "Some" : "A lot"
  }
}
