import Foundation

/// What the adult enters on the setup screen. No names, no birthdates.
public struct VisitSetup: Codable, Equatable, Sendable {
  public var participantCode: String
  public var visit: Int
  public var stratum: Stratum
  public var ageYears: Int
  public var administeredBy: Administrator
  public var includeAnchors: Bool

  public init(participantCode: String, visit: Int, stratum: Stratum, ageYears: Int, administeredBy: Administrator, includeAnchors: Bool = true) {
    self.participantCode = participantCode
    self.visit = visit
    self.stratum = stratum
    self.ageYears = ageYears
    self.administeredBy = administeredBy
    self.includeAnchors = includeAnchors
  }

  public var isValid: Bool {
    ParticipantCode.isValid(participantCode) && [1, 2].contains(visit) && (6...12).contains(ageYears)
  }
}

/// Where the session is.
public enum VisitStep: Equatable, Sendable {
  case practice(Int)
  case guardTrial(Int)
  case anchor(Int)
}

/// One visit on the device: the manifest as it will be exported, plus where the session is.
/// All session rules live here, so they can be tested without audio or UI.
public struct VisitRecord: Codable, Equatable, Sendable {
  public enum Phase: String, Codable, Sendable {
    /// Recording. `step` says where.
    case inSession
    /// Ended (finished, ended early, or the child said no). Ready to export.
    case finished
    case exported
  }

  public static let practiceTries = 4
  public static let anchorTries = 1
  /// What the adult asks the child to say on the two wrong-word checks. No S or Z.
  public static let wrongWordScript = ["moon", "bed"]

  public var manifest: ExportManifest
  public var includeAnchors: Bool
  public var phase: Phase
  /// Index into `steps`; equal to `steps.count` when everything has been run.
  public var step: Int
  public var createdAt: Date
  public var exportedAt: Date?

  public var id: String { manifest.folderName }

  /// Builds a new visit. Each slot starts in the state it is exported with if the session ends
  /// before reaching it: practice and anchor blocks `incomplete` with no tries, guards `skipped`.
  public static func make(
    setup: VisitSetup, wordList: PilotWordList, consentVersion: String, sessionDate: String,
    appBuild: String, deviceModel: String, studyID: String = ExportManifest.defaultStudyID,
    createdAt: Date = Date()
  ) -> VisitRecord {
    let planID = wordList.planID(for: setup.participantCode)
    let prefix = "\(setup.participantCode)-v\(setup.visit)-"
    let blocks = wordList.practiceWords(planID: planID, visit: setup.visit).enumerated().map {
      Block(blockID: "B\($0.offset + 1)", kind: .practice, word: $0.element)
    }
    let g = wordList.guardWords
    let guards = [
      GuardTrial(guardID: prefix + "G1", type: .wrongWord, prompted: g[0], spokenWord: wrongWordScript[0]),
      GuardTrial(guardID: prefix + "G2", type: .wrongWord, prompted: g[1], spokenWord: wrongWordScript[1]),
      GuardTrial(guardID: prefix + "G3", type: .quietRoom, prompted: g[0], spokenWord: nil),
      GuardTrial(guardID: prefix + "G4", type: .clap, prompted: g[1], spokenWord: nil),
    ]
    let anchors = setup.includeAnchors
      ? wordList.anchors(visit: setup.visit).enumerated().map {
        Block(blockID: "A\($0.offset + 1)", kind: .anchor, word: $0.element)
      } : []
    let manifest = ExportManifest(
      studyID: studyID, participantCode: setup.participantCode, visit: setup.visit,
      stratum: setup.stratum, ageYears: setup.ageYears,
      ageBand: ExportManifest.ageBand(for: setup.ageYears), sessionDate: sessionDate,
      appBuild: appBuild, deviceModel: deviceModel, wordlistID: wordList.listID,
      visitPlanID: planID,
      consent: ConsentRecord(parentConsentVersion: consentVersion, childAssent: true, administeredBy: setup.administeredBy),
      blocks: blocks, guards: guards, anchors: anchors, notes: "")
    return VisitRecord(
      manifest: manifest, includeAnchors: setup.includeAnchors, phase: .inSession, step: 0,
      createdAt: createdAt)
  }

  // MARK: Steps

  public var steps: [VisitStep] {
    manifest.blocks.indices.map(VisitStep.practice)
      + manifest.guards.indices.map(VisitStep.guardTrial)
      + manifest.anchors.indices.map(VisitStep.anchor)
  }

  public var currentStep: VisitStep? {
    guard phase == .inSession, steps.indices.contains(step) else { return nil }
    return steps[step]
  }

  /// The block for a practice or anchor step.
  public func block(_ step: VisitStep) -> Block? {
    switch step {
    case .practice(let i): manifest.blocks[i]
    case .anchor(let i): manifest.anchors[i]
    case .guardTrial: nil
    }
  }

  private mutating func updateBlock(_ step: VisitStep, _ change: (inout Block) -> Void) {
    switch step {
    case .practice(let i): change(&manifest.blocks[i])
    case .anchor(let i): change(&manifest.anchors[i])
    case .guardTrial: break
    }
  }

  public static func tries(for kind: BlockKind) -> Int {
    kind == .practice ? practiceTries : anchorTries
  }

  /// Tries used so far: recorded or skipped. Unusable tries are re-asked and do not count.
  public static func triesDone(_ block: Block) -> Int {
    block.attempts.filter { $0.status != .retryUnusable }.count
  }

  public static func isFull(_ block: Block) -> Bool {
    triesDone(block) >= tries(for: block.kind)
  }

  /// Nothing has been recorded or skipped yet for the current block, so "Hear it" is allowed.
  public var canHearModel: Bool {
    guard let step = currentStep, let block = block(step) else { return false }
    return block.status != .refused && block.attempts.isEmpty
  }

  // MARK: Recording

  /// The ID (and file stem) for the next recording at the current step.
  public var nextTakeID: String? {
    guard let step = currentStep else { return nil }
    switch step {
    case .guardTrial(let i): return manifest.guards[i].file == nil ? manifest.guards[i].guardID : nil
    case .practice, .anchor:
      guard let block = block(step), !Self.isFull(block), block.status != .refused else { return nil }
      return "\(manifest.idPrefix)\(block.blockID)-a\(block.attempts.count + 1)"
    }
  }

  /// Files the take saved at `nextTakeID`. Unusable block takes are kept and re-asked. Guards have one take per slot.
  @discardableResult
  public mutating func addTake(durationS: Double, usable: Bool) -> AttemptStatus {
    guard let step = currentStep, let id = nextTakeID else { return .skipped }
    let status: AttemptStatus = usable ? .recorded : .retryUnusable
    let file = "audio/\(id).wav"
    switch step {
    case .guardTrial(let i):
      manifest.guards[i].file = file
      manifest.guards[i].status = status
    case .practice, .anchor:
      updateBlock(step) { block in
        guard !Self.isFull(block), block.status != .refused else { return }
        block.attempts.append(Attempt(
          attemptID: id, n: block.attempts.count + 1, file: file,
          durationS: (durationS * 1000).rounded() / 1000, status: status))
        if block.attempts.filter({ $0.status == .recorded }).count == Self.tries(for: block.kind) {
          block.status = .complete
        }
      }
    }
    return status
  }

  /// The adult skips this try. Practice and anchor tries are logged as `skipped`; a guard
  /// can be skipped only before capture. The legacy return value is always nil.
  @discardableResult
  public mutating func skip() -> String? {
    guard let step = currentStep else { return nil }
    switch step {
    case .guardTrial(let i):
      guard manifest.guards[i].file == nil else { return nil }
      manifest.guards[i].file = nil
      manifest.guards[i].status = .skipped
      self.step += 1
      if self.step >= steps.count { phase = .finished }
      return nil
    case .practice, .anchor:
      let prefix = manifest.idPrefix
      updateBlock(step) { block in
        guard !Self.isFull(block), block.status != .refused else { return }
        block.attempts.append(Attempt(
          attemptID: "\(prefix)\(block.blockID)-a\(block.attempts.count + 1)",
          n: block.attempts.count + 1, file: nil, durationS: nil, status: .skipped))
      }
      return nil
    }
  }

  /// Moves on once a block has all its tries, or a guard has a saved recording, or continuation after a word refusal was confirmed.
  public mutating func advance() {
    guard let step = currentStep else { return }
    if let block = block(step) {
      guard Self.isFull(block) || block.status == .refused else { return }
    } else if case .guardTrial(let i) = step, manifest.guards[i].file == nil { return }
    self.step += 1
    if self.step >= steps.count { phase = .finished }
  }

  /// The child does not want to do this word. Tries already made are kept.
  public mutating func refuseBlock() {
    guard let step = currentStep, let block = block(step), !Self.isFull(block) else { return }
    updateBlock(step) { $0.status = .refused }
  }

  /// The adult ends the session. Everything not yet reached keeps its starting state.
  public mutating func endEarly() {
    phase = .finished
  }

  /// The child said no at the assent screen. Nothing is recorded; the refusal is exported.
  public mutating func recordAssentRefused() {
    manifest.consent.childAssent = false
    for i in manifest.blocks.indices {
      manifest.blocks[i].status = .refused
      manifest.blocks[i].attempts = []
    }
    manifest.guards = []
    manifest.anchors = []
    step = 0
    phase = .finished
  }

  // MARK: Summary

  public struct Tally: Equatable, Sendable {
    public var completeBlocks = 0
    public var refusedBlocks = 0
    public var recorded = 0
    public var skipped = 0
    public var reasked = 0
    public var guardsRecorded = 0
  }

  public var tally: Tally {
    var t = Tally()
    for block in manifest.blocks + manifest.anchors {
      if block.kind == .practice, block.status == .complete { t.completeBlocks += 1 }
      if block.status == .refused { t.refusedBlocks += 1 }
      for a in block.attempts {
        switch a.status {
        case .recorded: t.recorded += 1
        case .skipped: t.skipped += 1
        case .retryUnusable: t.reasked += 1
        }
      }
    }
    t.guardsRecorded = manifest.guards.filter { $0.file != nil }.count
    return t
  }

  /// Every audio file this visit refers to.
  public var audioFiles: [String] {
    (manifest.blocks + manifest.anchors).flatMap { $0.attempts.compactMap(\.file) }
      + manifest.guards.compactMap(\.file)
  }
}
