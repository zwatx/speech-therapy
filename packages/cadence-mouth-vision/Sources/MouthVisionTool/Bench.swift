import CadenceMouthVision
import CoreImage
import CoreML
import Foundation

/// Runs the model on saved crops (JPEG paths, one per line) and writes probabilities as JSONL.
func predictCrops(model: URL, info: URL, list: URL, out: URL, units: MLComputeUnits) throws {
  let classifier = try MouthClassifier(modelURL: model, infoURL: info, computeUnits: units)
  let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
  let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  let side = MouthAnalyzer.cropSide
  var buffer: CVPixelBuffer?
  CVPixelBufferCreate(
    nil, side, side, kCVPixelFormatType_32BGRA,
    [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &buffer)
  guard let buffer else { throw ToolError.message("buffer") }
  let paths = try String(contentsOf: list, encoding: .utf8).split(separator: "\n").map(String.init)
  var lines: [String] = []
  for path in paths where !path.isEmpty {
    guard let image = CIImage(contentsOf: URL(filePath: path)) else {
      throw ToolError.message("cannot read \(path)")
    }
    context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: side, height: side), colorSpace: sRGB)
    let p = try classifier.probabilities(crop: buffer)
    let json = try JSONSerialization.data(withJSONObject: ["path": path, "p": p], options: [.sortedKeys])
    lines.append(String(decoding: json, as: UTF8.self))
  }
  try (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
}

/// Latency of the full pipeline and of the model alone on frames of one video.
func bench(model: URL, info: URL, video: URL, units: MLComputeUnits) async throws {
  let classifier = try MouthClassifier(modelURL: model, infoURL: info, computeUnits: units)
  let analyzer = MouthAnalyzer(classifier: classifier)
  var frames = try await VideoFrames(url: video)
  var images: [CIImage] = []
  while let f = frames.next() {
    // Materialize so decoding isn't timed.
    let ctx = CIContext()
    if let cg = ctx.createCGImage(f.image, from: f.image.extent) { images.append(CIImage(cgImage: cg)) }
  }
  guard !images.isEmpty else { throw ToolError.message("no frames") }
  // Warm up.
  var crops: [CVPixelBuffer] = []
  for image in images.prefix(5) {
    let d = analyzer.analyze(image: image, timestamp: 0)
    if let c = d.crop { crops.append(c) }
  }
  var full: [Double] = []
  var modelOnly: [Double] = []
  let clock = ContinuousClock()
  for round in 0..<3 {
    for (i, image) in images.enumerated() {
      let start = clock.now
      let d = analyzer.analyze(image: image, timestamp: Double(i))
      full.append((clock.now - start).seconds)
      if round == 0, let c = d.crop { crops.append(c) }
    }
  }
  for _ in 0..<5 {
    for crop in crops {
      let start = clock.now
      _ = try classifier.probabilities(crop: crop)
      modelOnly.append((clock.now - start).seconds)
    }
  }
  func describe(_ xs: [Double]) -> String {
    let s = xs.sorted()
    let median = s[s.count / 2] * 1000
    let p95 = s[Int(Double(s.count - 1) * 0.95)] * 1000
    return String(format: "median %.2f ms, p95 %.2f ms, n=%d", median, p95, s.count)
  }
  print("units: \(units.rawValue)")
  print("full pipeline (Vision landmarks + crop + model): \(describe(full))")
  print("model only: \(describe(modelOnly))")
}

extension Duration {
  var seconds: Double {
    let c = components
    return Double(c.seconds) + Double(c.attoseconds) / 1e18
  }
}
