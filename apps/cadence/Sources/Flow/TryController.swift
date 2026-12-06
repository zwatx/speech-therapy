import Foundation

/// Runs one try at a time: record (with optional face frames and a live sound guide), then
/// send the recording to the analysis service and interpret the answer.
@Observable
final class TryController {
  enum Phase: Equatable {
    case idle
    case recording
    case listening
    case done
  }

  struct Result: Equatable {
    let outcome: TryOutcome
    let lips: LipResult?
    /// Set when the service couldn't be reached or failed.
    let serviceError: Bool
    /// The answering model, whenever the service answered (even "didn't catch that").
    let modelVersion: String?
  }

  private(set) var phase: Phase = .idle
  private(set) var level: Float = 0
  /// Meter levels for the current or latest recording, about 30 a second, for the waveform.
  private(set) var levels: [Float] = []
  private(set) var recording: Recording?
  /// True after the microphone permission was refused; the screen shows an alert.
  var micDenied = false
  private(set) var recordError = false
  /// Set when a recording hits the length limit, so the screen can finish it.
  private(set) var reachedTimeLimit = false

  private let recorder: any Recorder
  private let faceTracker: FaceTracker
  let acousticGuide: (any AcousticGuide)?
  private var meterTask: Task<Void, Never>?
  /// The request to the service for the current try, so a cancel also stops it.
  private var analysisTask: Task<AnalysisResponse, any Error>?
  /// Identifies the current try, so an answer that arrives after a cancel is dropped.
  private var tryID = UUID()

  init(recorder: any Recorder, faceTracker: FaceTracker, acousticGuide: (any AcousticGuide)? = nil) {
    self.recorder = recorder
    self.faceTracker = faceTracker
    self.acousticGuide = acousticGuide
  }

  private(set) var awaitingPermission = false

  var isBusy: Bool { phase == .recording || phase == .listening }

  /// Starts recording. Returns false when the microphone isn't available.
  func start(soundID: String, age: Int?, mirrorEnabled: () -> Bool = { false }) async -> Bool {
    guard !awaitingPermission, !isBusy else { return false }
    let id = UUID()
    tryID = id
    discardRecording()
    recordError = false
    awaitingPermission = true
    let granted = await recorder.requestPermission()
    guard tryID == id, !isBusy else { return false }
    awaitingPermission = false
    guard granted else {
      micDenied = true
      return false
    }
    micDenied = false
    // The first press after allowing the microphone: keep audio ready for the next ones.
    recorder.warmUp()
    let guide = acousticGuide.flatMap { $0.supports(soundID: soundID) ? $0 : nil }
    guide?.begin(soundID: soundID, age: age)
    do {
      try recorder.start(bufferSink: guide?.makeBufferSink())
    } catch {
      guide?.end()
      recordError = true
      return false
    }
    reachedTimeLimit = false
    levels = []
    if mirrorEnabled() { faceTracker.beginCapture() }
    phase = .recording
    startMeter()
    return true
  }

  /// Stops recording and asks the service. Returns nil if nothing was captured or the try
  /// was cancelled while the service was listening.
  func finish(
    word: PracticeWord, age: Int?, service: any AnalysisService,
    calibration: MouthCalibration
  ) async -> Result? {
    guard phase == .recording else { return nil }
    let id = tryID
    stopMeter()
    guard let recording = recorder.stop() else {
      _ = faceTracker.endCapture(audioStart: nil)
      phase = .idle
      recordError = true
      return nil
    }
    let track = faceTracker.endCapture(audioStart: recording.startTime)
    self.recording = recording
    phase = .listening
    let outcome: TryOutcome
    var serviceError = false
    var modelVersion: String?
    let request = AnalysisRequest(word: word, age: age)
    let task = Task { try await service.analyze(request, audio: recording.url) }
    analysisTask = task
    do {
      let response = try await task.value
      outcome = TryOutcome(response: response, word: word)
      modelVersion = response.modelVersion
    } catch {
      outcome = .noFeedback
      serviceError = true
    }
    // Cancelled or backgrounded while the service was listening: no answer, and no try used.
    guard tryID == id, phase == .listening else { return nil }
    analysisTask = nil
    // Compare lips only for real verdicts with timing; the frames are dropped afterwards.
    var lips: LipResult?
    // Lips are shown only beside a real verdict, never next to "hard to tell", and only when
    // the face frames line up with the recording.
    if let track, let feedback = outcome.feedback, feedback.verdict.isJudgment,
      track.overlaps(recordingDuration: recording.duration)
    {
      lips = LipCheck.evaluate(
        soundID: word.soundID, track: track, start: feedback.start, end: feedback.end,
        calibration: calibration)
    }
    phase = .done
    return Result(
      outcome: outcome, lips: lips, serviceError: serviceError, modelVersion: modelVersion)
  }

  /// Stops any recording and forgets any answer still on its way. A try cancelled here never
  /// counts.
  func cancel() {
    tryID = UUID()
    awaitingPermission = false
    analysisTask?.cancel()
    analysisTask = nil
    if phase == .recording {
      stopMeter()
      recorder.cancel()
      _ = faceTracker.endCapture(audioStart: nil)
      levels = []
    }
    phase = .idle
  }

  func reset() {
    cancel()
    discardRecording()
  }

  /// Recordings are only kept for replay until the next try.
  /// Called while a screen with the microphone is open, so a press records at once.
  func warmUp() { recorder.warmUp() }
  func coolDown() { recorder.coolDown() }

  func discardRecording() {
    if let recording { try? FileManager.default.removeItem(at: recording.url) }
    recording = nil
    levels = []
  }

  private func startMeter() {
    meterTask?.cancel()
    let started = Date.now
    meterTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        self.level = self.recorder.live().level
        self.levels.append(self.level)
        if Date.now.timeIntervalSince(started) >= MicrophoneRecorder.maxDuration {
          // The recorder has stopped writing; the screen finishes the try.
          self.reachedTimeLimit = true
          return
        }
        try? await Task.sleep(for: .milliseconds(33))
      }
    }
  }

  private func stopMeter() {
    meterTask?.cancel()
    meterTask = nil
    level = 0
    acousticGuide?.end()
  }
}
