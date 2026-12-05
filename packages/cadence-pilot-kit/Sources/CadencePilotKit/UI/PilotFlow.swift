import Foundation
import Observation
import CryptoKit
#if canImport(UIKit)
  import UIKit
#endif

/// The adult-run pilot flow. Session rules live in `VisitRecord`; this class connects them to
/// the recorder, the store and the screens.
@MainActor
@Observable
final class PilotFlow {
  enum Screen: Hashable { case start, setup, consent, assent, micCheck, session, finish }

  enum Ending: Equatable { case finished, endedEarly, childSaidNo }

  var screen: Screen = .start
  var setup: VisitSetup
  var record: VisitRecord?
  var ending: Ending = .finished
  var error: String?

  // Session
  var message = SessionCopy.firstTry
  var adultHint: String?
  private var backgrounded = false
  private var interrupted = false
  private var audioAvailable: Bool { !backgrounded && !interrupted }
  private var visitBuild: String {
    switch configuration.audio {
    case .synthetic: "synthetic"
    case .microphone: configuration.appBuild
    }
  }
  private var audioID: UUID?
  var audioBusy: Bool { audioID != nil || recorder.isRecording }

  // Mic check
  var micLevel: AudioChecks.MicLevel?
  var micPermissionDenied = false

  // Export
  var isExporting = false
  var exportedZip: URL?
  var exportHandedOff = false

  let configuration: PilotKitConfiguration
  let store: PilotStore
  let wordList: PilotWordList
  let consent: ConsentText
  let recorder: TakeRecorder
  private let speaker: PromptPlayback?
  private let onFinish: (PilotKitResult) -> Void
  var savedVisits: [VisitRecord] = []

  init(configuration: PilotKitConfiguration, captureOverride: AudioCapture? = nil, promptOverride: PromptPlayback? = nil, onFinish: @escaping (PilotKitResult) -> Void) throws {
    self.configuration = configuration
    self.onFinish = onFinish
    wordList = try configuration.wordListURL.map(PilotWordList.load) ?? PilotWordList.bundledSample()
    consent = try configuration.consentURL.map(ConsentText.load) ?? ConsentText.bundled()
    if case .microphone = configuration.audio {
      guard let url = configuration.wordListURL, configuration.consentURL != nil,
        SHA256.hash(data: try Data(contentsOf: url)).map({ String(format: "%02x", $0) }).joined()
          == "d6350bf0d3095235b015a665431974eb9b9148b7611ebe0bd97d2af8d788db60",
        wordList.listID == "sz-pilot-v1", !consent.draft,
        !configuration.appBuild.isEmpty, configuration.appBuild != "synthetic", !consent.version.isEmpty,
        configuration.approvedBuild == configuration.appBuild,
        configuration.approvedConsentVersion == consent.version
      else { throw ConfigurationError.studyResourcesRequired }
    }
    store = try PilotStore(root: configuration.storeRoot)
    let capture: AudioCapture =
      switch configuration.audio {
      case .microphone: MicrophoneCapture()
      case .synthetic(let script): SyntheticCapture(script: script)
      }
    switch configuration.audio {
    case .microphone: speaker = WordSpeaker()
    case .synthetic: speaker = promptOverride
    }
    recorder = TakeRecorder(capture: captureOverride ?? capture)
    setup = VisitSetup(participantCode: "", visit: 1, stratum: .natural, ageYears: 0, administeredBy: .slp)
    refreshVisits()
  }

  enum ConfigurationError: Error, CustomStringConvertible {
    case studyResourcesRequired
    var description: String { "Study recording requires the frozen word list, approved build and reviewed consent version." }
  }

  func refreshVisits() {
    do { savedVisits = try store.visits() }
    catch { self.error = "Saved visits could not be loaded." }
  }

  // MARK: Navigation

  func close() {
    releaseAudio()
    if let record, record.phase != .exported {
      guard commit(record) else { return }
      backgrounded = true
      onFinish(.savedForLater(record.id))
    } else {
      onFinish(.closed)
    }
  }

  func beginNewVisit() {
    exportedZip = nil
    exportHandedOff = false
    micLevel = nil
    micPermissionDenied = false
    setup = VisitSetup(participantCode: "", visit: 1, stratum: .natural, ageYears: 0, administeredBy: .slp)
    record = nil
    screen = .setup
  }

  func confirmSetup() {
    setup.participantCode = ParticipantCode.normalize(setup.participantCode)
    guard setup.isValid else { return }
    if savedVisits.contains(where: { $0.manifest.participantCode == setup.participantCode && $0.manifest.visit == setup.visit }) {
      error = PilotStore.StoreError.visitExists("").description
      return
    }
    screen = .consent
  }

  /// Nothing is stored until the parent has agreed and the child has answered.
  func parentAgreed() { screen = .assent }

  func parentDeclined() {
    record = nil
    screen = .start
  }

  func childAgreed() {
    guard let record = makeRecord() else { return }
    do {
      try store.create(record)
      self.record = record
      refreshVisits()
      screen = .micCheck
    } catch { self.error = String(describing: error) }
  }

  func childSaidNo() {
    guard var record = makeRecord() else { return }
    record.recordAssentRefused()
    do {
      try store.create(record)
      self.record = record
      ending = .childSaidNo
      refreshVisits()
      screen = .finish
    } catch { self.error = String(describing: error) }
  }

  private func makeRecord() -> VisitRecord? {
    let now = configuration.now()
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return VisitRecord.make(
      setup: setup, wordList: wordList, consentVersion: consent.version,
      sessionDate: formatter.string(from: now), appBuild: visitBuild,
      deviceModel: configuration.deviceModel, studyID: configuration.studyID, createdAt: now)
  }

  func resume(_ visit: VisitRecord) {
    if visit.phase == .inSession {
      let m = visit.manifest
      guard m.appBuild == visitBuild, m.wordlistID == wordList.listID,
        m.studyID == configuration.studyID, m.consent.parentConsentVersion == consent.version,
        m.visitPlanID == wordList.planID(for: m.participantCode), m.consent.childAssent
      else { error = "The saved visit does not match the approved study configuration."; return }
    }
    releaseAudio()
    micLevel = nil
    micPermissionDenied = false
    record = visit
    exportedZip = nil
    exportHandedOff = visit.phase == .exported
    switch visit.phase {
    case .inSession:
      resetMessage()
      screen = .micCheck
    case .finished, .exported:
      ending = visit.manifest.consent.childAssent ? .finished : .childSaidNo
      screen = .finish
    }
  }

  func delete(_ visit: VisitRecord) {
    do { try store.delete(visit.id) }
    catch { self.error = "The visit could not be deleted."; return }
    if record?.id == visit.id { record = nil }
    refreshVisits()
  }

  // MARK: Mic check

  func runMicCheck() async {
    guard audioAvailable, screen == .micCheck, !audioBusy, record?.manifest.consent.childAssent == true else { return }
    let token = UUID()
    audioID = token
    defer { if audioID == token { audioID = nil } }
    micLevel = nil
    guard await ensurePermission(token) else { return }
    do {
      try await PilotAudioSession.activate()
      guard audioID == token, !Task.isCancelled else { return }
      let samples = try await recorder.record(.fixed(3))
      guard audioID == token, screen == .micCheck else { return }
      micLevel = AudioChecks.micLevel(samples)
      if case .microphone = configuration.audio, let micLevel { Announce.say(Self.micText(micLevel)) }
    } catch {
      if audioID == token, !(error is CancellationError) { self.error = "The microphone check was interrupted. Try again." }
    }
  }

  static func micText(_ level: AudioChecks.MicLevel) -> String {
    switch level {
    case .tooQuiet: "Too quiet. Move the phone closer, or find a quieter spot."
    case .ok: "Sounds good."
    case .tooLoud: "Too loud. Hold the phone a little further away."
    }
  }

  private func ensurePermission(_ token: UUID) async -> Bool {
    let granted = await recorder.requestPermission()
    guard audioID == token, !Task.isCancelled else { return false }
    micPermissionDenied = !granted
    return granted
  }

  func startSession() {
    guard audioAvailable, screen == .micCheck, !audioBusy else { return }
    resetMessage()
    screen = .session
    setIdleTimer(disabled: true)
  }

  // MARK: Session

  var currentStep: VisitStep? { record?.currentStep }

  var currentBlock: Block? { currentStep.flatMap { record?.block($0) } }

  var currentGuard: GuardTrial? {
    if case .guardTrial(let i) = currentStep { return record?.manifest.guards[i] }
    return nil
  }

  var isLastStep: Bool {
    guard let record else { return false }
    return record.step == record.steps.count - 1
  }

  /// The current block has all its tries, or the single guard take has been captured.
  var stepReady: Bool {
    if let block = currentBlock { return VisitRecord.isFull(block) }
    if let g = currentGuard { return g.file != nil }
    return false
  }

  func hearIt() async {
    guard let speaker, audioAvailable, screen == .session, !audioBusy, record?.canHearModel == true, let block = currentBlock else { return }
    let token = UUID()
    audioID = token
    defer { if audioID == token { speaker.stop(); audioID = nil } }
    do {
      try await PilotAudioSession.activate()
      guard audioID == token, !Task.isCancelled else { return }
      await speaker.say(block.word)
    } catch { if !(error is CancellationError) { self.error = "The word could not be played." } }
  }

  func recordTake() async {
    guard audioAvailable, screen == .session, !audioBusy, let visitID = record?.id,
      let step = currentStep, let id = record?.nextTakeID else { return }
    let token = UUID()
    audioID = token
    defer { if audioID == token { audioID = nil } }
    guard await ensurePermission(token) else { return }
    adultHint = nil
    message = SessionCopy.listening
    let mode: Endpointer.Mode =
      switch currentGuard?.type {
      case .quietRoom: Endpointer.quietRoom
      case .clap: Endpointer.clap
      default: Endpointer.speech
      }
    let samples: [Float]
    do {
      try await PilotAudioSession.activate()
      guard audioID == token, !Task.isCancelled else { return }
      samples = try await recorder.record(mode)
    } catch {
      guard audioID == token else { return }
      if error is CancellationError { resetMessage(); return }
      self.error = "The microphone could not start."
      resetMessage()
      return
    }
    guard audioID == token, screen == .session, var record, record.id == visitID,
      record.currentStep == step, record.nextTakeID == id else { return }
    // Nonspeech checks are kept as recorded; quiet is the point of the quiet-room check.
    let isNonspeech = currentGuard.map { $0.type != .wrongWord } ?? false
    let quality = isNonspeech ? .usable : AudioChecks.takeQuality(samples)
    let duration = Double(samples.count) / Double(WAV.sampleRate)
    guard !samples.isEmpty else {
      message = SessionCopy.reask
      adultHint = SessionCopy.tooQuietHint
      return
    }
    do {
      let status = record.addTake(durationS: duration, usable: quality == .usable)
      try store.commitTake(samples, record: record, file: "audio/\(id).wav")
      self.record = record
      if status == .retryUnusable && currentGuard == nil {
        message = SessionCopy.reask
        adultHint = quality == .clipped ? SessionCopy.clippedHint : SessionCopy.tooQuietHint
      } else if let block = record.block(step) {
        message = SessionCopy.afterTake(
          done: VisitRecord.triesDone(block), of: VisitRecord.tries(for: block.kind), isLastBlock: isLastStep)
      } else {
        message = "Got it."
      }
      if case .microphone = configuration.audio { Announce.say(message) }
    } catch {
      self.error = "The recording could not be saved."
    }
  }

  func skipTry() {
    guard var record else { return }
    guard !audioBusy else { return }
    record.skip()
    guard commit(record) else { return }
    if currentGuard == nil, let block = currentBlock, VisitRecord.isFull(block) {
      message = SessionCopy.afterTake(done: VisitRecord.triesDone(block), of: VisitRecord.tries(for: block.kind), isLastBlock: isLastStep)
    } else {
      message = SessionCopy.skipped
    }
    adultHint = nil
    checkFinished()
  }

  func next() {
    guard var record else { return }
    guard !audioBusy else { return }
    record.advance()
    guard commit(record) else { return }
    resetMessage()
    checkFinished()
  }

  func refuseBlock() {
    guard var record else { return }
    guard !audioBusy else { return }
    record.refuseBlock()
    guard commit(record) else { return }
    resetMessage()
    checkFinished()
  }

  func endEarly() {
    guard var record else { return }
    stopAudio()
    record.endEarly()
    guard commit(record) else { return }
    ending = .endedEarly
    leaveSession()
  }

  func saveForLater() {
    releaseAudio()
    guard let record, commit(record) else { return }
    backgrounded = true
    setIdleTimer(disabled: false)
    onFinish(.savedForLater(record.id))
  }

  private func checkFinished() {
    if record?.phase == .finished {
      ending = .finished
      leaveSession()
    }
  }

  private func leaveSession() {
    setIdleTimer(disabled: false)
    PilotAudioSession.deactivate()
    refreshVisits()
    screen = .finish
  }

  private func resetMessage() {
    message = currentGuard == nil ? SessionCopy.firstTry : ""
    adultHint = nil
  }

  func stopAudio() {
    audioID = nil
    recorder.stop()
    speaker?.stop()
  }

  private func releaseAudio() {
    stopAudio()
    PilotAudioSession.deactivate()
  }

  private func commit(_ updated: VisitRecord) -> Bool {
    do {
      try store.save(updated)
      record = updated
      return true
    } catch {
      self.error = "The visit could not be saved."
      return false
    }
  }

  func persist() {
    guard let record else { return }
    do { try store.save(record) } catch { self.error = "The visit could not be saved." }
  }

  /// Called when the app moves to the background: stop listening and save.
  func becameActive() { backgrounded = false }

  func audioInterruption(began: Bool) {
    interrupted = began
    if began { releaseAudio(); resetMessage() }
  }

  func suspend() {
    backgrounded = true
    releaseAudio()
    resetMessage()
    persist()
  }

  private func setIdleTimer(disabled: Bool) {
    #if canImport(UIKit)
      UIApplication.shared.isIdleTimerDisabled = disabled
    #endif
  }

  // MARK: Export

  func export() async {
    guard var record else { return }
    isExporting = true
    defer { isExporting = false }
    do {
      record.manifest.notes = record.manifest.notes.trimmingCharacters(in: .whitespacesAndNewlines)
      guard commit(record) else { return }
      let zip = try store.export(record).zip
      exportedZip = zip
      let handedOff: Bool
      switch configuration.share {
      case .systemSheet: handedOff = await ShareSheet.present(zip)
      case .custom(let share): handedOff = await share(zip)
      }
      if handedOff {
        record.phase = .exported
        record.exportedAt = configuration.now()
        guard commit(record) else { return }
        exportHandedOff = true
        refreshVisits()
      }
    } catch {
      self.error = String(describing: error)
    }
  }

  func deleteAfterExport() {
    guard let record else { return }
    do {
      try store.delete(record.id)
      self.record = nil
      onFinish(.exported(record.id, deleted: true))
    } catch { self.error = "The visit could not be deleted." }
  }

  func doneAfterExport() {
    guard let record else { return }
    onFinish(.exported(record.id, deleted: false))
  }
}
