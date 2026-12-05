import CoreGraphics
import Foundation

/// Face landmark points in image pixels, origin lower left (Vision and Core Image convention).
nonisolated public struct FaceLandmarkPoints: Sendable, Equatable {
  public var outerLips: [CGPoint]
  public var innerLips: [CGPoint]
  public var leftEye: [CGPoint]
  public var rightEye: [CGPoint]
  public var faceContour: [CGPoint]

  public init(
    outerLips: [CGPoint], innerLips: [CGPoint], leftEye: [CGPoint], rightEye: [CGPoint],
    faceContour: [CGPoint] = []
  ) {
    self.outerLips = outerLips
    self.innerLips = innerLips
    self.leftEye = leftEye
    self.rightEye = rightEye
    self.faceContour = faceContour
  }
}

/// Geometric lip and jaw measures from 2D landmarks. Lengths are in inter-ocular distances
/// (eye-centre to eye-centre), so they don't depend on how far the face is from the camera,
/// and they are measured in the eye-aligned frame, so head roll is removed. They are visible
/// contour observations, not millimetres, and they don't correct yaw or pitch.
nonisolated public struct MouthGeometry: Sendable, Equatable, Codable {
  /// Eye-centre distance in image pixels.
  public var interocularPixels: Double
  /// Head roll from the eye line, radians (counter-clockwise positive in a y-up image).
  public var roll: Double
  /// Outer-lip centroid in image pixels (y up).
  public var mouthCenterX: Double
  public var mouthCenterY: Double

  /// Lip spread: outer lip width / inter-ocular distance. Larger when smiling ("ee").
  public var lipSpread: Double
  /// Outer lip height / inter-ocular distance.
  public var outerHeight: Double
  /// Mouth aperture: inner lip opening height / inter-ocular distance. Near 0 when the lips touch.
  public var aperture: Double
  /// Inner lip opening width / inter-ocular distance.
  public var innerWidth: Double
  /// Inner opening area / inter-ocular distance squared.
  public var innerArea: Double
  /// Rounding proxy: outer height / outer width. Rises as the lips narrow and push forward
  /// ("oo"); only meaningful against the same person's rest value.
  public var roundingProxy: Double
  /// Distance from the eye line down to the lowest face-contour point (chin), in inter-ocular
  /// distances. Diagnostic only: Vision's jaw contour barely tracked jaw opening on held-out
  /// adult video (see RESULTS.md); use ARKit `jawOpen` or `aperture` instead.
  public var chinDrop: Double?

  /// Computes geometry, or nil when the landmarks are missing, degenerate, or upside down.
  public init?(_ points: FaceLandmarkPoints) {
    let groups = [points.outerLips, points.innerLips, points.leftEye, points.rightEye]
    guard points.outerLips.count >= 3, points.innerLips.count >= 3,
      !points.leftEye.isEmpty, !points.rightEye.isEmpty,
      groups.joined().allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
      points.faceContour.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { return nil }

    let a = Self.centroid(points.leftEye)
    let b = Self.centroid(points.rightEye)
    // Image-left eye first; Vision's anatomical naming is immaterial (and flips when mirrored).
    let left = a.x <= b.x ? a : b
    let right = a.x <= b.x ? b : a
    let dx = Double(right.x - left.x)
    let dy = Double(right.y - left.y)
    let iod = hypot(dx, dy)
    // A near-vertical eye line makes left/right unstable: out of the supported pose range.
    guard iod.isFinite, iod > 1e-6, dx / iod > 0.5 else { return nil }
    let origin = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
    func normalize(_ p: CGPoint) -> CGPoint {
      let x = Double(p.x - origin.x)
      let y = Double(p.y - origin.y)
      return CGPoint(x: (x * dx + y * dy) / (iod * iod), y: (-x * dy + y * dx) / (iod * iod))
    }
    let outer = points.outerLips.map(normalize)
    let inner = points.innerLips.map(normalize)
    // The mouth must be below the eyes in the eye-aligned frame.
    guard Self.centroid(outer).y < 0 else { return nil }

    let center = Self.centroid(points.outerLips)
    interocularPixels = iod
    roll = atan2(dy, dx)
    mouthCenterX = Double(center.x)
    mouthCenterY = Double(center.y)
    lipSpread = Self.width(outer)
    outerHeight = Self.height(outer)
    aperture = Self.height(inner)
    innerWidth = Self.width(inner)
    innerArea = Self.area(inner)
    roundingProxy = lipSpread > 1e-6 ? outerHeight / lipSpread : 0
    if points.faceContour.count >= 3 {
      let jaw = points.faceContour.map(normalize)
      chinDrop = -Double(jaw.map(\.y).min()!)
    } else {
      chinDrop = nil
    }
  }

  static func centroid(_ points: [CGPoint]) -> CGPoint {
    let n = CGFloat(points.count)
    return CGPoint(
      x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
  }

  static func width(_ p: [CGPoint]) -> Double {
    Double(p.map(\.x).max()! - p.map(\.x).min()!)
  }

  static func height(_ p: [CGPoint]) -> Double {
    Double(p.map(\.y).max()! - p.map(\.y).min()!)
  }

  /// Shoelace area of an ordered contour.
  static func area(_ p: [CGPoint]) -> Double {
    var sum = 0.0
    for i in p.indices {
      let next = p[(i + 1) % p.count]
      sum += Double(p[i].x * next.y - next.x * p[i].y)
    }
    return abs(sum) / 2
  }
}

/// The square region the classifier sees: centred on the outer lips, aligned with the eye line,
/// with a side proportional to the inter-ocular distance (so lip spread and jaw opening stay
/// visible as changes inside the crop rather than being normalized away).
nonisolated public struct MouthCropRegion: Sendable, Equatable {
  /// Side length relative to the inter-ocular distance.
  public static let sideInInterocular = 1.25
  /// The crop is shifted this far down (in inter-ocular distances) from the lip centroid, so an
  /// open jaw stays inside it.
  public static let downShiftInInterocular = 0.08

  public var centerX: Double
  public var centerY: Double
  public var side: Double
  public var roll: Double

  public init(centerX: Double, centerY: Double, side: Double, roll: Double) {
    self.centerX = centerX
    self.centerY = centerY
    self.side = side
    self.roll = roll
  }

  public init(_ geometry: MouthGeometry) {
    let shift = Self.downShiftInInterocular * geometry.interocularPixels
    // "Down" in the eye-aligned frame (y up): rotate (0, -shift) by roll.
    centerX = geometry.mouthCenterX + shift * sin(geometry.roll)
    centerY = geometry.mouthCenterY - shift * cos(geometry.roll)
    side = Self.sideInInterocular * geometry.interocularPixels
    roll = geometry.roll
  }

  /// Maps image pixels (y up) into crop pixels (y up, origin at the crop's lower-left corner).
  public func transform(outputSide: Double) -> CGAffineTransform {
    let scale = outputSide / side
    return CGAffineTransform(translationX: -centerX, y: -centerY)
      .concatenating(CGAffineTransform(rotationAngle: -roll))
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(CGAffineTransform(translationX: outputSide / 2, y: outputSide / 2))
  }

  /// Fraction of the crop square that lies inside an image of this size (1 = fully inside).
  public func fractionInside(imageWidth: Double, imageHeight: Double) -> Double {
    let half = side / 2
    let c = cos(roll)
    let s = sin(roll)
    let corners = [(-half, -half), (half, -half), (half, half), (-half, half)].map {
      CGPoint(x: centerX + $0.0 * c - $0.1 * s, y: centerY + $0.0 * s + $0.1 * c)
    }
    let minX = corners.map(\.x).min()!
    let maxX = corners.map(\.x).max()!
    let minY = corners.map(\.y).min()!
    let maxY = corners.map(\.y).max()!
    let w = max(0, min(maxX, imageWidth) - max(minX, 0))
    let h = max(0, min(maxY, imageHeight) - max(minY, 0))
    let total = (maxX - minX) * (maxY - minY)
    return total > 0 ? Double(w * h / total) : 0
  }
}
