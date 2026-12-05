import Foundation

/// Visible-articulator labels the image model reads from the mouth crop.
nonisolated public enum ArticulatorLabel: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable {
  case teethUpperVisible = "teeth_upper_visible"
  case teethLowerVisible = "teeth_lower_visible"
  case tongueVisible = "tongue_visible"
  case tongueBetweenTeeth = "tongue_between_teeth"
  case lowerLipUnderUpperTeeth = "lower_lip_under_upper_teeth"
  case lipsClosed = "lips_closed"
  case lipsRounded = "lips_rounded"
}

/// A three-way reading: the model only says "seen" above a high-precision threshold and "not
/// seen" below a high-recall threshold. Everything between is "unsure". None of these are
/// judgments of correctness.
nonisolated public enum LabelReading: String, Codable, Sendable {
  case seen, notSeen = "not_seen", unsure
}

/// Why a frame couldn't be read. A frame that couldn't be read is never a "no".
nonisolated public enum UnclearReason: String, Codable, Sendable, CaseIterable {
  /// No face found.
  case noFace = "no_face"
  /// Head turned or tilted too far for the mouth crop to be meaningful.
  case poorPose = "poor_pose"
  /// The mouth is too small in the image (too far away) or cut off at the image edge.
  case mouthTooSmall = "mouth_too_small"
  /// The mouth region is too dark or too flat to read.
  case tooDark = "too_dark"
  /// The mouth crop doesn't look like a clear view of a mouth (hand, object, blur).
  case geometryOnly = "geometry_only"
  case predictionUnavailable = "prediction_unavailable"
  case occluded
}

/// Per-label output of the image model.
nonisolated public struct ArticulatorEstimate: Sendable, Equatable, Codable {
  /// Model probability per label (0–1). For logging and research; never show these to a child.
  public var probabilities: [ArticulatorLabel: Double]
  /// Thresholded readings per label.
  public var readings: [ArticulatorLabel: LabelReading]
  /// Model's estimate that the crop is a clear, unobstructed mouth (0–1).
  public var mouthVisible: Double

  public init(
    probabilities: [ArticulatorLabel: Double], readings: [ArticulatorLabel: LabelReading],
    mouthVisible: Double
  ) {
    self.probabilities = probabilities
    self.readings = readings
    self.mouthVisible = mouthVisible
  }

  public func reading(_ label: ArticulatorLabel) -> LabelReading { readings[label] ?? .unsure }
}

/// One frame's reading of the mouth. Lives in memory only.
nonisolated public struct MouthState: Sendable, Equatable {
  public enum Visibility: Sendable, Equatable {
    case clear
    case unclear(UnclearReason)
  }

  /// Caller-supplied timestamp (for example `ARFrame.timestamp`).
  public var timestamp: TimeInterval
  public var visibility: Visibility
  /// Geometry from Vision lip landmarks. Present whenever landmarks were found, even if the
  /// frame is otherwise unclear (for example dark), so callers can inspect it; only rely on it
  /// when `visibility == .clear`.
  public var geometry: MouthGeometry?
  /// ARKit `jawOpen` (0–1, relative to the ARKit neutral face) when blend shapes were supplied.
  public var jawOpenARKit: Double?
  /// The image model's readings. Nil when the frame is unclear before the model runs, or when
  /// no model is loaded.
  public var articulators: ArticulatorEstimate?
  /// Overall confidence that this frame is a usable view of the mouth (0–1). Combines face
  /// confidence, pose, light, and the model's mouth-visible output.
  public var confidence: Double
  /// Head pose from Vision, radians, when available.
  public var yaw: Double?
  public var pitch: Double?
  /// Mean luminance of the mouth crop (0–1).
  public var cropLuminance: Double?

  public var isClear: Bool { visibility == .clear }

  /// Jaw / mouth opening from the best available source: ARKit `jawOpen` (0–1 from the ARKit
  /// neutral face, fitted in 3D) when blend shapes were supplied, otherwise the lip aperture from
  /// landmarks (inter-ocular units; compare with the same person's rest value). The landmark
  /// chin drop is not used: on held-out adult video it barely separated open vowels from spread
  /// ones (AUC 0.52), while aperture did (0.69 on weak phone labels, 0.96 against hand labels of
  /// lip closure). Nil when neither is available or the frame isn't clear.
  public var jawOpening: JawOpening? {
    guard isClear else { return nil }
    if let jawOpenARKit { return JawOpening(value: jawOpenARKit, source: .arkit) }
    if let aperture = geometry?.aperture { return JawOpening(value: aperture, source: .lipAperture) }
    return nil
  }

  public init(
    timestamp: TimeInterval, visibility: Visibility, geometry: MouthGeometry? = nil,
    jawOpenARKit: Double? = nil, articulators: ArticulatorEstimate? = nil,
    confidence: Double = 0, yaw: Double? = nil, pitch: Double? = nil, cropLuminance: Double? = nil
  ) {
    self.timestamp = timestamp
    self.visibility = visibility
    self.geometry = geometry
    self.jawOpenARKit = jawOpenARKit
    self.articulators = articulators
    self.confidence = confidence
    self.yaw = yaw
    self.pitch = pitch
    self.cropLuminance = cropLuminance
  }

  /// Convenience: the reading for one label, `.unsure` whenever the frame isn't clear.
  public func reading(_ label: ArticulatorLabel) -> LabelReading {
    guard isClear, let articulators else { return .unsure }
    return articulators.reading(label)
  }
}

nonisolated public struct JawOpening: Sendable, Equatable {
  public enum Source: String, Sendable { case arkit, lipAperture = "lip_aperture" }
  public var value: Double
  public var source: Source
}

/// Limits for the "couldn't see clearly" gates. Defaults are engineering starting values,
/// chosen before looking at test data; revisit them on a real device.
nonisolated public struct QualityLimits: Sendable, Equatable {
  /// Maximum absolute yaw and pitch, radians.
  public var maxYaw = 25.0 * .pi / 180
  public var maxPitch = 25.0 * .pi / 180
  /// Maximum absolute roll from the eye line, radians.
  public var maxRoll = 30.0 * .pi / 180
  /// Minimum inter-ocular distance in pixels of the oriented image.
  public var minInterocularPixels = 40.0
  /// Minimum fraction of the crop square inside the image.
  public var minCropInside = 0.85
  /// Minimum mean luminance (0–1) and luminance standard deviation of the crop.
  public var minLuminance = 0.10
  public var minLuminanceSpread = 0.025
  public var minLandmarkConfidence: Float = 0.1
  /// Minimum model mouth-visible probability.
  public var minMouthVisible = 0.5

  public init() {}
}
