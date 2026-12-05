import CoreML
import CoreVideo
import Foundation

/// Metadata shipped next to the Core ML model: output order and per-label thresholds.
nonisolated public struct MouthModelInfo: Codable, Sendable, Equatable {
  public struct Thresholds: Codable, Sendable, Equatable {
    /// Probability at or above which the label reads `.seen`.
    public var seen: Double
    /// Probability at or below which the label reads `.notSeen`.
    public var notSeen: Double

    enum CodingKeys: String, CodingKey {
      case seen
      case notSeen = "not_seen"
    }

    public init(seen: Double, notSeen: Double) {
      self.seen = seen
      self.notSeen = notSeen
    }
  }

  public var version: String
  public var inputName: String
  public var outputName: String
  public var inputSide: Int
  /// Output order: the seven articulator labels plus `mouth_visible`.
  public var outputs: [String]
  public var thresholds: [String: Thresholds]
  /// Child-display allowlist. This research version requires an empty list.
  public var recommendedForDisplay: [String]

  enum CodingKeys: String, CodingKey {
    case version
    case inputName = "input_name"
    case outputName = "output_name"
    case inputSide = "input_side"
    case outputs, thresholds
    case recommendedForDisplay = "recommended_for_display"
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(String.self, forKey: .version)
    inputName = try c.decode(String.self, forKey: .inputName)
    outputName = try c.decode(String.self, forKey: .outputName)
    inputSide = try c.decode(Int.self, forKey: .inputSide)
    outputs = try c.decode([String].self, forKey: .outputs)
    thresholds = try c.decode([String: Thresholds].self, forKey: .thresholds)
    recommendedForDisplay = try c.decodeIfPresent([String].self, forKey: .recommendedForDisplay) ?? []
  }

  public init(
    version: String, inputName: String, outputName: String, inputSide: Int, outputs: [String],
    thresholds: [String: Thresholds], recommendedForDisplay: [String] = []
  ) {
    self.version = version
    self.inputName = inputName
    self.outputName = outputName
    self.inputSide = inputSide
    self.outputs = outputs
    self.thresholds = thresholds
    self.recommendedForDisplay = recommendedForDisplay
  }

  public func isRecommendedForDisplay(_ label: ArticulatorLabel) -> Bool {
    false // No version of this model has child display validation.
  }

  var validSchema: Bool {
    let labels = ArticulatorLabel.allCases.map(\.rawValue)
    return outputs == labels + ["mouth_visible"] && Set(thresholds.keys) == Set(labels)
      && thresholds.values.allSatisfy {
        (0...1).contains($0.notSeen) && (0...1).contains($0.seen) && $0.notSeen <= $0.seen
      }
  }

  /// Applies the thresholds to model probabilities.
  public func estimate(from values: [Double]) -> ArticulatorEstimate? {
    guard validSchema, values.count == outputs.count, values.allSatisfy({ (0...1).contains($0) }) else { return nil }
    var probabilities: [ArticulatorLabel: Double] = [:]
    var readings: [ArticulatorLabel: LabelReading] = [:]
    for (label, p) in zip(ArticulatorLabel.allCases, values) {
      probabilities[label] = p
      guard let t = thresholds[label.rawValue] else { return nil }
      readings[label] = p >= t.seen ? .seen : (p <= t.notSeen ? .notSeen : .unsure)
    }
    return ArticulatorEstimate(
      probabilities: probabilities, readings: readings, mouthVisible: values[outputs.count - 1])
  }
}

/// Runs the mouth-state image model on a mouth crop. Predictions are serialized internally.
nonisolated public final class MouthClassifier: @unchecked Sendable {
  public let info: MouthModelInfo
  private let model: MLModel
  private let lock = NSLock()

  /// Corpus credit and terms to accompany distributed research model outputs.
  public static func attribution() throws -> String {
    guard let url = Bundle.module.url(forResource: "ATTRIBUTION", withExtension: "txt") else {
      throw MouthVisionError.modelMissing
    }
    return try String(contentsOf: url, encoding: .utf8)
  }

  /// Loads the model bundled with this package.
  public convenience init(computeUnits: MLComputeUnits = .all) throws {
    guard let modelURL = Bundle.module.url(forResource: "MouthStateNet", withExtension: "mlmodelc"),
      let infoURL = Bundle.module.url(forResource: "MouthStateNet", withExtension: "json")
    else { throw MouthVisionError.modelMissing }
    try self.init(modelURL: modelURL, infoURL: infoURL, computeUnits: computeUnits)
  }

  public init(modelURL: URL, infoURL: URL, computeUnits: MLComputeUnits = .all) throws {
    let configuration = MLModelConfiguration()
    configuration.computeUnits = computeUnits
    do {
      model = try MLModel(contentsOf: modelURL, configuration: configuration)
      info = try JSONDecoder().decode(MouthModelInfo.self, from: Data(contentsOf: infoURL))
    } catch {
      throw MouthVisionError.modelMissing
    }
    let description = model.modelDescription
    guard info.validSchema, info.recommendedForDisplay.isEmpty,
      info.version == "mouthstatenet-v1-20261204-cvB",
      description.metadata[.versionString] as? String == info.version,
      info.inputSide == 128, info.inputName == "image", info.outputName == "probabilities",
      description.inputDescriptionsByName.count == 1, description.outputDescriptionsByName.count == 1,
      let input = description.inputDescriptionsByName[info.inputName]?.imageConstraint,
      input.pixelsWide == info.inputSide, input.pixelsHigh == info.inputSide,
      input.pixelFormatType == kCVPixelFormatType_32BGRA,
      let output = description.outputDescriptionsByName[info.outputName]?.multiArrayConstraint,
      output.shape == [1, 8], output.dataType == .float16
    else { throw MouthVisionError.unexpectedModelOutput }
  }

  /// Raw probabilities in `info.outputs` order. The crop must be `inputSide` square (BGRA).
  public func probabilities(crop: CVPixelBuffer) throws -> [Double] {
    guard CVPixelBufferGetWidth(crop) == info.inputSide, CVPixelBufferGetHeight(crop) == info.inputSide,
      CVPixelBufferGetPixelFormatType(crop) == kCVPixelFormatType_32BGRA
    else { throw MouthVisionError.invalidCrop }
    let input = try MLDictionaryFeatureProvider(dictionary: [
      info.inputName: MLFeatureValue(pixelBuffer: crop)
    ])
    lock.lock()
    defer { lock.unlock() }
    let output = try model.prediction(from: input)
    guard let array = output.featureValue(for: info.outputName)?.multiArrayValue else {
      throw MouthVisionError.unexpectedModelOutput
    }
    let values = (0..<array.count).map { array[$0].doubleValue }
    guard values.count == info.outputs.count, values.allSatisfy({ (0...1).contains($0) }) else {
      throw MouthVisionError.unexpectedModelOutput
    }
    return values
  }

  public func estimate(crop: CVPixelBuffer) throws -> ArticulatorEstimate {
    guard let estimate = info.estimate(from: try probabilities(crop: crop)) else {
      throw MouthVisionError.unexpectedModelOutput
    }
    return estimate
  }
}

nonisolated public enum MouthVisionError: Error, Equatable {
  case modelMissing
  case unexpectedModelOutput
  case invalidCrop
  case renderFailed
}
