import AVFoundation
import CoreImage
import Foundation

/// Sequential decoding of one video track into upright CIImages with presentation times.
struct VideoFrames {
  let reader: AVAssetReader
  let output: AVAssetReaderTrackOutput
  let transform: CGAffineTransform
  let naturalSize: CGSize
  let frameRate: Double

  init(url: URL) async throws {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw ToolError.message("no video track in \(url.lastPathComponent)")
    }
    transform = try await track.load(.preferredTransform)
    naturalSize = try await track.load(.naturalSize)
    frameRate = Double(try await track.load(.nominalFrameRate))
    reader = try AVAssetReader(asset: asset)
    output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
      throw ToolError.message("cannot read \(url.lastPathComponent): \(String(describing: reader.error))")
    }
  }

  /// Next frame: (presentation seconds, upright image with origin at 0,0, source buffer).
  mutating func next() -> (time: Double, image: CIImage, buffer: CVPixelBuffer)? {
    guard let sample = output.copyNextSampleBuffer(),
      let buffer = CMSampleBufferGetImageBuffer(sample)
    else { return nil }
    let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
    // AVFoundation transforms are y-down; Core Image is y-up.
    let flip = CGAffineTransform(scaleX: 1, y: -1)
    var image = CIImage(cvPixelBuffer: buffer).transformed(by: flip).transformed(by: transform)
      .transformed(by: flip)
    image = image.transformed(
      by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    return (time, image, buffer)
  }
}

enum ToolError: Error, CustomStringConvertible {
  case message(String)
  var description: String {
    switch self { case .message(let m): m }
  }
}
