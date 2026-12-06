import Foundation
import SwiftUI
import Testing

@testable import Cadence

private func feedback(_ verdict: Verdict, heard: String? = nil) -> TryOutcome.Feedback {
  .init(
    verdict: verdict, heardPhone: heard, pattern: nil, confidence: 0.8, start: 0.1, end: 0.2,
    modelVersion: "m")
}

private let clear = TryOutcome.clear(feedback(.correct))
private let wrong = TryOutcome.tryAgain(feedback(.substitution, heard: "W"))
private let unsure = TryOutcome.unsure(feedback(.unsure))

@Suite("Practice session")
struct PracticeSessionTests {
  func session(goal: Int = 10, words: Int = 20) -> PracticeSession {
    var generator = SeededGenerator(seed: 1)
    return PracticeSession(
      soundID: "r", words: WordLibrary.sessionWords(for: "r", count: words, using: &generator),
      goal: goal)
  }

  @Test func unusableRecordingsDontUseATry() {
    var s = session()
    let quiet = s.record(.notCaught(.tooQuiet))
    let different = s.record(.differentWord)
    #expect(!quiet && !different)
    #expect(s.triesUsed == 0)
    let none = s.record(.noFeedback)
    #expect(none)
    #expect(s.triesUsed == 1)
  }

  @Test func finishesAfterTheGoal() {
    var s = session(goal: 3)
    for outcome in [clear, wrong, unsure] {
      let counted = s.record(outcome)
      #expect(counted)
      s.nextWord()
    }
    #expect(s.isFinished)
    let extra = s.record(clear)
    #expect(!extra)
    #expect(s.tally == .init(clear: 1, tryAgain: 1, unsure: 1, withoutFeedback: 0))
  }

  @Test func retryingTheSameWordCountsEachTry() {
    var s = session(goal: 10)
    let first = s.currentWord
    s.record(wrong)
    s.record(clear)
    #expect(s.currentWord == first)
    #expect(s.tries.map(\.word) == [first!, first!])
  }

  @Test func finishesWhenWordsRunOut() {
    var s = session(goal: 10, words: 2)
    s.nextWord()
    s.nextWord()
    #expect(s.isFinished)
    #expect(s.currentWord == nil)
  }

  @Test func streakSkipsUnsureAndStopsAtErrors() {
    var s = session()
    for outcome in [clear, wrong, clear, unsure, clear] { s.record(outcome) }
    #expect(s.clearStreak == 2)
  }
}

@Suite("Sound check")
struct SoundCheckTests {
  @Test func standardCheckHasTwelveSounds() {
    let check = SoundCheck()
    #expect(check.words.count == 12)
    #expect(Set(check.words.map(\.soundID)).count == 12)
    #expect(check.words.allSatisfy { $0.position == .beginning })
  }

  @Test func asksAgainForUnusableAudio() {
    var check = SoundCheck()
    let first = check.currentWord
    let quiet = check.record(.notCaught(.noSpeech))
    let different = check.record(.differentWord)
    #expect(quiet == .again && different == .again)
    #expect(check.retries == 2)
    #expect(check.currentWord == first)
    let step = check.record(clear)
    #expect(step == .next)
    #expect(check.retries == 0)
    #expect(check.index == 1)
  }

  @Test func findingsFollowVerdicts() {
    var check = SoundCheck()
    _ = check.record(clear)
    _ = check.record(wrong)
    _ = check.record(unsure)
    check.skip()
    let findings = check.items.map(\.finding)
    #expect(findings == [.clear, .workOn, .couldNotTell, .couldNotTell])
    #expect(check.items[1].heardPhone == "W")
    #expect(check.items[3].verdict == nil)
  }

  @Test func completesAndSuggestsUpToThreeSounds() {
    var check = SoundCheck()
    var outcomes = Array(repeating: clear, count: 12)
    outcomes[2] = wrong
    outcomes[5] = wrong
    outcomes[9] = wrong
    outcomes[10] = wrong
    for outcome in outcomes { _ = check.record(outcome) }
    #expect(check.isFinished)
    let record = check.record()
    #expect(record.soundsToWorkOn == ["f", "z", "l", "r"])
    #expect(NextPractice.suggestedFocus(from: record) == ["f", "z", "l"])
  }

  @Test func secondUnmatchedRecordingMovesOnAsNotClearYet() throws {
    var check = SoundCheck()
    let first = check.currentWord
    #expect(check.record(.differentWord) == .again)
    #expect(check.record(.notCaught(.tooQuiet)) == .again)  // doesn't reset the word misses
    #expect(check.record(.differentWord) == .next)
    #expect(check.index == 1)
    #expect(check.wordMisses == 0 && check.retries == 0)
    let item = try #require(check.items.first)
    #expect(item.soundID == first?.soundID)
    #expect(item.finding == .couldNotTell)
    #expect(item.unmatched == true && item.verdict == nil)
    #expect(!item.wasSkipped)
  }

  /// The positive-only service never returns error verdicts: "work on" stays empty, and
  /// sounds that were never confirmed clear become the suggestions instead.
  @Test func suggestsUnsureSoundsLatestLearnedFirst() {
    var check = SoundCheck()
    // k g f v s z sh ch j l r th
    for index in 0..<12 {
      switch index {
      case 0: check.skip()
      case 4, 9, 10, 11: _ = check.record(unsure)
      default: _ = check.record(clear)
      }
    }
    let record = check.record()
    #expect(record.soundsToWorkOn.isEmpty)
    #expect(record.clearItems.count == 7)
    #expect(record.notYetClear.map(\.soundID) == ["th", "r", "l", "s", "k"])
    #expect(NextPractice.suggestedFocus(from: record) == ["th", "r", "l"])
  }

  @Test func errorVerdictsStillComeFirst() {
    var check = SoundCheck()
    for index in 0..<12 {
      switch index {
      case 2: _ = check.record(wrong)  // f
      case 10, 11: _ = check.record(unsure)  // r, th
      default: _ = check.record(clear)
      }
    }
    let record = check.record()
    #expect(NextPractice.suggestedFocus(from: record) == ["f", "th", "r"])
  }

  @Test func skippedAndAllClearSuggestNothing() {
    var skipped = SoundCheck()
    for _ in 0..<12 { skipped.skip() }
    let skippedRecord = skipped.record()
    #expect(skippedRecord.notYetClear.count == 12)
    #expect(NextPractice.suggestedFocus(from: skippedRecord).isEmpty)

    var allClear = SoundCheck()
    for _ in 0..<12 { _ = allClear.record(clear) }
    #expect(allClear.record().notYetClear.isEmpty)
    #expect(NextPractice.suggestedFocus(from: allClear.record()).isEmpty)
  }

  @Test func checkItemsDecodeWithoutTheNewField() throws {
    let json = #"{"soundID":"r","word":"rabbit","finding":"couldNotTell","verdict":"unsure"}"#
    let item = try JSONDecoder().decode(SoundCheckRecord.Item.self, from: Data(json.utf8))
    #expect(item.unmatched == nil && !item.wasSkipped)
    let unmatched = SoundCheckRecord.Item(
      soundID: "l", word: "leaf", finding: .couldNotTell, heardPhone: nil, verdict: nil,
      unmatched: true)
    let back = try JSONDecoder().decode(
      SoundCheckRecord.Item.self, from: JSONEncoder().encode(unmatched))
    #expect(back == unmatched)
  }

  @Test func nextPracticeIsLeastRecentlyPracticed() {
    let r = WordLibrary.word("rabbit", soundID: "r")!
    let s = WordLibrary.word("sun", soundID: "s")!
    let session = UUID()
    let attempts = [
      Attempt(date: .now.addingTimeInterval(-100), kind: .practice, sessionID: session, word: s, outcome: clear),
      Attempt(date: .now, kind: .practice, sessionID: session, word: r, outcome: clear),
    ]
    #expect(NextPractice.sound(focus: ["r", "s"], attempts: attempts) == "s")
    #expect(NextPractice.sound(focus: ["r", "s", "l"], attempts: attempts) == "l")
    #expect(NextPractice.sound(focus: [], attempts: attempts) == nil)
  }
}

@Suite("Progress")
struct ProgressTests {
  let r = WordLibrary.word("rabbit", soundID: "r")!

  func attempt(_ outcome: TryOutcome, session: UUID, minutesAgo: Double, kind: Attempt.Kind = .practice) -> Attempt {
    Attempt(date: .now.addingTimeInterval(-minutesAgo * 60), kind: kind, sessionID: session, word: r, outcome: outcome)
  }

  /// Positive-only: clear out of every heard try. Unsure is "not clear yet", not wrong;
  /// tries without feedback stay out of the count.
  @Test func unsureCountsAsHeardButNotClear() {
    let a = UUID()
    let attempts = [
      attempt(clear, session: a, minutesAgo: 5), attempt(clear, session: a, minutesAgo: 4),
      attempt(wrong, session: a, minutesAgo: 3), attempt(unsure, session: a, minutesAgo: 2),
      attempt(.noFeedback, session: a, minutesAgo: 1),
    ]
    let p = SoundProgress(soundID: "r", attempts: attempts)
    #expect(p.heard == 4)
    #expect(p.clear == 2)
    #expect(p.unsure == 1)
    #expect(p.withoutFeedback == 1)
    #expect(p.clearRate == 0.5)
    #expect(p.totalTries == 5)
    #expect(p.recent == [.unsure, .substitution, .correct, .correct])
    #expect(p.summary == "2 clear")
    #expect(p.parentSummary == "2 of 4 clear")
  }

  @Test func summaryDescribesTheSameTriesAsTheMarks() {
    let a = UUID()
    // 12 tries: two old errors fall outside the 10 most recent marks.
    var attempts = [attempt(wrong, session: a, minutesAgo: 100), attempt(wrong, session: a, minutesAgo: 99)]
    attempts += (0..<9).map { attempt(clear, session: a, minutesAgo: Double(50 - $0)) }
    attempts.append(attempt(unsure, session: a, minutesAgo: 1))
    let p = SoundProgress(soundID: "r", attempts: attempts)
    #expect(p.recent.count == 10)
    #expect(p.parentSummary == "9 of 10 clear")  // the marks: 9 clear + 1 unsure
    #expect(p.summary == "9 clear")
    #expect(p.heard == 12 && p.clear == 9)  // all-time numbers stay separate
    // A ring beside the summary uses the same ten tries, not the all-time rate.
    #expect(p.recentClearRate == 0.9)
    #expect(SoundProgress(soundID: "r", attempts: []).recentClearRate == nil)
  }

  @Test func unsureOnlyIsNotClearYet() {
    let p = SoundProgress(
      soundID: "r", attempts: [attempt(unsure, session: UUID(), minutesAgo: 1)])
    #expect(p.clearRate == 0)
    // Child-facing: just the count, never "not clear yet". The Progress tab keeps the detail.
    #expect(p.summary == "1 try")
    #expect(p.parentSummary == "Not clear yet")
    let offline = SoundProgress(
      soundID: "r", attempts: [attempt(.noFeedback, session: UUID(), minutesAgo: 1)])
    #expect(offline.summary == "1 try")
    #expect(offline.parentSummary == "1 try, no feedback yet")
    #expect(offline.clearRate == nil)
    #expect(SoundProgress(soundID: "r", attempts: []).summary == "Not practiced yet")
    let two = SoundProgress(
      soundID: "r",
      attempts: [attempt(unsure, session: UUID(), minutesAgo: 2), attempt(.noFeedback, session: UUID(), minutesAgo: 1)])
    #expect(two.summary == "2 tries")
  }

  @Test func groupsPracticeSessionsNewestFirst() {
    let old = UUID()
    let new = UUID()
    let check = UUID()
    let attempts = [
      attempt(wrong, session: old, minutesAgo: 600), attempt(clear, session: old, minutesAgo: 599),
      attempt(clear, session: new, minutesAgo: 2), attempt(clear, session: new, minutesAgo: 1),
      attempt(wrong, session: check, minutesAgo: 900, kind: .check),
    ]
    let p = SoundProgress(soundID: "r", attempts: attempts)
    #expect(p.sessions.map(\.id) == [new, old])
    #expect(p.sessions[0].clear == 2)
    #expect(p.sessions[1].heard == 2)
    #expect(p.heard == 5)  // check answers count too
  }

  @Test func otherSoundsAreIgnored() {
    let s = WordLibrary.word("sun", soundID: "s")!
    let attempts = [Attempt(kind: .practice, sessionID: UUID(), word: s, outcome: clear)]
    #expect(SoundProgress(soundID: "r", attempts: attempts).totalTries == 0)
  }

  @Test func attemptStoresTheContractFields() {
    let a = attempt(.tryAgain(.init(verdict: .substitution, heardPhone: "W", pattern: "gliding", confidence: 0.84, start: 0.18, end: 0.27, modelVersion: "v2")), session: UUID(), minutesAgo: 0)
    #expect(a.word == "rabbit")
    #expect(a.soundID == "r")
    #expect(a.targetPhone == "R")
    #expect(a.verdict == .substitution)
    #expect(a.heardPhone == "W")
    #expect(a.pattern == "gliding")
    #expect(a.modelVersion == "v2")
  }

  /// The practice calendar shows the weeks since the first try, from one to five.
  @Test func calendarWeeksSinceTheFirstTry() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.firstWeekday = 1  // Sunday
    let wednesday = Date(timeIntervalSince1970: 1_765_324_800)  // 2025-12-10, a Wednesday
    func tried(daysAgo: Double) -> Attempt {
      Attempt(
        date: wednesday.addingTimeInterval(-daysAgo * 86_400), kind: .practice, sessionID: UUID(),
        word: r, outcome: clear)
    }
    func weeks(_ attempts: [Attempt]) -> Int {
      PracticeCalendar.weeks(attempts: attempts, now: wednesday, calendar: calendar)
    }
    #expect(weeks([]) == 1)
    #expect(weeks([tried(daysAgo: 3)]) == 1)  // Sunday of this week
    #expect(weeks([tried(daysAgo: 4)]) == 2)  // last Saturday
    #expect(weeks([tried(daysAgo: 1), tried(daysAgo: 17)]) == 3)
    #expect(weeks([tried(daysAgo: 200)]) == 5)
  }
}

@Suite("Store")
struct StoreTests {
  @Test func roundTripsThroughDisk() throws {
    let url = URL.temporaryDirectory.appending(path: "cadence-test-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = AppStore(fileURL: url)
    store.saveProfile(Profile(name: "Maya", age: 7))
    store.setFocus(["r", "s", "r"])
    store.record(
      Attempt(kind: .practice, sessionID: UUID(), word: WordLibrary.word("rabbit", soundID: "r")!, outcome: wrong))
    store.update { $0.mouthCalibration = .uncalibrated }
    let reloaded = AppStore(fileURL: url)
    #expect(reloaded.data.profile == Profile(name: "Maya", age: 7))
    #expect(reloaded.data.focusSounds == ["r", "s"])
    #expect(reloaded.data.attempts.count == 1)
    #expect(reloaded.data.attempts.first?.heardPhone == "W")
    #expect(reloaded.data.mouthCalibration?.ranges.count == MouthFeature.allCases.count)
  }

  @Test func unreadableFileIsKeptAside() throws {
    let url = URL.temporaryDirectory.appending(path: "cadence-bad-\(UUID().uuidString).json")
    defer {
      try? FileManager.default.removeItem(at: url)
      try? FileManager.default.removeItem(at: url.appendingPathExtension("unreadable"))
    }
    try Data("not json".utf8).write(to: url)
    let store = AppStore(fileURL: url)
    #expect(store.data.profile == nil)
    #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("unreadable").path()))
    // Told once, then not again.
    #expect(store.foundUnreadableData)
    store.acknowledgeUnreadableData()
    #expect(!store.foundUnreadableData)
  }

  @Test func eraseClearsTheFeedbackServiceAddress() throws {
    let suite = "cadence-erase-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    AnalysisEndpoint.setBaseURL(URL(string: "http://192.168.1.20:8765"), in: defaults)
    #expect(AnalysisEndpoint.baseURL(in: defaults).host() == "192.168.1.20")
    let store = AppStore.inMemory()
    store.saveProfile(Profile(name: "Maya", age: 7))
    let recordings = URL.temporaryDirectory.appending(path: "cadence-none-\(UUID().uuidString)")
    try store.eraseEverything(recordings: recordings, defaults: defaults)
    #expect(AnalysisEndpoint.baseURL(in: defaults) == AnalysisEndpoint.defaultBaseURL)
    #expect(defaults.string(forKey: "analysis.baseURL") == nil)
    #expect(store.data.profile == nil)
  }

  @Test func failedSaveIsReported() throws {
    // A file where the store's folder should be: every write fails.
    let blocker = URL.temporaryDirectory.appending(path: "cadence-blocker-\(UUID().uuidString)")
    try Data().write(to: blocker)
    defer { try? FileManager.default.removeItem(at: blocker) }
    let store = AppStore(fileURL: blocker.appending(path: "cadence.json"))
    #expect(!store.saveFailed)
    store.saveProfile(Profile(name: "", age: 8))
    #expect(store.saveFailed)
    #expect(store.data.profile?.age == 8)  // practice carries on in memory
  }

  @Test func excludesExistingRecoveryAndAtomicReplacementsFromBackup() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "cadence.json")
    try Data("corrupt".utf8).write(to: url)
    let store = AppStore(fileURL: url, dataDirectory: dir)
    for age in [8, 9] {
      store.saveProfile(Profile(name: "", age: age))
      for target in [dir, url, url.appendingPathExtension("unreadable")] {
        #expect(try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
      }
    }
    let recordings = dir.appending(path: "attempts")
    try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
    try store.eraseEverything(recordings: recordings)
    #expect(!FileManager.default.fileExists(atPath: dir.path()))
    try store.eraseEverything(recordings: recordings)
    store.saveProfile(Profile(name: "", age: 8))
    #expect(AppStore(fileURL: url).data.profile?.age == 8)
  }

  @Test func eraseFailurePreservesProfile() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = AppStore(fileURL: dir.appending(path: "saved"))
    store.saveProfile(Profile(name: "", age: 9))
    let loop = dir.appending(path: "cycle")
    try FileManager.default.createSymbolicLink(at: loop, withDestinationURL: loop)
    #expect(throws: (any Error).self) { try store.eraseEverything(recordings: loop.appending(path: "attempts")) }
    #expect(store.data.profile?.age == 9)
    #expect(AppStore(fileURL: dir.appending(path: "saved")).data.profile?.age == 9)
  }

  @Test func profileDisplayName() {
    #expect(Profile(name: "  ", age: 8).displayName == nil)
    #expect(Profile(name: " Leo ", age: 8).displayName == "Leo")
  }
}

@Suite("Practice model with a test service")
struct PracticeModelTests {
  @Test func storesRealVerdictsOnly() async throws {
    let service = PreviewAnalysisService(script: [
      .unusable(.tooQuiet), .substitution(heard: "W", pattern: "gliding"), .correct,
    ])
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    app.store.saveProfile(Profile(name: "", age: 8))
    let model = PracticeModel(app: app, soundID: "r")

    await model.startRecording()
    await model.stopRecording()
    #expect(model.result?.outcome == .notCaught(.tooQuiet))
    #expect(app.store.data.attempts.isEmpty)

    model.again()
    await model.startRecording()
    await model.stopRecording()
    #expect(model.session.triesUsed == 1)
    #expect(app.store.data.attempts.last?.verdict == .substitution)
    #expect(service.analyzedRequests.allSatisfy { $0.age == 8 && $0.targets.count == 1 })

    model.next()
    await model.startRecording()
    await model.stopRecording()
    #expect(app.store.data.attempts.map(\.verdict) == [.substitution, .correct])
    #expect(app.serviceStatus == .available(modelVersion: "preview"))
    model.close()
  }

  @Test func unreachableServiceMeansNoFeedbackNotAVerdict() async {
    let service = PreviewAnalysisService(script: [.unreachable])
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    let model = PracticeModel(app: app, soundID: "s")
    await model.startRecording()
    await model.stopRecording()
    #expect(model.result?.outcome == .noFeedback)
    #expect(model.result?.serviceError == true)
    #expect(app.serviceStatus == .unavailable)
    #expect(app.store.data.attempts.first?.verdict == nil)
    #expect(model.tryController.recording != nil)  // still replayable
    model.close()
  }

  @Test func soundCheckRunsToResults() async throws {
    let service = PreviewAnalysisService(script: UITestScript.script)
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    let model = SoundCheckModel(app: app)
    await model.begin()
    #expect(model.stage == .word)
    var guardCount = 0
    while model.stage != .handback, guardCount < 30 {
      await model.startRecording()
      await model.stopRecording()
      guardCount += 1
    }
    #expect(guardCount == 14)  // retries for the quiet recording and the unmatched "leaf"
    let record = try #require(model.savedRecord)
    #expect(record.soundsToWorkOn.isEmpty)  // positive-only: no error verdicts
    #expect(record.notYetClear.map(\.soundID) == ["th", "r", "l", "s"])
    #expect(NextPractice.suggestedFocus(from: record) == ["th", "r", "l"])
    #expect(app.store.data.checks.count == 1)
    #expect(app.store.data.attempts.count == 12)
    #expect(app.store.data.attempts.allSatisfy { $0.verdict == .correct || $0.verdict == .unsure })
    model.showResults()
    #expect(model.stage == .results)
    model.choose(["th", "r"])
    #expect(app.store.data.focusSounds == ["th", "r"])
    model.close()
  }

  @Test func soundCheckAsksOnceThenMovesOnAfterUnmatchedWords() async throws {
    let service = PreviewAnalysisService(script: [.wrongWord])
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    let model = SoundCheckModel(app: app)
    await model.begin()
    await model.startRecording()
    await model.stopRecording()
    guard case .again(let copy) = model.stage else {
      Issue.record("expected to be asked again, got \(model.stage)")
      return
    }
    #expect(copy.headline == "Hmm, I didn’t hear “key”.")
    #expect(copy.detail == "Tap Hear it, then try again.")
    await model.startRecording()
    await model.stopRecording()
    #expect(model.stage == .word)
    #expect(model.word?.text == "goat")
    #expect(model.check.items.first?.unmatched == true)
    model.close()
  }

  @Test func abandonedCheckSavesNothing() async {
    let service = PreviewAnalysisService(script: [.correct])
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    let model = SoundCheckModel(app: app)
    await model.begin()
    for _ in 0..<5 {
      await model.startRecording()
      await model.stopRecording()
    }
    #expect(model.hasProgress)
    model.close()
    #expect(app.store.data.attempts.isEmpty)
    #expect(app.store.data.checks.isEmpty)
  }

  @Test func soundCheckStopsWhenServiceIsDown() async {
    let service = PreviewAnalysisService(script: [.unreachable])
    let app = AppModel(store: .inMemory(), service: service, makeRecorder: { SilentRecorder() }, faceTracker: FaceTracker(isSupported: false))
    let model = SoundCheckModel(app: app)
    await model.begin()
    await model.startRecording()
    await model.stopRecording()
    #expect(model.stage == .serviceDown)
    #expect(app.store.data.attempts.isEmpty)
  }
}

@Suite("Grown-up gate")
struct GrownUpGateTests {
  @Test func settingsStayOpenUntilTheAppGoesToTheBackground() {
    var lock = GrownUpLock()
    #expect(!lock.settingsOpen)
    lock.unlockSettings()
    #expect(lock.settingsOpen)
    // Control Center or a call banner only makes the app inactive.
    lock.scenePhaseChanged(to: .inactive)
    lock.scenePhaseChanged(to: .active)
    #expect(lock.settingsOpen)
    lock.scenePhaseChanged(to: .background)
    #expect(!lock.settingsOpen)
  }

  @Test @MainActor func onlyTheDebugArgumentSkipsTheGate() {
    #expect(!AppModel.launch(arguments: ["-cadence-ui-test"]).grownUp.settingsOpen)
    let skipped = AppModel.launch(arguments: ["-cadence-ui-test", "-cadence-skip-gate"])
    #expect(skipped.grownUp.bypassed)
    skipped.grownUp.scenePhaseChanged(to: .background)
    #expect(skipped.grownUp.settingsOpen)
  }
}

/// Never answers: the request only ends when the try is cancelled.
nonisolated private struct SilentService: AnalysisService {
  func health() async throws -> ServiceHealth { throw AnalysisError.unreachable }
  func analyze(_ request: AnalysisRequest, audio: URL) async throws -> AnalysisResponse {
    try await Task.sleep(for: .seconds(60))
    throw AnalysisError.unreachable
  }
}

@Suite("Cancelling while the service listens")
@MainActor
struct CancelListeningTests {
  @Test func cancelledPracticeTryIsNotCounted() async {
    let app = AppModel(
      store: .inMemory(), service: SilentService(), makeRecorder: { SilentRecorder() },
      faceTracker: FaceTracker(isSupported: false))
    let model = PracticeModel(app: app, soundID: "r")
    let word = model.word
    await model.startRecording()
    let stop = Task { await model.stopRecording() }
    while model.tryController.phase != .listening { await Task.yield() }
    let started = Date.now
    model.cancelListening()
    await stop.value
    #expect(Date.now.timeIntervalSince(started) < 5)  // the request itself was cancelled
    #expect(model.result == nil)
    #expect(model.session.triesUsed == 0)
    #expect(model.resultCount == 0)
    #expect(model.word == word)
    #expect(model.tryController.phase == .idle)
    #expect(app.store.data.attempts.isEmpty)
    #expect(app.serviceStatus != .unavailable)  // not blamed on the service
    model.close()
  }

  @Test func cancelledCheckWordIsAskedAgain() async {
    let app = AppModel(
      store: .inMemory(), service: SilentService(), makeRecorder: { SilentRecorder() },
      faceTracker: FaceTracker(isSupported: false))
    let model = SoundCheckModel(app: app)
    let word = model.word
    await model.startRecording()
    let stop = Task { await model.stopRecording() }
    while model.tryController.phase != .listening { await Task.yield() }
    model.cancelListening()
    await stop.value
    #expect(model.stage == .intro)  // unchanged: not moved on, not "service down"
    #expect(model.check.index == 0)
    #expect(model.word == word)
    #expect(app.store.data.attempts.isEmpty)
    model.close()
  }
}

@MainActor
private final class PendingRecorder: Recorder {
  var permission: CheckedContinuation<Bool, Never>?
  var started = false
  func requestPermission() async -> Bool {
    await withCheckedContinuation { permission = $0 }
  }
  func start(bufferSink: AudioBufferSink?) throws { started = true }
  func stop() -> Recording? { nil }
  func cancel() {}
  func live() -> LiveAudio { LiveAudio(level: 0) }
}

@Test @MainActor func interruptInvalidatesPendingMicrophoneStart() async {
  let recorder = PendingRecorder()
  let app = AppModel(store: .inMemory(), makeRecorder: { recorder })
  let model = PracticeModel(app: app, soundID: "r")
  let start = Task { await model.startRecording() }
  while recorder.permission == nil { await Task.yield() }
  model.interrupt()
  recorder.permission?.resume(returning: true)
  await start.value
  #expect(!recorder.started)
  #expect(model.tryController.phase == .idle)
}

@Test @MainActor func finishingPracticeStopsPendingCameraStart() async {
  let gate = PendingRecorder()
  let tracker = FaceTracker(isSupported: true) { await gate.requestPermission() }
  let app = AppModel(store: .inMemory(), faceTracker: tracker)
  let model = PracticeModel(app: app, soundID: "r")
  let start = Task { await tracker.start() }
  while gate.permission == nil { await Task.yield() }
  model.finish()
  #expect(tracker.state == .off)
  gate.permission?.resume(returning: false)
  await start.value
  #expect(tracker.state == .off)
}
