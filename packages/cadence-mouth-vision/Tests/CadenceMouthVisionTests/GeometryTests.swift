import CoreGraphics
import Foundation
import Testing

@testable import CadenceMouthVision

/// A synthetic face: eyes 100 px apart at y = 300, mouth centred 120 px below the eye midpoint.
func syntheticFace(
  mouthWidth: Double = 60, outerHeight: Double = 20, innerHeight: Double = 8,
  innerWidth: Double = 40, chin: Double = 200
) -> FaceLandmarkPoints {
  func box(_ cx: Double, _ cy: Double, _ w: Double, _ h: Double) -> [CGPoint] {
    [
      CGPoint(x: cx - w / 2, y: cy), CGPoint(x: cx, y: cy + h / 2),
      CGPoint(x: cx + w / 2, y: cy), CGPoint(x: cx, y: cy - h / 2),
    ]
  }
  return FaceLandmarkPoints(
    outerLips: box(200, 180, mouthWidth, outerHeight),
    innerLips: box(200, 180, innerWidth, innerHeight),
    leftEye: box(150, 300, 20, 6), rightEye: box(250, 300, 20, 6),
    faceContour: [CGPoint(x: 120, y: 250), CGPoint(x: 200, y: 300 - chin), CGPoint(x: 280, y: 250)])
}

func transformed(_ f: FaceLandmarkPoints, _ t: CGAffineTransform) -> FaceLandmarkPoints {
  FaceLandmarkPoints(
    outerLips: f.outerLips.map { $0.applying(t) }, innerLips: f.innerLips.map { $0.applying(t) },
    leftEye: f.leftEye.map { $0.applying(t) }, rightEye: f.rightEye.map { $0.applying(t) },
    faceContour: f.faceContour.map { $0.applying(t) })
}

func close(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) <= tol }

@Suite struct GeometryTests {
  @Test func knownValues() throws {
    let g = try #require(MouthGeometry(syntheticFace()))
    #expect(close(g.interocularPixels, 100))
    #expect(close(g.lipSpread, 0.6))
    #expect(close(g.outerHeight, 0.2))
    #expect(close(g.aperture, 0.08))
    #expect(close(g.innerWidth, 0.4))
    #expect(close(g.innerArea, 0.4 * 0.08 / 2))  // rhombus
    #expect(close(g.roundingProxy, 0.2 / 0.6))
    #expect(close(g.chinDrop ?? -1, 2.0))
    #expect(close(g.roll, 0))
    #expect(close(g.mouthCenterX, 200) && close(g.mouthCenterY, 180))
  }

  @Test func invariantToTranslationScaleAndRoll() throws {
    let base = try #require(MouthGeometry(syntheticFace()))
    let t = CGAffineTransform(translationX: -200, y: -240)
      .concatenating(CGAffineTransform(rotationAngle: 0.35))
      .concatenating(CGAffineTransform(scaleX: 2.5, y: 2.5))
      .concatenating(CGAffineTransform(translationX: 900, y: 700))
    let g = try #require(MouthGeometry(transformed(syntheticFace(), t)))
    #expect(close(g.lipSpread, base.lipSpread))
    #expect(close(g.aperture, base.aperture))
    #expect(close(g.roundingProxy, base.roundingProxy))
    #expect(close(g.innerArea, base.innerArea))
    #expect(close(g.chinDrop!, base.chinDrop!))
    #expect(close(g.roll, 0.35))
    #expect(close(g.interocularPixels, 250))
  }

  @Test func eyeNamingDoesNotMatter() throws {
    var f = syntheticFace()
    swap(&f.leftEye, &f.rightEye)
    let g = try #require(MouthGeometry(f))
    #expect(close(g.lipSpread, 0.6) && close(g.roll, 0))
  }

  @Test func featuresMoveTheRightWay() throws {
    let rest = try #require(MouthGeometry(syntheticFace()))
    let smile = try #require(MouthGeometry(syntheticFace(mouthWidth: 80)))
    let round = try #require(MouthGeometry(syntheticFace(mouthWidth: 40, outerHeight: 28)))
    let closed = try #require(MouthGeometry(syntheticFace(innerHeight: 0.5)))
    let jawDown = try #require(MouthGeometry(syntheticFace(chin: 230)))
    #expect(smile.lipSpread > rest.lipSpread)
    #expect(round.roundingProxy > rest.roundingProxy && round.lipSpread < rest.lipSpread)
    #expect(closed.aperture < 0.01)
    #expect(jawDown.chinDrop! > rest.chinDrop!)
  }

  @Test func rejectsBadLandmarks() {
    var few = syntheticFace()
    few.outerLips = Array(few.outerLips.prefix(2))
    #expect(MouthGeometry(few) == nil)

    var nan = syntheticFace()
    nan.innerLips[0].x = .nan
    #expect(MouthGeometry(nan) == nil)

    var noEyes = syntheticFace()
    noEyes.leftEye = []
    #expect(MouthGeometry(noEyes) == nil)

    // Upside down: mouth above the eyes.
    let flipped = transformed(syntheticFace(), CGAffineTransform(scaleX: 1, y: -1))
    #expect(MouthGeometry(flipped) == nil)

    // Rolled past the supported range (eye line near vertical).
    let rolled = transformed(syntheticFace(), CGAffineTransform(rotationAngle: 1.2))
    #expect(MouthGeometry(rolled) == nil)
  }

  @Test func contourIsOptional() throws {
    var f = syntheticFace()
    f.faceContour = []
    let g = try #require(MouthGeometry(f))
    #expect(g.chinDrop == nil)
  }
}

@Suite struct CropRegionTests {
  @Test func mapsMouthToCropCentre() throws {
    let g = try #require(MouthGeometry(syntheticFace()))
    let region = MouthCropRegion(g)
    #expect(close(region.side, 125))
    #expect(close(region.centerY, 180 - 8))  // shifted down by 0.08 IOD
    let t = region.transform(outputSide: 128)
    let c = CGPoint(x: region.centerX, y: region.centerY).applying(t)
    #expect(close(c.x, 64, 1e-9) && close(c.y, 64, 1e-9))
    let edge = CGPoint(x: region.centerX + 62.5, y: region.centerY).applying(t)
    #expect(close(edge.x, 128, 1e-9))
  }

  @Test func rollIsRemovedInTheCrop() throws {
    let t = CGAffineTransform(translationX: -200, y: -240)
      .concatenating(CGAffineTransform(rotationAngle: 0.3))
      .concatenating(CGAffineTransform(translationX: 500, y: 500))
    let f = transformed(syntheticFace(), t)
    let g = try #require(MouthGeometry(f))
    let region = MouthCropRegion(g)
    let m = region.transform(outputSide: 128)
    // The two outer-lip corners land on one horizontal line in the crop.
    let left = f.outerLips[0].applying(m)
    let right = f.outerLips[2].applying(m)
    #expect(close(left.y, right.y, 1e-6))
    #expect(right.x > left.x)
    // Mouth is above the crop centre by the down-shift.
    #expect(close(left.y, 64 + 0.08 * 100 * 128 / 125, 1e-6))
  }

  @Test func fractionInside() {
    let inside = MouthCropRegion(centerX: 100, centerY: 100, side: 50, roll: 0)
    #expect(close(inside.fractionInside(imageWidth: 400, imageHeight: 400), 1))
    let half = MouthCropRegion(centerX: 0, centerY: 100, side: 50, roll: 0)
    #expect(close(half.fractionInside(imageWidth: 400, imageHeight: 400), 0.5))
    let out = MouthCropRegion(centerX: -100, centerY: 100, side: 50, roll: 0)
    #expect(out.fractionInside(imageWidth: 400, imageHeight: 400) == 0)
  }
}
