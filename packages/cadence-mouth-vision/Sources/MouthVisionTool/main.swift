import CadenceMouthVision
import CoreImage
import CoreML
import Foundation

// mouth-vision-tool: development tool for the mouth vision pipeline (macOS only).
//
//   extract <video-dir> <out-dir> <name>...   crops (JPEG) + per-frame JSONL, geometry only
//   demo ...                                    see Demo.swift
//   bench ...                                   see Bench.swift

let usage = """
  usage:
    mouth-vision-tool extract <video-dir> <out-dir> <video-name>...
    mouth-vision-tool extract-list <video-dir> <out-dir> <names-file>
    mouth-vision-tool demo <video> <out.mov> [--model <mlmodelc> --info <json>]
    mouth-vision-tool predict-crops <mlmodelc> <info.json> <crop-list-file> <out.jsonl> [cpu|gpu|ane|all]
    mouth-vision-tool bench <mlmodelc> <info.json> <video> [cpu|gpu|ane|all]
    mouth-vision-tool stress <mlmodelc> <info.json> <video>...
  """

func encoder() -> JSONEncoder {
  let e = JSONEncoder()
  e.outputFormatting = [.sortedKeys]
  return e
}

func extract(videoDir: URL, outDir: URL, names: [String]) async throws {
  let analyzer = MouthAnalyzer(classifier: nil)
  let context = CIContext()
  let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  let fm = FileManager.default
  for name in names {
    let base = (name as NSString).deletingPathExtension
    let talker = String(base.split(separator: "_").first ?? "unknown")
    let cropDir = outDir.appending(path: "crops/\(talker)/\(base)")
    let metaURL = outDir.appending(path: "frames/\(talker)/\(base).jsonl")
    if fm.fileExists(atPath: metaURL.path)
      || fm.fileExists(atPath: metaURL.deletingPathExtension().appendingPathExtension("failed").path)
    {
      continue  // resumable
    }
    try fm.createDirectory(at: cropDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: metaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    var frames: VideoFrames
    do {
      frames = try await VideoFrames(url: videoDir.appending(path: name))
    } catch {
      // Damaged source file: record and continue.
      FileHandle.standardError.write(Data("skip \(name): \(error)\n".utf8))
      try "\(error)\n".write(
        to: metaURL.deletingPathExtension().appendingPathExtension("failed"), atomically: true,
        encoding: .utf8)
      continue
    }
    var lines: [String] = []
    var index = 0
    while let frame = frames.next() {
      // MV_SCALE (development only): downscale frames to simulate a smaller face in the image.
      let scale = Double(ProcessInfo.processInfo.environment["MV_SCALE"] ?? "") ?? 1
      let image = scale == 1 ? frame.image : frame.image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      let detailed = analyzer.analyze(image: image, timestamp: frame.time)
      var row: [String: Any] = [
        "video": base, "frame": index, "t": frame.time,
        "visibility": visibilityString(detailed.state.visibility),
        "image_w": image.extent.width, "image_h": image.extent.height,
      ]
      if let g = detailed.state.geometry {
        row["geometry"] = try JSONSerialization.jsonObject(with: encoder().encode(g))
      }
      if let y = detailed.state.yaw { row["yaw"] = y }
      if let p = detailed.state.pitch { row["pitch"] = p }
      if let l = detailed.state.cropLuminance { row["luminance"] = l }
      row["confidence"] = detailed.state.confidence
      if let crop = detailed.crop {
        let file = String(format: "%04d.jpg", index)
        let data = context.jpegRepresentation(
          of: CIImage(cvPixelBuffer: crop), colorSpace: sRGB,
          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
        try data?.write(to: cropDir.appending(path: file))
        row["crop"] = "\(talker)/\(base)/\(file)"
      }
      let json = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
      lines.append(String(decoding: json, as: UTF8.self))
      index += 1
    }
    try (lines.joined(separator: "\n") + "\n").write(to: metaURL, atomically: true, encoding: .utf8)
  }
}

func visibilityString(_ v: MouthState.Visibility) -> String {
  switch v {
  case .clear: "clear"
  case .unclear(let reason): reason.rawValue
  }
}

func computeUnits(_ s: String?) -> MLComputeUnits {
  switch s {
  case "cpu": .cpuOnly
  case "gpu": .cpuAndGPU
  case "ane": .cpuAndNeuralEngine
  default: .all
  }
}

let args = Array(CommandLine.arguments.dropFirst())
do {
  switch args.first {
  case "extract" where args.count >= 4:
    try await extract(
      videoDir: URL(filePath: args[1]), outDir: URL(filePath: args[2]), names: Array(args[3...]))
  case "extract-list" where args.count == 4:
    let names = try String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n")
      .map(String.init).filter { !$0.isEmpty }
    try await extract(videoDir: URL(filePath: args[1]), outDir: URL(filePath: args[2]), names: names)
  case "demo" where args.count >= 3:
    try await runDemo(Array(args.dropFirst()))
  case "predict-crops" where args.count >= 5:
    try predictCrops(
      model: URL(filePath: args[1]), info: URL(filePath: args[2]), list: URL(filePath: args[3]),
      out: URL(filePath: args[4]), units: computeUnits(args.count > 5 ? args[5] : nil))
  case "bench" where args.count >= 4:
    try await bench(
      model: URL(filePath: args[1]), info: URL(filePath: args[2]), video: URL(filePath: args[3]),
      units: computeUnits(args.count > 4 ? args[4] : nil))
  case "stress" where args.count >= 4:
    try await stress(
      model: URL(filePath: args[1]), info: URL(filePath: args[2]),
      videos: args[3...].map { URL(filePath: $0) })
  default:
    print(usage)
    exit(2)
  }
} catch {
  FileHandle.standardError.write(Data("error: \(error)\n".utf8))
  exit(1)
}
