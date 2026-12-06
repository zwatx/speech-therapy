import Foundation
import Testing

@testable import Cadence

/// Sample responses for every verdict and quality reason in contract v1.
@Suite("Analysis contract")
struct ContractTests {
  static let rabbit = WordLibrary.word("rabbit", soundID: "r")!

  static func response(
    verdict: String, heard: String? = "W", pattern: String? = "gliding", overall: String = "try_again"
  ) -> String {
    let heardJSON = heard.map { "\"\($0)\"" } ?? "null"
    let patternJSON = pattern.map { "\"\($0)\"" } ?? "null"
    return """
      {
        "model_version": "cadence-phone-v2-20261204",
        "quality": { "duration_s": 1.12, "speech_detected": true, "too_quiet": false,
                     "clipped": false, "snr_db": 24.1, "usable": true, "reason": null },
        "heard": [
          { "phone": "W", "start": 0.18, "end": 0.27, "confidence": 0.91 },
          { "phone": "AE", "start": 0.27, "end": 0.41, "confidence": 0.88 }
        ],
        "word_match": { "score": 0.82, "matched": true },
        "targets": [
          { "index": 0, "expected": "R", "heard": \(heardJSON), "verdict": "\(verdict)",
            "pattern": \(patternJSON), "confidence": 0.84, "start": 0.18, "end": 0.27 }
        ],
        "overall": "\(overall)"
      }
      """
  }

  static func unusable(reason: String) -> String {
    """
    {
      "model_version": "m1",
      "quality": { "duration_s": 0.3, "speech_detected": false, "too_quiet": true,
                   "clipped": false, "snr_db": null, "usable": false, "reason": "\(reason)" },
      "heard": [], "word_match": null, "targets": [], "overall": "unsure"
    }
    """
  }

  static func decode(_ json: String) throws -> AnalysisResponse {
    try JSONDecoder().decode(AnalysisResponse.self, from: Data(json.utf8))
  }

  @Test func decodesTheContractExample() throws {
    let response = try Self.decode(Self.response(verdict: "substitution"))
    #expect(response.modelVersion == "cadence-phone-v2-20261204")
    #expect(response.quality.usable)
    #expect(response.quality.snrDb == 24.1)
    #expect(response.heard.count == 2)
    #expect(response.wordMatch?.matched == true)
    let target = try #require(response.targets.first)
    #expect(target.verdict == .substitution)
    #expect(target.heard == "W")
    #expect(target.pattern == "gliding")
    #expect(target.start == 0.18)
    #expect(response.overall == .tryAgain)
  }

  @Test(arguments: [
    ("correct", Verdict.correct), ("substitution", .substitution), ("distortion", .distortion),
    ("omission", .omission), ("unsure", .unsure),
  ])
  func decodesEveryVerdict(raw: String, expected: Verdict) throws {
    let response = try Self.decode(Self.response(verdict: raw))
    #expect(response.targets.first?.verdict == expected)
  }

  @Test func unknownVerdictIsUnsureNeverAJudgment() throws {
    let response = try Self.decode(Self.response(verdict: "brand_new_verdict"))
    #expect(response.targets.first?.verdict == .unsure)
  }

  @Test(arguments: [
    ("no_speech", QualityReason.noSpeech), ("too_quiet", .tooQuiet), ("clipped", .clipped),
    ("too_short", .tooShort), ("too_long", .tooLong), ("noisy", .noisy), ("mystery", .other),
  ])
  func decodesEveryQualityReason(raw: String, expected: QualityReason) throws {
    let response = try Self.decode(Self.unusable(reason: raw))
    #expect(response.quality.usable == false)
    #expect(response.quality.reason == expected)
    #expect(response.wordMatch == nil)
    #expect(TryOutcome(response: response, word: Self.rabbit) == .notCaught(expected))
  }

  @Test(arguments: ["correct", "try_again", "unsure"])
  func decodesOverall(raw: String) throws {
    let response = try Self.decode(Self.response(verdict: "correct", overall: raw))
    #expect(response.overall.rawValue == raw)
  }

  @Test func toleratesMissingOptionalFields() throws {
    let json = """
      { "model_version": "m", "quality": { "usable": true },
        "targets": [ { "index": 0, "expected": "R", "verdict": "correct" } ] }
      """
    let response = try Self.decode(json)
    #expect(response.heard.isEmpty)
    #expect(response.wordMatch == nil)
    #expect(response.overall == .unsure)
    #expect(response.targets.first?.heard == nil)
    // Without a word match the verdict isn't trusted.
    #expect(TryOutcome(response: response, word: Self.rabbit).feedback?.verdict == .unsure)
  }

  @Test func verdictForAnotherSoundIsNotUsed() throws {
    let json = Self.response(verdict: "correct", heard: "R", pattern: nil, overall: "correct")
      .replacingOccurrences(of: "\"expected\": \"R\"", with: "\"expected\": \"B\"")
    let outcome = TryOutcome(response: try Self.decode(json), word: Self.rabbit)
    #expect(outcome.feedback?.verdict == .unsure)
  }

  @Test func decodesHealthAndErrorBodies() throws {
    let health = try JSONDecoder().decode(
      ServiceHealth.self, from: Data(#"{"ok": true, "model_version": "v2"}"#.utf8))
    #expect(health == ServiceHealth(ok: true, modelVersion: "v2"))
    let error = try JSONDecoder().decode(
      ServiceErrorBody.self, from: Data(#"{"error": "bad_audio", "message": "WAV expected"}"#.utf8))
    #expect(error.error == "bad_audio")
  }

  @Test func requestMatchesTheContract() throws {
    let request = AnalysisRequest(word: Self.rabbit, age: 7)
    let object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    #expect(object["word"] as? String == "rabbit")
    #expect(object["pronunciation"] as? [String] == ["R", "AE", "B", "AH", "T"])
    #expect(object["age"] as? Int == 7)
    let targets = try #require(object["targets"] as? [[String: Any]])
    #expect(targets.count == 1)
    #expect(targets[0]["index"] as? Int == 0)
    #expect(targets[0]["phone"] as? String == "R")
  }

  @Test func multipartBodyHasBothParts() throws {
    let body = try HTTPAnalysisService.multipartBody(
      request: AnalysisRequest(word: Self.rabbit, age: nil), audio: Data([0x52, 0x49, 0x46, 0x46]),
      boundary: "B")
    let text = String(decoding: body, as: UTF8.self)
    #expect(text.contains("name=\"request\""))
    #expect(text.contains("name=\"audio\"; filename=\"attempt.wav\""))
    #expect(text.contains("\"word\":\"rabbit\""))
    #expect(text.contains("RIFF"))
    #expect(text.hasSuffix("--B--\r\n"))
  }

  @Test func endpointParsingAllowsOnlyLocalAddresses() {
    #expect(AnalysisEndpoint.parse("192.168.1.20:8765")?.absoluteString == "http://192.168.1.20:8765")
    #expect(AnalysisEndpoint.parse("http://127.0.0.1:8765")?.host() == "127.0.0.1")
    #expect(AnalysisEndpoint.parse("http://zachs-mac.local:8765") == nil)
    #expect(AnalysisEndpoint.parse("172.20.0.5:8765") != nil)
    #expect(AnalysisEndpoint.parse("https://example.com/v1") == nil)
    #expect(AnalysisEndpoint.parse("8.8.8.8:8765") == nil)
    #expect(AnalysisEndpoint.parse("172.32.0.1") == nil)
    #expect(AnalysisEndpoint.parse("ftp://127.0.0.1") == nil)
    for host in ["10.foo.0.0.1", "10.0.0.1.example.com", "192..168.1.1", "127.1",
      "0177.0.0.1", "2130706433", "169.254.1.2", "10.0.0.1@evil.test", "localhost.evil.test"] {
      #expect(AnalysisEndpoint.parse(host) == nil)
    }
    #expect(AnalysisEndpoint.parse("[::1]:8765") != nil)
    #expect(AnalysisEndpoint.parse("localhost:8765") != nil)
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    AnalysisEndpoint.setBaseURL(URL(string: "http://10.0.0.1.bad.test"), in: defaults)
    #expect(AnalysisEndpoint.baseURL(in: defaults) == AnalysisEndpoint.defaultBaseURL)
    #expect(AnalysisEndpoint.parse("  ") == nil)
  }

  @Test func unreachableServiceThrowsUnreachable() async {
    // Port 9 on loopback (discard) is not served; the connection is refused quickly.
    let service = HTTPAnalysisService(baseURL: URL(string: "http://127.0.0.1:9")!)
    await #expect(throws: AnalysisError.unreachable) { try await service.health() }
  }
}

@Suite("Try outcomes")
struct TryOutcomeTests {
  let rabbit = WordLibrary.word("rabbit", soundID: "r")!

  @Test func substitutionBecomesANeutralTryAgain() throws {
    let response = try ContractTests.decode(ContractTests.response(verdict: "substitution"))
    let outcome = TryOutcome(response: response, word: rabbit)
    guard case .tryAgain(let feedback) = outcome else {
      Issue.record("expected try again, got \(outcome)")
      return
    }
    #expect(feedback.heardPhone == "W")
    #expect(outcome.countsAsTry)
    // The service named what it heard; the copy still doesn't.
    let copy = FeedbackCopy(outcome: outcome, word: rabbit)
    #expect(copy.headline == "Let’s try the R again.")
    #expect(copy.detail == "Tap Hear it, then have another go.")
    #expect(copy.tip == SoundGuides.guide(for: "r").howTo)
    #expect(!copy.spoken.contains("wabbit") && !copy.spoken.contains(" W"))
  }

  @Test func correctIsClear() throws {
    let response = try ContractTests.decode(
      ContractTests.response(verdict: "correct", heard: "R", pattern: nil, overall: "correct"))
    let outcome = TryOutcome(response: response, word: rabbit)
    guard case .clear = outcome else {
      Issue.record("expected clear")
      return
    }
    let lines = (0..<3).map { FeedbackCopy(outcome: outcome, word: rabbit, variant: $0).headline }
    #expect(lines == ["Nice one!", "Yes! A clear R.", "That R was clear!"])
    #expect(FeedbackCopy(outcome: outcome, word: rabbit).tip == nil)
  }

  @Test func unsureIsNeverAVerdict() throws {
    let response = try ContractTests.decode(
      ContractTests.response(verdict: "unsure", heard: nil, pattern: nil, overall: "unsure"))
    let outcome = TryOutcome(response: response, word: rabbit)
    guard case .unsure = outcome else {
      Issue.record("expected unsure")
      return
    }
    let copy = FeedbackCopy(outcome: outcome, word: rabbit)
    #expect(copy.headline == "Not clear yet.")
    #expect(copy.detail == "One more go, or tap Next.")
    #expect(copy.tip == nil)
  }

  /// No answer, not even an error verdict that names what was heard, may tell a child they
  /// were wrong, said the wrong word, or what it sounded like, for any word in the library.
  @Test func copyNeverAccuses() {
    let unsure = TryOutcome.unsure(
      .init(
        verdict: .unsure, heardPhone: nil, pattern: nil, confidence: nil, start: nil, end: nil,
        modelVersion: "cadence-phone-v3-positive-only-20261204"))
    let named = TryOutcome.tryAgain(
      .init(
        verdict: .substitution, heardPhone: "W", pattern: "gliding", confidence: 0.9, start: 0,
        end: 0.1, modelVersion: "m"))
    let banned = [
      "wrong", "didn’t sound", "sounded like", "mistake", "incorrect", "came out", "more like",
    ]
    for word in WordLibrary.entries {
      for outcome in [unsure, .differentWord, named] {
        let spoken = FeedbackCopy(outcome: outcome, word: word).spoken.lowercased()
        for phrase in banned { #expect(!spoken.contains(phrase), "\(word.text): \(spoken)") }
      }
    }
  }

  @Test func wordMismatchCopyDoesNotBlameTheChild() {
    let copy = FeedbackCopy(outcome: .differentWord, word: rabbit)
    #expect(copy.headline == "Hmm, I didn’t hear “rabbit”.")
    #expect(copy.detail == "Tap Hear it, then try again.")
    #expect(copy.tip == nil)
  }

  /// The positive-only service's answer for a child's try: verdict unsure, no error.
  @Test func positiveOnlyServiceAnswerDecodesToUnsure() throws {
    let json = """
      { "model_version": "cadence-phone-v3-positive-only-20261204",
        "quality": { "usable": true }, "word_match": { "score": 0.7, "matched": true },
        "targets": [{ "index": 0, "expected": "R", "heard": null, "verdict": "unsure",
                      "pattern": null, "confidence": 0.41, "start": 0.1, "end": 0.2 }],
        "overall": "unsure" }
      """
    let outcome = TryOutcome(response: try ContractTests.decode(json), word: rabbit)
    guard case .unsure(let feedback) = outcome else {
      Issue.record("expected unsure, got \(outcome)")
      return
    }
    #expect(feedback.modelVersion == "cadence-phone-v3-positive-only-20261204")
    #expect(outcome.countsAsTry && !outcome.isClear && !outcome.isTryAgain)
  }

  @Test func wordMismatchShowsNoTargetVerdict() throws {
    let json = ContractTests.response(verdict: "substitution")
      .replacingOccurrences(of: "\"matched\": true", with: "\"matched\": false")
    let outcome = TryOutcome(response: try ContractTests.decode(json), word: rabbit)
    #expect(outcome == .differentWord)
    #expect(!outcome.countsAsTry)
    #expect(outcome.feedback == nil)
  }

  @Test func missingTargetIsUnsure() throws {
    let json = """
      { "model_version": "m", "quality": { "usable": true },
        "word_match": { "matched": true }, "targets": [], "overall": "unsure" }
      """
    let outcome = TryOutcome(response: try ContractTests.decode(json), word: rabbit)
    #expect(outcome.feedback?.verdict == .unsure)
  }

  @Test func omissionAndDistortionCopy() throws {
    let omission = TryOutcome(
      response: try ContractTests.decode(
        ContractTests.response(verdict: "omission", heard: nil, pattern: "deletion")),
      word: rabbit)
    // Omissions and distortions never name what was heard; they invite another go.
    #expect(FeedbackCopy(outcome: omission, word: rabbit).headline == "Let’s try the R again.")
    let distortion = TryOutcome(
      response: try ContractTests.decode(
        ContractTests.response(verdict: "distortion", heard: "R", pattern: nil)),
      word: rabbit)
    #expect(FeedbackCopy(outcome: distortion, word: rabbit).headline == "Let’s try the R again.")
  }

  /// Contract v1.1: error verdicts may carry heard = null and pattern = null.
  @Test func errorWithNothingNamedIsAGentleRetry() throws {
    let json = ContractTests.response(verdict: "substitution", heard: nil, pattern: nil)
    let outcome = TryOutcome(response: try ContractTests.decode(json), word: rabbit)
    guard case .tryAgain(let feedback) = outcome else {
      Issue.record("expected try again")
      return
    }
    #expect(feedback.heardPhone == nil && feedback.pattern == nil)
    let copy = FeedbackCopy(outcome: outcome, word: rabbit)
    #expect(copy.headline == "Let’s try the R again.")
    #expect(copy.detail == "Tap Hear it, then have another go.")
    #expect(copy.tip == SoundGuides.guide(for: "r").howTo)
    #expect(!copy.spoken.contains("sounded like"))
    #expect(Spelling.namedRespelling(of: rabbit, verdict: .substitution, heardPhone: nil, pattern: nil) == nil)
  }

  @Test func heardWithoutPatternIsNotNamed() throws {
    let json = ContractTests.response(verdict: "substitution", heard: "W", pattern: nil)
    let copy = FeedbackCopy(outcome: TryOutcome(response: try ContractTests.decode(json), word: rabbit), word: rabbit)
    #expect(copy.headline == "Let’s try the R again.")
    #expect(copy.detail?.contains("W") == false)
  }

  @Test func noFeedbackCountsButHasNoVerdict() {
    #expect(TryOutcome.noFeedback.countsAsTry)
    #expect(TryOutcome.noFeedback.feedback == nil)
    #expect(FeedbackCopy(outcome: .noFeedback, word: rabbit).headline == "Feedback is off right now.")
  }

  @Test(arguments: QualityReason.allCases)
  func everyQualityReasonHasAdvice(reason: QualityReason) {
    let copy = FeedbackCopy(outcome: .notCaught(reason), word: rabbit)
    #expect(copy.headline == "Didn’t catch that.")
    #expect(copy.detail?.isEmpty == false)
  }

  @Test func thFrontingTip() {
    let thumb = WordLibrary.word("thumb", soundID: "th")!
    let feedback = TryOutcome.Feedback(
      verdict: .substitution, heardPhone: "F", pattern: "th_fronting", confidence: 0.8, start: 0,
      end: 0.1, modelVersion: "m")
    let copy = FeedbackCopy(outcome: .tryAgain(feedback), word: thumb)
    #expect(copy.headline == "Let’s try the TH again.")
    #expect(copy.tip?.contains("tongue tip peek") == true)
    #expect(!copy.spoken.contains("F."))
  }
}

@Suite("Check copy")
struct CheckCopyTests {
  func item(
    _ soundID: String, _ word: String, _ finding: SoundCheckRecord.Finding,
    verdict: Verdict? = .unsure, heard: String? = nil, pattern: String? = nil,
    unmatched: Bool? = nil
  ) -> SoundCheckRecord.Item {
    .init(
      soundID: soundID, word: word, finding: finding, heardPhone: heard, verdict: verdict,
      pattern: pattern, unmatched: unmatched)
  }

  @Test func notClearYetLinesAreHonest() {
    #expect(CheckCopy.line(for: item("r", "rabbit", .couldNotTell)) == "In “rabbit”")
    #expect(
      CheckCopy.line(for: item("l", "leaf", .couldNotTell, verdict: nil, unmatched: true))
        == "In “leaf”")
    #expect(CheckCopy.line(for: item("k", "key", .couldNotTell, verdict: nil)) == "Skipped “key”")
  }

  /// Error verdicts still list the word, and never what it sounded like.
  @Test func errorVerdictLinesNameOnlyTheWord() {
    #expect(
      CheckCopy.line(
        for: item("r", "rabbit", .workOn, verdict: .substitution, heard: "W", pattern: "gliding"))
        == "In “rabbit”")
    #expect(
      CheckCopy.line(for: item("th", "thumb", .workOn, verdict: .substitution)) == "In “thumb”")
  }

  @Test func homeSummary() {
    let date = Date(timeIntervalSince1970: 1_796_342_400)  // December 4, 2026
    let day = date.formatted(.dateTime.month(.wide).day())
    func record(_ findings: [SoundCheckRecord.Finding]) -> SoundCheckRecord {
      SoundCheckRecord(
        id: UUID(), date: date,
        items: findings.enumerated().map { item("s\($0.offset)", "w", $0.element) })
    }
    #expect(
      CheckCopy.homeSummary(record([.clear, .clear, .couldNotTell]))
        == "Last checked \(day): 2 clear, 1 not clear yet.")
    #expect(
      CheckCopy.homeSummary(record([.clear, .clear]))
        == "Last checked \(day): every sound came through clearly.")
    #expect(
      CheckCopy.homeSummary(record([.couldNotTell, .workOn]))
        == "Last checked \(day): no clear sounds yet.")
  }
}
