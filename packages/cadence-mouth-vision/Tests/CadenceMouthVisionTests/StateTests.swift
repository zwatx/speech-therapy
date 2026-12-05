import CoreImage
import CoreVideo
import Foundation
import Testing

@testable import CadenceMouthVision

let outputs = ArticulatorLabel.allCases.map(\.rawValue) + ["mouth_visible"]

func info(seen: Double = 0.8, notSeen: Double = 0.2) -> MouthModelInfo {
  MouthModelInfo(
    version: "test", inputName: "image", outputName: "probabilities", inputSide: 128,
    outputs: outputs,
    thresholds: Dictionary(
      uniqueKeysWithValues: ArticulatorLabel.allCases.map {
        ($0.rawValue, MouthModelInfo.Thresholds(seen: seen, notSeen: notSeen))
      }))
}

@Suite struct ThresholdTests {
  @Test func threeWayReadings() throws {
    let e = try #require(info().estimate(from: [0.9, 0.1, 0.5, 0.8, 0.2, 0.79, 0.21, 0.95]))
    #expect(e.reading(.teethUpperVisible) == .seen)
    #expect(e.reading(.teethLowerVisible) == .notSeen)
    #expect(e.reading(.tongueVisible) == .unsure)
    #expect(e.reading(.tongueBetweenTeeth) == .seen)  // at the threshold
    #expect(e.reading(.lowerLipUnderUpperTeeth) == .notSeen)  // at the threshold
    #expect(e.reading(.lipsClosed) == .unsure)
    #expect(e.reading(.lipsRounded) == .unsure)
    #expect(close(e.mouthVisible, 0.95))
    #expect(e.probabilities.count == 7)
  }

  @Test func badOutputs() {
    #expect(info().estimate(from: [0.5]) == nil)
    let e = info().estimate(from: [.nan, 2, -1, 0.5, 0.5, 0.5, 0.5, 0.5])
    #expect(e == nil)
    var malformed = info()
    malformed.outputs.removeLast()
    #expect(malformed.estimate(from: Array(repeating: 0.5, count: 7)) == nil)
    malformed = info()
    malformed.outputs.swapAt(0, 1)
    #expect(malformed.estimate(from: Array(repeating: 0.5, count: 8)) == nil)
    #expect(info(seen: 0.2, notSeen: 0.8).estimate(from: Array(repeating: 0.5, count: 8)) == nil)
  }

  @Test func infoDecodesSnakeCase() throws {
    let json = """
      {"version":"v","input_name":"image","output_name":"probabilities","input_side":128,
       "outputs":["lips_closed","mouth_visible"],
       "thresholds":{"lips_closed":{"seen":0.7,"not_seen":0.1}}}
      """
    let i = try JSONDecoder().decode(MouthModelInfo.self, from: Data(json.utf8))
    #expect(i.thresholds["lips_closed"] == .init(seen: 0.7, notSeen: 0.1))
    #expect(i.estimate(from: [0.75, 0.3]) == nil)
  }

  @Test func unclearFramesAreNeverANo() {
    let e = info().estimate(from: [0.0, 0, 0, 0, 0, 0, 0, 1])!
    let unclear = MouthState(timestamp: 0, visibility: .unclear(.tooDark), articulators: e)
    #expect(unclear.reading(.lipsClosed) == .unsure)
    let clear = MouthState(timestamp: 0, visibility: .clear, articulators: e)
    #expect(clear.reading(.lipsClosed) == .notSeen)
    let noModel = MouthState(timestamp: 0, visibility: .clear)
    #expect(noModel.reading(.lipsClosed) == .unsure)
  }
}

func solidBuffer(_ side: Int, gray: UInt8) -> CVPixelBuffer {
  var buffer: CVPixelBuffer?
  CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &buffer)
  CVPixelBufferLockBaseAddress(buffer!, [])
  memset(CVPixelBufferGetBaseAddress(buffer!), Int32(gray), CVPixelBufferGetDataSize(buffer!))
  CVPixelBufferUnlockBaseAddress(buffer!, [])
  return buffer!
}

@Suite struct AnalyzerTests {
  @Test func noFaceInABlankFrame() {
    let analyzer = MouthAnalyzer(classifier: nil)
    let state = analyzer.analyze(pixelBuffer: solidBuffer(256, gray: 128), timestamp: 1.5)
    #expect(state.visibility == .unclear(.noFace))
    #expect(state.timestamp == 1.5)
    #expect(state.geometry == nil && state.articulators == nil)
    #expect(state.reading(.teethUpperVisible) == .unsure)
  }

  @Test func geometryWithoutCompleteEvidenceAbstains() throws {
    let analyzer = MouthAnalyzer(classifier: nil)
    let landmarks = syntheticFace(chin: 210)
    let generator = try #require(CIFilter(name: "CICheckerboardGenerator"))
    generator.setValue(8, forKey: "inputWidth")
    let image = try #require(generator.outputImage).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 600))
    func status(_ yaw: Double?, _ pitch: Double?, _ confidence: Float) -> MouthState.Visibility {
      analyzer.analyzeLandmarks(landmarks, in: image, timestamp: 0, yaw: yaw,
        pitch: pitch, confidence: confidence).state.visibility
    }
    #expect(status(nil, 0, 1) == .unclear(.poorPose))
    #expect(status(0, .nan, 1) == .unclear(.poorPose))
    #expect(status(0, 0, 0.01) == .unclear(.poorPose))
    #expect(status(0, 0, 1) == .unclear(.geometryOnly))
  }

  @Test func luminance() throws {
    let s = try #require(MouthAnalyzer.luminanceStats(solidBuffer(16, gray: 51)))
    #expect(close(s.mean, 0.2, 1e-3) && s.spread < 1e-6)
  }

  @Test func cropRendersAtModelSize() throws {
    let analyzer = MouthAnalyzer(classifier: nil)
    let image = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(
      to: CGRect(x: 0, y: 0, width: 400, height: 400))
    let crop = try #require(
      analyzer.render(image: image, region: MouthCropRegion(centerX: 200, centerY: 200, side: 100, roll: 0.2)))
    #expect(CVPixelBufferGetWidth(crop) == 128 && CVPixelBufferGetHeight(crop) == 128)
    CVPixelBufferLockBaseAddress(crop, .readOnly)
    let p = CVPixelBufferGetBaseAddress(crop)!.assumingMemoryBound(to: UInt8.self)
    #expect(p[2] > 240 && p[1] < 15 && p[0] < 15)  // BGRA red
    CVPixelBufferUnlockBaseAddress(crop, .readOnly)
  }
}

@Suite struct JawTests {
  @Test func prefersARKitThenLandmarks() throws {
    let g = try #require(MouthGeometry(syntheticFace(chin: 210)))
    var s = MouthState(timestamp: 0, visibility: .clear, geometry: g, jawOpenARKit: 0.4)
    #expect(s.jawOpening == JawOpening(value: 0.4, source: .arkit))
    s.jawOpenARKit = nil
    #expect(s.jawOpening?.source == .lipAperture)
    #expect(abs((s.jawOpening?.value ?? 0) - 0.08) < 1e-9)
    s.visibility = .unclear(.tooDark)
    #expect(s.jawOpening == nil)
  }
}

@Suite struct ConcurrencyTests {
  @Test func sharedAnalyzerAcrossThreads() async {
    let analyzer = MouthAnalyzer(classifier: nil)
    let results = await withTaskGroup(of: MouthState.Visibility.self) { group in
      for i in 0..<8 {
        group.addTask {
          analyzer.analyze(pixelBuffer: solidBuffer(64, gray: UInt8(i * 20)), timestamp: Double(i)).visibility
        }
      }
      var out: [MouthState.Visibility] = []
      for await v in group { out.append(v) }
      return out
    }
    #expect(results.count == 8)
    #expect(results.allSatisfy { $0 == .unclear(.noFace) })
  }
}

@Suite struct CaptureTests {
  @MainActor @Test func dropsBusyAndExpiredAttempts() throws {
    var slot = CaptureSlot()
    let anchor = UUID()
    slot.start(anchor: anchor, hostTime: 10)
    #expect(slot.admit(anchor: UUID(), timestamp: 11) == nil)
    #expect(slot.admit(anchor: anchor, timestamp: 9) == nil)
    let firstTicket = slot.admit(anchor: anchor, timestamp: 11)
    let first = try #require(firstTicket)
    #expect(slot.admit(anchor: anchor, timestamp: 12) == nil)
    slot.stop()
    slot.start(anchor: anchor, hostTime: 13)
    #expect(slot.admit(anchor: anchor, timestamp: 14) == nil)
    let stale = slot.finish(first)
    #expect(!stale)
    let nextTicket = slot.admit(anchor: anchor, timestamp: 15)
    let next = try #require(nextTicket)
    let current = slot.finish(next)
    #expect(current)
    #expect(slot.admit(anchor: anchor, timestamp: 15) == nil)
  }

  @Test func rejectsDifferentFace() {
    let landmarks = syntheticFace(chin: 210)
    let eyes = [landmarks.rightEye, landmarks.leftEye].map(MouthGeometry.centroid)
    #expect(eyesMatch(eyes, landmarks: landmarks))
    #expect(!eyesMatch(eyes.map { CGPoint(x: $0.x + 200, y: $0.y) }, landmarks: landmarks))
    #expect(!eyesMatch([], landmarks: landmarks))
  }

  @Test func simultaneousFirstRenders() async {
    let analyzer = MouthAnalyzer(classifier: nil)
    await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<16 {
        group.addTask {
          let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
          let region = MouthCropRegion(centerX: 16, centerY: 16, side: 16, roll: 0)
          return analyzer.render(image: image, region: region).map { CVPixelBufferGetWidth($0) == 128 } ?? false
        }
      }
      for await rendered in group { #expect(rendered) }
    }
  }
}
