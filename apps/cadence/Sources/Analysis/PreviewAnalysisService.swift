#if DEBUG
  import Foundation

  /// Canned answers for SwiftUI previews, unit tests and the UI smoke test. Compiled only in
  /// Debug builds and activated only by previews, tests, or the `-cadence-ui-test` launch
  /// argument, so a normal run can never show these as real feedback.
  nonisolated final class PreviewAnalysisService: AnalysisService, @unchecked Sendable {
    enum Script: Sendable {
      case correct
      case substitution(heard: String, pattern: String?)
      /// An error verdict that names nothing (heard and pattern null, contract v1.1).
      case tryAgain
      case distortion
      case omission
      case unsure
      case unusable(QualityReason)
      case wrongWord
      case unreachable
    }

    private let lock = NSLock()
    private var script: [Script]
    private var cursor = 0
    private(set) var requests: [AnalysisRequest] = []

    /// Cycles through `script`, one entry per analyze call.
    init(script: [Script]) {
      precondition(!script.isEmpty)
      self.script = script
    }

    var analyzedRequests: [AnalysisRequest] { lock.withLock { requests } }

    func health() async throws -> ServiceHealth {
      ServiceHealth(ok: true, modelVersion: "preview")
    }

    func analyze(_ request: AnalysisRequest, audio: URL) async throws -> AnalysisResponse {
      let next: Script = lock.withLock {
        requests.append(request)
        defer { cursor += 1 }
        return script[cursor % script.count]
      }
      if case .unreachable = next { throw AnalysisError.unreachable }
      return Self.response(next, for: request)
    }

    static func response(_ script: Script, for request: AnalysisRequest) -> AnalysisResponse {
      let target = request.targets.first ?? .init(index: 0, phone: request.pronunciation.first ?? "")
      let usable = AnalysisResponse.Quality(
        durationS: 1.1, speechDetected: true, tooQuiet: false, clipped: false, snrDb: 24,
        usable: true, reason: nil)
      func result(_ verdict: Verdict, heard: String?, pattern: String?) -> AnalysisResponse {
        AnalysisResponse(
          modelVersion: "preview", quality: usable,
          heard: [], wordMatch: .init(score: 0.9, matched: true),
          targets: [
            .init(
              index: target.index, expected: target.phone, heard: heard, verdict: verdict,
              pattern: pattern, confidence: 0.8, start: 0.18, end: 0.27)
          ],
          overall: verdict == .correct ? .correct : verdict == .unsure ? .unsure : .tryAgain)
      }
      switch script {
      case .correct: return result(.correct, heard: target.phone, pattern: nil)
      case .substitution(let heard, let pattern):
        return result(.substitution, heard: heard, pattern: pattern)
      case .tryAgain: return result(.substitution, heard: nil, pattern: nil)
      case .distortion: return result(.distortion, heard: nil, pattern: nil)
      case .omission: return result(.omission, heard: nil, pattern: "deletion")
      case .unsure: return result(.unsure, heard: nil, pattern: nil)
      case .unusable(let reason):
        return AnalysisResponse(
          modelVersion: "preview",
          quality: .init(
            durationS: 0.4, speechDetected: false, tooQuiet: reason == .tooQuiet, clipped: false,
            snrDb: nil, usable: false, reason: reason),
          wordMatch: nil, targets: [], overall: .unsure)
      case .wrongWord:
        return AnalysisResponse(
          modelVersion: "preview", quality: usable, wordMatch: .init(score: 0.2, matched: false),
          targets: [], overall: .unsure)
      case .unreachable:
        preconditionFailure("handled by analyze")
      }
    }
  }
#endif
