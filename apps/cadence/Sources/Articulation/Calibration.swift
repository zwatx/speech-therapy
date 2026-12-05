import AVFoundation
import SwiftUI

/// The short, optional setup that learns the child's own mouth range.
nonisolated enum CalibrationPose: String, CaseIterable, Sendable {
  case rest, open, together, round, smile, lipTuck, tongue

  var instruction: String {
    switch self {
    case .rest: "Relax your face"
    case .open: "Open wide, like a big yawn"
    case .together: "Press your lips together"
    case .round: "Round your lips, like “oo”"
    case .smile: "Big smile, like “ee”"
    case .lipTuck: "Gently bite your bottom lip, like “f”"
    case .tongue: "Stick your tongue out"
    }
  }

  /// The feature this pose stretches to its maximum.
  var feature: MouthFeature? {
    switch self {
    case .rest: nil
    case .open: .jawOpen
    case .together: .lipClosure
    case .round: .rounding
    case .smile: .spread
    case .lipTuck: .lowerLipTuck
    case .tongue: .tongueOut
    }
  }

  static let seconds: Double = 2.2
}

nonisolated extension MouthCalibration {
  /// Rest is the median during the rest pose; max is the 90th percentile during the pose
  /// that stretches each feature. Features without enough frames keep their previous range.
  static func from(poses: [CalibrationPose: [MouthFrame]], date: Date = .now,
    previous: MouthCalibration = .uncalibrated) -> MouthCalibration? {
    measurement(poses: poses, previous: previous, date: date)?.calibration
  }

  static func measurement(poses: [CalibrationPose: [MouthFrame]], previous: MouthCalibration,
    date: Date = .now) -> (calibration: MouthCalibration, count: Int)?
  {
    let rest = (poses[.rest] ?? []).filter(\.tracked)
    guard rest.count >= 10 else { return nil }
    var ranges = previous.ranges
    var count = 0
    for pose in CalibrationPose.allCases {
      guard let feature = pose.feature else { continue }
      let frames = (poses[pose] ?? []).filter(\.tracked)
      guard frames.count >= 10 else { continue }
      let restValue = LipCheck.median(rest.map(feature.raw))
      let peak = percentile(frames.map(feature.raw), 0.9)
      // Ignore a pose the child didn't really do.
      guard peak - restValue > 0.05 else { continue }
      count += 1
      ranges[feature] = Range(rest: restValue, max: peak)
    }
    return count > 0 ? (MouthCalibration(ranges: ranges, date: date), count) : nil
  }

  static func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
    return sorted[index]
  }
}

/// Full-screen guided setup for the mouth mirror.
struct CalibrationView: View {
  @Environment(AppModel.self) private var app
  @State private var poseIndex: Int?
  @State private var collected: [CalibrationPose: [MouthFrame]] = [:]
  @State private var partial = false
  @State private var finished: Bool?
  @State private var runTask: Task<Void, Never>?
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var tracker: FaceTracker { app.faceTracker }

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) { EmptyView() }
      VStack(alignment: .leading, spacing: 12) {
        Text("Mouth mirror setup")
          .font(.serif(.title, weight: .medium))
          .accessibilityAddTraits(.isHeader)
        Text(
          "Seven quick faces, about 15 seconds. Cadence keeps only a few numbers about your child’s range, never pictures."
        )
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.gutter)

      FaceCameraView(tracker: tracker)
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 24)

      Group {
        if let poseIndex {
          let pose = CalibrationPose.allCases[poseIndex]
          VStack(spacing: 8) {
            Text(pose.instruction).font(.serif(.title2, weight: .medium))
            Text("\(poseIndex + 1) of \(CalibrationPose.allCases.count)")
              .font(.subheadline.monospacedDigit())
              .foregroundStyle(Theme.muted)
          }
          .id(poseIndex)
          .transition(.opacity)
        } else if let finished {
          Text(finished ? (partial ? "We updated the poses we could see clearly." : "All set. The mirror now uses your child’s own range.") : "We couldn’t see clearly. Try again in good light, face to the camera.")
            .font(.title3)
            .multilineTextAlignment(.center)
        } else {
          Text(waitingMessage)
            .font(.title3)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(minHeight: 90)
      .padding(.horizontal, Theme.gutter)
      .padding(.top, 20)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: poseIndex)

      Spacer()

      Group {
        if finished == true {
          Button("Done", action: close).buttonStyle(.primary)
        } else if tracker.state == .denied {
          Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
              UIApplication.shared.open(url)
            }
          }
          .buttonStyle(.primary)
        } else if cameraUndecided, tracker.state == .off {
          // The grown-up has read what the camera is for before iOS asks.
          Button("Turn on the camera") { Task { await tracker.start() } }
            .buttonStyle(.primary)
        } else {
          Button(finished == false ? "Try again" : "Start", action: run)
            .buttonStyle(.primary)
            .disabled(poseIndex != nil || tracker.state != .tracking)
        }
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 12)
    }
    .foregroundStyle(Theme.ink)
    .page()
    .task {
      // Ask for the camera only after the explanation, with an explicit tap.
      if !cameraUndecided { await tracker.start() }
    }
    .onChange(of: poseIndex) { _, index in
      if let index { Announce.say(CalibrationPose.allCases[index].instruction) }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active, tracker.state == .off { Task { await tracker.start() } }
    }
    .onDisappear {
      runTask?.cancel()
      tracker.stop()
    }
  }

  private var cameraUndecided: Bool {
    AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
  }

  private var waitingMessage: String {
    switch tracker.state {
    case .tracking: "Ready when you are."
    case .denied: "The camera is turned off for Cadence. You can turn it on in Settings."
    case .interrupted: "The camera paused. Come back to the app to continue."
    case .off where cameraUndecided: "Cadence will ask to use the front camera."
    default: "Hold the phone so your face fits."
    }
  }

  private func run() {
    collected = [:]
    finished = nil
    runTask = Task {
      for (index, pose) in CalibrationPose.allCases.enumerated() {
        poseIndex = index
        // Give the child a moment to make the face, then collect.
        try? await Task.sleep(for: .milliseconds(700))
        tracker.beginCapture()
        try? await Task.sleep(for: .seconds(CalibrationPose.seconds - 0.7))
        if Task.isCancelled { return }
        collected[pose] = tracker.endCapture(audioStart: nil)?.frames ?? []
      }
      poseIndex = nil
      if let result = MouthCalibration.measurement(poses: collected, previous: app.store.data.mouthCalibration ?? .uncalibrated) {
        partial = result.count < MouthFeature.allCases.count
        app.store.update { $0.mouthCalibration = result.calibration }
        finished = true
      } else {
        finished = false
      }
      collected = [:]
    }
  }

  private func close() {
    runTask?.cancel()
    tracker.stop()
    app.cover = nil
  }
}
