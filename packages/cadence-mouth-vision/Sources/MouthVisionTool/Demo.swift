import AVFoundation
import AppKit
import CadenceMouthVision
import CoreImage
import CoreText
import Foundation

/// Annotated demo video: each frame with the mouth crop box, the crop enlarged, per-label
/// readings with model probabilities, geometry, and (optionally) the aligned phone.
///
///   demo <video> <out.mov> --model <mlmodelc> --info <json> [--align <alignment.json>]
///        [--stills <dir>] [--every N] [--jsonl <out.jsonl>]
func runDemo(_ args: [String]) async throws {
  guard args.count >= 2 else { throw ToolError.message(usage) }
  let video = URL(filePath: args[0])
  let outURL = URL(filePath: args[1])
  var options: [String: String] = [:]
  var i = 2
  while i + 1 < args.count {
    options[args[i]] = args[i + 1]
    i += 2
  }
  let classifier: MouthClassifier
  if let model = options["--model"], let info = options["--info"] {
    classifier = try MouthClassifier(modelURL: URL(filePath: model), infoURL: URL(filePath: info))
  } else {
    classifier = try MouthClassifier()
  }
  let analyzer = MouthAnalyzer(classifier: classifier)
  let phones = try options["--align"].map { try loadAlignment(URL(filePath: $0)) } ?? []
  let stillsDir = options["--stills"].map { URL(filePath: $0) }
  let stillEvery = Int(options["--every"] ?? "6") ?? 6
  if let stillsDir { try FileManager.default.createDirectory(at: stillsDir, withIntermediateDirectories: true) }

  let notice = try MouthClassifier.attribution()
  for dir in Set([outURL.deletingLastPathComponent(), stillsDir].compactMap { $0 }) {
    try notice.write(to: dir.appending(path: "ATTRIBUTION.txt"), atomically: true, encoding: .utf8)
  }

  var frames = try await VideoFrames(url: video)
  let panelW = 600
  let frameW = Int(frames.naturalSize.width)
  let frameH = Int(frames.naturalSize.height)
  let outW = frameW + panelW
  let outH = max(frameH, 520)

  try? FileManager.default.removeItem(at: outURL)
  let writer = try AVAssetWriter(outputURL: outURL, fileType: .mov)
  let input = AVAssetWriterInput(
    mediaType: .video,
    outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: outW, AVVideoHeightKey: outH])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(
    assetWriterInput: input,
    sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: outW, kCVPixelBufferHeightKey as String: outH,
    ])
  writer.add(input)
  writer.startWriting()
  writer.startSession(atSourceTime: .zero)

  let ciContext = CIContext()
  var jsonl: [String] = []
  var index = 0
  while let frame = frames.next() {
    let detailed = analyzer.analyze(image: frame.image, timestamp: frame.time)
    let state = detailed.state
    guard let pool = adaptor.pixelBufferPool else { throw ToolError.message("no writer pool") }
    var out: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
    guard let out else { throw ToolError.message("buffer") }
    CVPixelBufferLockBaseAddress(out, [])
    let ctx = CGContext(
      data: CVPixelBufferGetBaseAddress(out), width: outW, height: outH, bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(out), space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
    if let cg = ciContext.createCGImage(frame.image, from: frame.image.extent) {
      ctx.draw(cg, in: CGRect(x: 0, y: outH - frameH, width: frameW, height: frameH))
    }
    // Crop box (CG and CI share a y-up origin here).
    if let g = state.geometry {
      let region = MouthCropRegion(g)
      ctx.saveGState()
      ctx.translateBy(x: region.centerX, y: region.centerY + Double(outH - frameH))
      ctx.rotate(by: region.roll)
      ctx.setStrokeColor(state.isClear ? CGColor(red: 0.1, green: 0.7, blue: 0.3, alpha: 1) : CGColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1))
      ctx.setLineWidth(2)
      ctx.stroke(CGRect(x: -region.side / 2, y: -region.side / 2, width: region.side, height: region.side))
      ctx.restoreGState()
      if let lm = detailed.landmarks {
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 1, alpha: 0.9))
        for p in lm.outerLips + lm.innerLips {
          ctx.fill(CGRect(x: p.x - 1.5, y: p.y + Double(outH - frameH) - 1.5, width: 3, height: 3))
        }
      }
    }
    // Panel.
    let x0 = Double(frameW + 16)
    var y = Double(outH) - 24
    func text(_ s: String, size: CGFloat = 15, bold: Bool = false, color: NSColor = .black, at x: Double? = nil) {
      let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
      ctx.textPosition = CGPoint(x: x ?? x0, y: y)
      CTLineDraw(line, ctx)
    }
    text(String(format: "%@   t = %.2f s", video.deletingPathExtension().lastPathComponent, frame.time), size: 13)
    y -= 22
    let phone = phones.first { frame.time >= $0.start && frame.time < $0.end }?.phone ?? "–"
    text("aligned phone: \(phone)", size: 13, color: .darkGray)
    y -= 26
    switch state.visibility {
    case .clear: text("Clear view", bold: true, color: NSColor(red: 0.1, green: 0.55, blue: 0.25, alpha: 1))
    case .unclear(let r): text("Couldn't see clearly (\(r.rawValue))", bold: true, color: .systemOrange)
    }
    if let crop = detailed.crop, let cg = ciContext.createCGImage(CIImage(cvPixelBuffer: crop), from: CGRect(x: 0, y: 0, width: 128, height: 128)) {
      ctx.draw(cg, in: CGRect(x: x0, y: y - 8 - 192, width: 192, height: 192))
    }
    // Readings to the right of the enlarged crop.
    var ry = y - 24
    let rx = x0 + 208
    if let est = state.articulators {
      for label in ArticulatorLabel.allCases {
        let p = est.probabilities[label] ?? 0
        let reading = state.reading(label)
        let color: NSColor = reading == .seen ? NSColor(red: 0.1, green: 0.55, blue: 0.25, alpha: 1) : (reading == .notSeen ? .gray : .systemOrange)
        let saved = y
        y = ry
        let research = !classifier.info.isRecommendedForDisplay(label)
        text(short(label) + (research ? " (research)" : ""), size: 13, bold: reading == .seen,
          color: research ? color.withAlphaComponent(0.55) : color, at: rx)
        ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
        ctx.fill(CGRect(x: rx + 230, y: ry, width: 100, height: 10))
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: rx + 230, y: ry, width: 100 * p, height: 10))
        y = saved
        ry -= 24
      }
      let saved = y
      y = ry
      text(String(format: "mouth visible %.2f", est.mouthVisible), size: 12, color: .darkGray, at: rx)
      y = saved
    }
    y -= 8 + 192 + 30
    if let g = state.geometry {
      text(String(format: "lip spread %.2f   aperture %.2f", g.lipSpread, g.aperture), size: 13)
      y -= 20
      text(String(format: "rounding proxy %.2f   chin drop %.2f", g.roundingProxy, g.chinDrop ?? .nan), size: 13)
      y -= 20
      text(String(format: "confidence %.2f", state.confidence), size: 13, color: .darkGray)
    }
    y = 12
    text("Research demo on held-out adult talker (Lombard GRID, CC BY 4.0). Not a child model; readings are not judgments.", size: 10, color: .darkGray, at: 8)
    CVPixelBufferUnlockBaseAddress(out, [])

    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
    adaptor.append(out, withPresentationTime: CMTime(seconds: frame.time, preferredTimescale: 600))
    if let stillsDir, index % stillEvery == 0, let img = ctx.makeImage() {
      let rep = NSBitmapImageRep(cgImage: img)
      try rep.representation(using: .png, properties: [:])?.write(to: stillsDir.appending(path: String(format: "%@-%04d.png", video.deletingPathExtension().lastPathComponent, index)))
    }
    var row: [String: Any] = ["frame": index, "t": frame.time, "phone": phone, "clear": state.isClear, "confidence": state.confidence]
    if case .unclear(let r) = state.visibility { row["unclear"] = r.rawValue }
    if let est = state.articulators {
      row["p"] = Dictionary(uniqueKeysWithValues: est.probabilities.map { ($0.key.rawValue, $0.value) })
      row["reading"] = Dictionary(uniqueKeysWithValues: ArticulatorLabel.allCases.map { ($0.rawValue, state.reading($0).rawValue) })
      row["mouth_visible"] = est.mouthVisible
    }
    if let g = state.geometry { row["lip_spread"] = g.lipSpread; row["aperture"] = g.aperture; row["rounding"] = g.roundingProxy }
    jsonl.append(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
    index += 1
  }
  input.markAsFinished()
  await writer.finishWriting()
  if let path = options["--jsonl"] {
    try (jsonl.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
  }
  print("wrote \(index) frames to \(outURL.path)")
}

func short(_ label: ArticulatorLabel) -> String {
  switch label {
  case .teethUpperVisible: "upper teeth visible"
  case .teethLowerVisible: "lower teeth visible"
  case .tongueVisible: "tongue visible"
  case .tongueBetweenTeeth: "tongue between teeth"
  case .lowerLipUnderUpperTeeth: "lower lip under top teeth"
  case .lipsClosed: "lips closed"
  case .lipsRounded: "lips rounded"
  }
}

struct PhoneSpan {
  let phone: String
  let start: Double
  let end: Double
}

func loadAlignment(_ url: URL) throws -> [PhoneSpan] {
  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
  guard let segments = object?.values.first as? [[String: Any]] else { return [] }
  return segments.compactMap { s in
    guard let p = s["phone"] as? String, let o = (s["offset"] as? NSNumber)?.doubleValue,
      let d = (s["duration"] as? NSNumber)?.doubleValue
    else { return nil }
    return PhoneSpan(phone: p, start: o, end: o + d)
  }
}
