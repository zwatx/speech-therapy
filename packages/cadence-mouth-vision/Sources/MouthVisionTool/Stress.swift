import CadenceMouthVision
import CoreImage
import CoreML
import Foundation

/// Gate check on real frames: applies degradations to every frame of the given videos and
/// tallies the analyzer's visibility. Prints one JSON object.
///
///   stress <mlmodelc> <info.json> <video>...
func stress(model: URL, info: URL, videos: [URL]) async throws {
  let classifier = try MouthClassifier(modelURL: model, infoURL: info)
  let analyzer = MouthAnalyzer(classifier: classifier)
  let context = CIContext()
  typealias Transform = (CIImage) -> CIImage
  let transforms: [(String, Transform)] = [
    ("original", { $0 }),
    ("dark_x0.06", { $0.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.0, kCIInputContrastKey: 1.0]).applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.06, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.06, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0.06, w: 0)]) }),
    ("rotated_90", { img in img.transformed(by: CGAffineTransform(rotationAngle: .pi / 2)) }),
    ("upside_down", { img in img.transformed(by: CGAffineTransform(rotationAngle: .pi)) }),
    ("tiny_x0.15", { img in img.transformed(by: CGAffineTransform(scaleX: 0.15, y: 0.15)) }),
    ("blur_r12", { img in img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 12]).cropped(to: img.extent) }),
  ]
  var tallies: [String: [String: Int]] = [:]
  var occlusionTally: [String: Int] = [:]
  var frames = 0
  for url in videos {
    var reader = try await VideoFrames(url: url)
    while let f = reader.next() {
      frames += 1
      // Materialize once.
      guard let cg = context.createCGImage(f.image, from: f.image.extent) else { continue }
      let base = CIImage(cgImage: cg)
      for (name, t) in transforms {
        var img = t(base)
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        let s = analyzer.analyze(image: img, timestamp: f.time).state
        tallies[name, default: [:]][label(s.visibility), default: 0] += 1
      }
      // Occlusion: cover the lip region (found on the clean frame) with a flat skin-coloured box.
      let clean = analyzer.analyze(image: base, timestamp: f.time)
      if let g = clean.state.geometry {
        let side = g.interocularPixels * 0.9
        let rect = CGRect(x: g.mouthCenterX - side / 2, y: g.mouthCenterY - side * 0.4, width: side, height: side * 0.8)
        let skin = CIImage(color: CIColor(red: 0.85, green: 0.65, blue: 0.55)).cropped(to: rect)
        let covered = skin.composited(over: base)
        let s = analyzer.analyze(image: covered, timestamp: f.time).state
        occlusionTally[label(s.visibility), default: 0] += 1
      }
    }
  }
  tallies["mouth_covered"] = occlusionTally
  let json = try JSONSerialization.data(withJSONObject: ["frames": frames, "visibility": tallies], options: [.prettyPrinted, .sortedKeys])
  print(String(decoding: json, as: UTF8.self))
}

private func label(_ v: MouthState.Visibility) -> String {
  switch v {
  case .clear: "clear"
  case .unclear(let r): r.rawValue
  }
}
