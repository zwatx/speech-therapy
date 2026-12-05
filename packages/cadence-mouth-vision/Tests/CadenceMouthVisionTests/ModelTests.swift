import CoreML
import CoreVideo
import Foundation
import Testing

@testable import CadenceMouthVision

/// The same deterministic pattern the Python parity script feeds PyTorch (no face data).
func syntheticPattern() -> CVPixelBuffer {
  let side = MouthAnalyzer.cropSide
  var buffer: CVPixelBuffer?
  CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &buffer)
  CVPixelBufferLockBaseAddress(buffer!, [])
  let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
  let stride = CVPixelBufferGetBytesPerRow(buffer!)
  for y in 0..<side {
    for x in 0..<side {
      let p = base + y * stride + x * 4
      p[0] = UInt8((x + y) % 256)  // B
      p[1] = UInt8((2 * y) % 256)  // G
      p[2] = UInt8((2 * x) % 256)  // R
      p[3] = 255
    }
  }
  CVPixelBufferUnlockBaseAddress(buffer!, [])
  return buffer!
}

struct Fixture: Decodable {
  let pytorch: [Double]
  let outputs: [String]
}

@Suite struct ModelTests {
  @Test func bundledModelLoadsWithMetadata() throws {
    let classifier = try MouthClassifier(computeUnits: .cpuOnly)
    #expect(classifier.info.outputs == ArticulatorLabel.allCases.map(\.rawValue) + ["mouth_visible"])
    #expect(classifier.info.inputSide == MouthAnalyzer.cropSide)
    for label in ArticulatorLabel.allCases {
      let t = try #require(classifier.info.thresholds[label.rawValue])
      #expect(t.notSeen <= t.seen)
    }
    let shown = ArticulatorLabel.allCases.filter(classifier.info.isRecommendedForDisplay)
    #expect(shown.isEmpty)
  }

  @Test func rejectsWrongCropAndPreservesDeployedCutoffs() throws {
    let classifier = try MouthClassifier(computeUnits: .cpuOnly)
    #expect(throws: MouthVisionError.invalidCrop) {
      try classifier.estimate(crop: solidBuffer(32, gray: 127))
    }
    let threshold = try #require(classifier.info.thresholds["teeth_upper_visible"])
    #expect(threshold.seen == 0.29293093085289)
    #expect(threshold.notSeen == threshold.seen.nextDown)
    let notice = try MouthClassifier.attribution()
    #expect(notice.contains("https://creativecommons.org/licenses/by/4.0/"))
  }

  @Test(arguments: [MLComputeUnits.cpuOnly, .all])
  func matchesPyTorchOnSyntheticPattern(units: MLComputeUnits) throws {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/synthetic", withExtension: "json"))
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    let classifier = try MouthClassifier(computeUnits: units)
    #expect(fixture.outputs == classifier.info.outputs)
    let p = try classifier.probabilities(crop: syntheticPattern())
    #expect(p.count == fixture.pytorch.count)
    for (a, b) in zip(p, fixture.pytorch) {
      #expect(abs(a - b) < 0.02, "Core ML \(a) vs PyTorch \(b)")
    }
  }
}
