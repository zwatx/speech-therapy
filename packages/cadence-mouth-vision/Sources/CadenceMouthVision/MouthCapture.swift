import CoreGraphics
import Foundation

/// Owned by the session delegate's main actor. A pending job keeps its slot across retries.
@MainActor
struct CaptureSlot {
  private var active: UUID?
  private var pending: UUID?
  private var anchor: UUID?
  private var earliest = Double.infinity
  private var latest = -Double.infinity

  mutating func start(anchor: UUID, hostTime: Double) {
    active = UUID()
    self.anchor = anchor
    earliest = hostTime
    latest = -.infinity
  }

  mutating func stop() { active = nil }

  mutating func admit(anchor: UUID, timestamp: Double) -> UUID? {
    guard let active, pending == nil, anchor == self.anchor, timestamp.isFinite,
      timestamp >= earliest, timestamp > latest else { return nil }
    latest = timestamp
    pending = active
    return active
  }

  mutating func finish(_ id: UUID) -> Bool {
    guard id == pending else { return false }
    pending = nil
    return id == active
  }
}

/// Compare both projected AR eyes with Vision landmarks in the same oriented pixel space.
nonisolated func eyesMatch(_ projected: [CGPoint], landmarks: FaceLandmarkPoints) -> Bool {
  guard projected.count == 2, !landmarks.leftEye.isEmpty, !landmarks.rightEye.isEmpty,
    projected.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return false }
  let observed = [MouthGeometry.centroid(landmarks.leftEye), MouthGeometry.centroid(landmarks.rightEye)]
    .sorted { $0.x < $1.x }
  let span = hypot(observed[1].x - observed[0].x, observed[1].y - observed[0].y)
  guard span > 0 else { return false }
  return zip(projected.sorted { $0.x < $1.x }, observed).allSatisfy { a, b in
    hypot(a.x - b.x, a.y - b.y) <= span * 0.25
  }
}

#if os(iOS)
import ARKit
import CoreImage
import ImageIO

/// Adult research adapter. Call synchronously from the existing main-queue AR session delegate.
@MainActor
public final class MouthCapture {
  private var slot = CaptureSlot()
  private let analyzer: MouthAnalyzer
  private let worker = DispatchQueue(label: "cadence.mouth.capture", qos: .userInitiated)

  public init(analyzer: MouthAnalyzer) { self.analyzer = analyzer }

  public func start(anchor: UUID, hostTime: TimeInterval) {
    slot.start(anchor: anchor, hostTime: hostTime)
  }

  public func stop() { slot.stop() }

  public func submit(_ frame: ARFrame, orientation: CGImagePropertyOrientation,
    receive: @escaping @MainActor @Sendable (MouthState) -> Void)
  {
    let anchors = frame.anchors.compactMap { $0 as? ARFaceAnchor }
    guard anchors.count == 1, let face = anchors.first, face.isTracked,
      case .normal = frame.camera.trackingState,
      let jaw = face.blendShapes[.jawOpen]?.doubleValue, (0...1).contains(jaw)
    else { return }
    let timestamp = frame.timestamp
    guard let id = slot.admit(anchor: face.identifier, timestamp: timestamp) else { return }
    // CIImage is immutable; only the admitted job retains the read-only AR camera image.
    let sensor = CIImage(cvPixelBuffer: frame.capturedImage)
    let orient = sensor.orientationTransform(forExifOrientation: Int32(orientation.rawValue))
    let image = sensor.oriented(orientation)
    let cameraFromFace = frame.camera.transform.inverse * face.transform
    let k = frame.camera.intrinsics
    let eyes = [face.leftEyeTransform, face.rightEyeTransform].compactMap { eye -> CGPoint? in
      let p = cameraFromFace * eye.columns.3
      guard p.z < 0 else { return nil }
      let pixel = k * SIMD3<Float>(p.x, -p.y, -p.z)
      return CGPoint(x: CGFloat(pixel.x / pixel.z),
        y: sensor.extent.height - CGFloat(pixel.y / pixel.z)).applying(orient)
    }
    worker.async { [analyzer, weak self] in
      let detail = analyzer.analyze(image: image, timestamp: timestamp)
      var matched: MouthState?
      if detail.state.isClear, let landmarks = detail.landmarks, eyesMatch(eyes, landmarks: landmarks) {
        matched = detail.state
        matched?.jawOpenARKit = jaw
      }
      let result = matched
      DispatchQueue.main.async { [weak self] in
        guard self?.slot.finish(id) == true, let result else { return }
        receive(result)
      }
    }
  }
}
#endif
