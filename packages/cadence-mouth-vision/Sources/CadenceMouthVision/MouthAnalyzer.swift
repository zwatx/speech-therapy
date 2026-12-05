import CoreImage
import CoreML
import CoreVideo
import Foundation
import ImageIO
import Vision

/// The per-frame pipeline: Vision face landmarks → lip geometry and an eye-aligned mouth crop →
/// light and pose gates → the image model → `MouthState`.
///
/// Calls are serialized internally (a lock), so one analyzer can be shared across queues;
/// run it off the main thread. Frames are processed in memory and nothing is stored.
nonisolated public final class MouthAnalyzer: @unchecked Sendable {
  /// Crop side in pixels; the model's input size.
  public static let cropSide = 128

  public let classifier: MouthClassifier?
  public let limits: QualityLimits

  private let lock = NSLock()
  private let context: CIContext
  private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  private let cropPool: CVPixelBufferPool?

  /// - Parameter classifier: the image model; nil gives geometry and gates only.
  public init(classifier: MouthClassifier?, limits: QualityLimits = QualityLimits()) {
    self.classifier = classifier
    self.limits = limits
    var pool: CVPixelBufferPool?
    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: Self.cropSide,
      kCVPixelBufferHeightKey as String: Self.cropSide,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    cropPool = pool
    context = CIContext(options: [
      .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
      .cacheIntermediates: false,
    ])
  }

  /// Loads the bundled model. Falls back to geometry only if the model can't be loaded.
  public convenience init(computeUnits: MLComputeUnits = .all) {
    self.init(classifier: try? MouthClassifier(computeUnits: computeUnits))
  }

  /// Analyzes one camera frame.
  /// - Parameters:
  ///   - orientation: how to rotate the buffer so the face is upright (for an ARKit portrait
  ///     front-camera frame this is typically `.leftMirrored`; verify on device).
  public func analyze(
    pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up,
    timestamp: TimeInterval
  ) -> MouthState {
    let image = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
    return analyze(image: image, timestamp: timestamp).state
  }

  /// Result with the intermediate crop, for development tools and tests.
  public struct Detailed {
    public var state: MouthState
    /// The model input (BGRA, `cropSide` square). Nil when no landmarks were found.
    public var crop: CVPixelBuffer?
    public var landmarks: FaceLandmarkPoints?
  }

  /// Analyzes an upright image (origin lower left).
  public func analyze(image input: CIImage, timestamp: TimeInterval)
    -> Detailed
  {
    lock.lock()
    defer { lock.unlock() }
    let image = input.transformed(
      by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
    let size = image.extent.size
    let state = MouthState(timestamp: timestamp, visibility: .unclear(.noFace))

    // 1. Face landmarks (revision 3 is pinned so device crops match the training crops).
    let request = VNDetectFaceLandmarksRequest()
    request.revision = VNDetectFaceLandmarksRequestRevision3
    let handler = VNImageRequestHandler(ciImage: image, orientation: .up, options: [:])
    guard (try? handler.perform([request])) != nil,
      let faces = request.results, faces.count == 1, let face = faces.first,
      let landmarks = face.landmarks
    else { return Detailed(state: state, crop: nil, landmarks: nil) }

    func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
      region?.pointsInImage(imageSize: size) ?? []
    }
    let lm = FaceLandmarkPoints(
      outerLips: points(landmarks.outerLips), innerLips: points(landmarks.innerLips),
      leftEye: points(landmarks.leftEye), rightEye: points(landmarks.rightEye),
      faceContour: points(landmarks.faceContour))
    return analyzeLandmarks(lm, in: image, timestamp: timestamp, yaw: face.yaw?.doubleValue,
      pitch: face.pitch?.doubleValue, confidence: landmarks.confidence)
  }

  func analyzeLandmarks(_ lm: FaceLandmarkPoints, in image: CIImage, timestamp: TimeInterval,
    yaw: Double?, pitch: Double?, confidence: Float) -> Detailed
  {
    var state = MouthState(timestamp: timestamp, visibility: .unclear(.poorPose), yaw: yaw, pitch: pitch)
    let size = image.extent.size
    guard let geometry = MouthGeometry(lm) else {
      state.visibility = .unclear(.poorPose)
      return Detailed(state: state, crop: nil, landmarks: lm)
    }
    state.geometry = geometry

    // 2. Crop.
    let region = MouthCropRegion(geometry)
    let crop = render(image: image, region: region)
    let stats = crop.flatMap(Self.luminanceStats)
    state.cropLuminance = stats?.mean

    // 3. Gates, cheapest first.
    guard let rawYaw = state.yaw, rawYaw.isFinite, let rawPitch = state.pitch, rawPitch.isFinite,
      confidence.isFinite, confidence >= limits.minLandmarkConfidence,
      confidence > 0
    else {
      state.visibility = .unclear(.poorPose)
      return Detailed(state: state, crop: crop, landmarks: lm)
    }
    let yaw = abs(rawYaw)
    let pitch = abs(rawPitch)
    let poseFactor = max(0, 1 - pow(max(yaw / limits.maxYaw, pitch / limits.maxPitch), 2))
    let faceConfidence = Double(confidence)
    state.confidence = faceConfidence * poseFactor
    if !state.confidence.isFinite || state.confidence <= 0 || yaw > limits.maxYaw || pitch > limits.maxPitch || abs(geometry.roll) > limits.maxRoll {
      state.visibility = .unclear(.poorPose)
    } else if geometry.interocularPixels < limits.minInterocularPixels
      || region.fractionInside(imageWidth: size.width, imageHeight: size.height) < limits.minCropInside
    {
      state.visibility = .unclear(.mouthTooSmall)
    } else if let stats, stats.mean < limits.minLuminance || stats.spread < limits.minLuminanceSpread {
      state.visibility = .unclear(.tooDark)
    } else if stats == nil {
      state.visibility = .unclear(.occluded)
    } else {
      state.visibility = .clear
    }
    guard state.visibility == .clear, let crop else {
      return Detailed(state: state, crop: crop, landmarks: lm)
    }

    // 4. Image model.
    guard let classifier else {
      state.visibility = .unclear(.geometryOnly)
      return Detailed(state: state, crop: crop, landmarks: lm)
    }
    if let estimate = try? classifier.estimate(crop: crop) {
      state.articulators = estimate
      state.confidence *= estimate.mouthVisible
      if estimate.mouthVisible < limits.minMouthVisible {
        state.visibility = .unclear(.occluded)
      }
    } else {
      state.visibility = .unclear(.predictionUnavailable)
    }
    return Detailed(state: state, crop: crop, landmarks: lm)
  }

  /// Renders the eye-aligned mouth crop into a BGRA buffer.
  public func render(image: CIImage, region: MouthCropRegion) -> CVPixelBuffer? {
    let side = Self.cropSide
    guard let pool = cropPool else { return nil }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    guard let buffer else { return nil }
    let transformed = image.clampedToExtent()
      .transformed(by: region.transform(outputSide: Double(side)))
      .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
    context.render(
      transformed, to: buffer, bounds: CGRect(x: 0, y: 0, width: side, height: side),
      colorSpace: colorSpace)
    return buffer
  }

  /// Mean and standard deviation of Rec. 601 luma (0–1) over a BGRA buffer.
  static func luminanceStats(_ buffer: CVPixelBuffer) -> (mean: Double, spread: Double)? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
    guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    var sum = 0.0
    var sumSquares = 0.0
    for y in 0..<height {
      let row = bytes + y * stride
      for x in 0..<width {
        let p = row + x * 4
        let luma = (0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2])) / 255
        sum += luma
        sumSquares += luma * luma
      }
    }
    let n = Double(width * height)
    let mean = sum / n
    return (mean, sqrt(max(0, sumSquares / n - mean * mean)))
  }
}
