import Foundation

/// A ten-try practice session for one sound.
@Observable
final class PracticeModel {
  enum Stage: Equatable {
    case word
    case finished
  }

  private(set) var session: PracticeSession
  private(set) var stage: Stage = .word
  /// The answer for the current word's latest recording, if any.
  private(set) var result: TryController.Result?
  /// Bumped on each counted try, for haptics and the celebration.
  private(set) var resultCount = 0
  let tryController: TryController

  private let app: AppModel

  init(app: AppModel, soundID: String, words: [PracticeWord]? = nil, goal: Int = 10) {
    self.app = app
    var generator = SystemRandomNumberGenerator()
    var list =
      words
      ?? WordLibrary.sessionWords(
        for: soundID, count: goal * 2, age: app.profile?.age, using: &generator)
    #if DEBUG
      if let first = app.debugFirstWord,
        let word = WordLibrary.entries.first(where: { $0.text == first && $0.soundID == soundID })
      {
        list = [word] + list.filter { $0.text != first }
      }
    #endif
    session = PracticeSession(soundID: soundID, words: list, goal: goal)
    tryController = app.newTry()
  }

  var sound: Sound? { Sounds.sound(id: session.soundID) }
  var word: PracticeWord? { session.currentWord }
  var serviceStatus: ServiceStatus { app.serviceStatus }

  #if DEBUG
    /// For the Debug end-to-end test only: what the service actually returned.
    var debugVerdictLine: String? {
      guard app.showsDebugVerdict, let result else { return nil }
      let f = result.outcome.feedback
      return "verdict=\(f?.verdict.rawValue ?? "none") heard=\(f?.heardPhone ?? "none") "
        + "pattern=\(f?.pattern ?? "none") model=\(result.modelVersion ?? "none") "
        + "error=\(result.serviceError)"
    }
  #endif

  var copy: FeedbackCopy? {
    guard let result, let word else { return nil }
    return FeedbackCopy(outcome: result.outcome, word: word, variant: session.triesUsed)
  }

  func startRecording(mirrorEnabled: () -> Bool = { false }) async {
    guard let word else { return }
    result = nil
    app.speaker.stop()
    _ = await tryController.start(soundID: word.soundID, age: app.profile?.age, mirrorEnabled: mirrorEnabled)
  }

  func stopRecording() async {
    guard let word else { return }
    let profile = app.profile
    guard
      let result = await tryController.finish(
        word: word, age: profile?.age, service: app.service,
        calibration: app.store.data.mouthCalibration ?? .uncalibrated)
    else { return }
    app.noteServiceAnswer(result)
    self.result = result
    if session.record(result.outcome) {
      resultCount += 1
      app.store.record(
        Attempt(kind: .practice, sessionID: session.id, word: word, outcome: result.outcome))
    }
  }

  /// Goes to the next word, or to the summary when the session is done.
  func next() {
    tryController.reset()
    result = nil
    if session.isFinished {
      finish()
      return
    }
    session.nextWord()
    if session.isFinished { finish() }
  }

  /// Ends a recording that was interrupted (call, Siri, leaving the app). It never counts.
  func interrupt() {
    if tryController.awaitingPermission || tryController.phase == .recording { tryController.cancel() }
  }

  /// Leaving the app or tapping Cancel while the service is listening: drop that answer.
  /// The try never counts, and the same word is ready again.
  func cancelListening() {
    if tryController.phase == .listening { tryController.cancel() }
  }

  /// Same word, one more go: back to the ready state, so the child can listen first.
  func again() {
    tryController.reset()
    result = nil
  }

  func finish() {
    tryController.reset()
    app.faceTracker.stop()
    stage = .finished
  }

  func close() {
    tryController.reset()
    RecordingFiles.removeAll()
  }
}

/// The sound check: twelve words, then a results page.
@Observable
final class SoundCheckModel {
  enum Stage: Equatable {
    case intro
    case word
    /// Asked to say the current word again, with what to tell the child.
    case again(FeedbackCopy)
    case serviceDown
    /// The child hands the phone back before the grown-up sees results.
    case handback
    case results
  }

  private(set) var check = SoundCheck()
  /// Tries are kept here until the whole check finishes, so an abandoned check never
  /// changes anyone's progress.
  private var pendingAttempts: [Attempt] = []
  private(set) var stage: Stage = .intro
  /// Briefly true after a word is accepted, for the tick.
  private(set) var acceptedCount = 0
  private(set) var savedRecord: SoundCheckRecord?
  let previous: SoundCheckRecord?
  let tryController: TryController
  private let app: AppModel

  init(app: AppModel) {
    self.app = app
    previous = app.store.data.latestCheck
    // The check shows no live guide.
    tryController = app.newTry(withGuide: false)
  }

  var word: PracticeWord? { check.currentWord }
  var name: String? { app.profile?.displayName }

  func begin() async {
    await app.refreshServiceStatus()
    stage = app.serviceStatus == .unavailable ? .serviceDown : .word
  }

  func startRecording() async {
    guard let word else { return }
    app.speaker.stop()
    _ = await tryController.start(soundID: word.soundID, age: app.profile?.age)
  }

  func stopRecording() async {
    guard let word else { return }
    guard
      let result = await tryController.finish(
        word: word, age: app.profile?.age, service: app.service,
        calibration: app.store.data.mouthCalibration ?? .uncalibrated)
    else { return }
    tryController.reset()
    app.noteServiceAnswer(result)
    if result.serviceError {
      stage = .serviceDown
      return
    }
    switch result.outcome {
    case .notCaught, .differentWord:
      // A second unmatched recording moves on as "not clear yet" rather than asking forever.
      if check.record(result.outcome) == .again {
        stage = .again(FeedbackCopy(outcome: result.outcome, word: word))
      } else {
        advanceIfDone()
      }
    default:
      pendingAttempts.append(
        Attempt(kind: .check, sessionID: check.id, word: word, outcome: result.outcome))
      _ = check.record(result.outcome)
      acceptedCount += 1
      advanceIfDone()
    }
  }

  func skip() {
    tryController.reset()
    check.skip()
    advanceIfDone()
  }

  /// Ends a recording that was interrupted. It never counts.
  func interrupt() {
    if tryController.awaitingPermission || tryController.phase == .recording { tryController.cancel() }
  }

  /// Leaving the app or tapping Cancel while the service is listening: drop that answer.
  /// The word is asked again and nothing is saved.
  func cancelListening() {
    if tryController.phase == .listening { tryController.cancel() }
  }

  /// Whether closing now would throw away words already said.
  var hasProgress: Bool { check.index > 0 && savedRecord == nil }

  var isFirstCheck: Bool { previous == nil }

  func showResults() { stage = .results }

  func retryService() async {
    await app.refreshServiceStatus()
    if app.serviceStatus != .unavailable { stage = .word }
  }

  private func advanceIfDone() {
    if check.isFinished {
      let record = check.record()
      app.store.update { data in
        data.attempts.append(contentsOf: pendingAttempts)
        data.checks.append(record)
      }
      pendingAttempts = []
      savedRecord = record
      stage = .handback
    } else {
      stage = .word
    }
  }

  /// Saves which sounds to practice and closes the check.
  func choose(_ soundIDs: [String]) {
    app.store.setFocus(soundIDs + app.store.data.focusSounds.filter { !soundIDs.contains($0) })
  }

  func close() {
    tryController.reset()
    RecordingFiles.removeAll()
  }
}
