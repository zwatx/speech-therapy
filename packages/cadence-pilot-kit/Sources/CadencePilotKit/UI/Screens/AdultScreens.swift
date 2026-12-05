import SwiftUI

// Adult-facing screens before the session: start, setup, consent, assent and mic check.

struct StartView: View {
  let flow: PilotFlow
  @State private var pendingDelete: VisitRecord?

  var body: some View {
    Screen {
      Spacer()
      CloseButton { flow.close() }
    } content: {
      Title(text: "Research pilot")
      Text("Recordings of S and Z words for the speech-therapist study. An adult sets up each visit and holds the phone; the child only says the words.")
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
      if !flow.savedVisits.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Text("On this phone").font(.headline).padding(.bottom, 8)
          ForEach(flow.savedVisits, id: \.id) { visit in
            Hairline()
            VisitRow(visit: visit, open: { flow.resume(visit) }, delete: { pendingDelete = visit })
          }
          Hairline()
        }
        .padding(.top, 12)
      }
    } actions: {
      Button("Start a visit") { flow.beginNewVisit() }
        .buttonStyle(.primary)
        .accessibilityIdentifier("start.new")
    }
    .confirmationDialog(
      "Delete this visit and its recordings from the phone?",
      isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
      titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) {
        if let pendingDelete { flow.delete(pendingDelete) }
      }
    } message: {
      Text("This can't be undone. Export it first if the study still needs it.")
    }
  }
}

struct VisitRow: View {
  let visit: VisitRecord
  let open: () -> Void
  let delete: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Button(action: open) {
        VStack(alignment: .leading, spacing: 2) {
          Text("\(visit.manifest.participantCode) · Visit \(visit.manifest.visit)")
            .font(.body.weight(.semibold).monospacedDigit())
          Text(status).font(.subheadline).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint(visit.phase == .inSession ? "Resumes the visit" : "Opens export")
      Button(action: delete) {
        Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(Theme.muted)
      .accessibilityLabel("Delete \(visit.manifest.participantCode) visit \(visit.manifest.visit)")
    }
  }

  private var status: String {
    switch visit.phase {
    case .inSession:
      let done = visit.manifest.blocks.filter { $0.status != .incomplete || VisitRecord.isFull($0) }.count
      return "\(visit.manifest.sessionDate) · Unfinished, \(done) of \(visit.manifest.blocks.count) words"
    case .finished: return "\(visit.manifest.sessionDate) · Ready to export"
    case .exported: return "\(visit.manifest.sessionDate) · Exported, still on this phone"
    }
  }
}

struct SetupView: View {
  @Bindable var flow: PilotFlow
  @FocusState private var codeFocused: Bool

  var body: some View {
    Screen {
      Button { flow.screen = .start } label: {
        Image(systemName: "chevron.backward").font(.body.weight(.semibold)).frame(width: 44, height: 44)
      }
      .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Back")
      Spacer()
    } content: {
      Title(text: "New visit")
      VStack(alignment: .leading, spacing: 10) {
        Text("Participant code").font(.headline)
        HStack(spacing: 10) {
          TextField("P-7F3K", text: $flow.setup.participantCode)
            .font(.title2.monospaced())
            .focused($codeFocused)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit { codeFocused = false }
            #if os(iOS)
              .textInputAutocapitalization(.characters)
            #endif
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.2)))
            .accessibilityIdentifier("setup.code")
          Button("New code") {
            flow.setup.participantCode = ParticipantCode.generate()
            codeFocused = false
          }
          .buttonStyle(.pill)
          .accessibilityIdentifier("setup.generate")
        }
        Text(codeNote).font(.footnote).foregroundStyle(codeIsBad ? Theme.accent : Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      ChoiceRow(label: "Visit", options: [(1, "Visit 1"), (2, "Visit 2")], selection: $flow.setup.visit)
      ChoiceRow(
        label: "Group", options: [(Stratum.natural, "Natural"), (.enriched, "Enriched")],
        selection: $flow.setup.stratum,
        note: "Enriched is for children an SLP knows have trouble with S or Z.")
      ChoiceRow(label: "Age", options: (6...12).map { ($0, "\($0)") }, selection: $flow.setup.ageYears)
      ChoiceRow(
        label: "Run by", options: [(Administrator.slp, "SLP"), (.parent, "Parent")],
        selection: $flow.setup.administeredBy)
      Toggle(isOn: $flow.setup.includeAnchors) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Bonus words").font(.headline)
          Text("Four more words at the end, each said once.").font(.footnote).foregroundStyle(Theme.muted)
        }
      }
      .tint(Theme.accent)
      .frame(minHeight: 48)
      Text("No names or birthdays. Keep the list that matches codes to families on paper, not on this phone.")
        .font(.footnote).foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    } actions: {
      Button("Continue") { flow.confirmSetup() }
        .buttonStyle(.primary)
        .disabled(!normalizedValid || !(6...12).contains(flow.setup.ageYears))
        .accessibilityIdentifier("setup.continue")
    }
  }

  private var normalizedValid: Bool {
    ParticipantCode.isValid(ParticipantCode.normalize(flow.setup.participantCode))
  }

  private var codeIsBad: Bool { !flow.setup.participantCode.isEmpty && !normalizedValid }

  private var codeNote: String {
    codeIsBad
      ? "Codes are P- and four letters or numbers, without 0, 1, I, L or O."
      : "Type the code from the study list, or make a new one and write it down."
  }
}

struct ConsentView: View {
  let flow: PilotFlow

  var body: some View {
    Screen {
      Button { flow.screen = .setup } label: {
        Image(systemName: "chevron.backward").font(.body.weight(.semibold)).frame(width: 44, height: 44)
      }
      .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Back")
      Spacer()
    } content: {
      Title(text: flow.consent.parentTitle)
      if flow.consent.draft { DraftNotice(text: flow.consent.reviewNotice) }
      Text(flow.consent.parentBody)
        .font(.body)
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 4) {
        Text("Contact").font(.headline)
        Text(flow.consent.contact).foregroundStyle(Theme.muted)
      }
      Text("Consent version \(flow.consent.version)").font(.footnote).foregroundStyle(Theme.muted)
    } actions: {
      Button(flow.consent.parentAgree) { flow.parentAgreed() }
        .buttonStyle(.primary)
        .accessibilityHint("Records consent version \(flow.consent.version)")
        .accessibilityIdentifier("consent.agree")
      Button(flow.consent.parentDecline) { flow.parentDeclined() }
        .buttonStyle(.quiet)
        .accessibilityIdentifier("consent.decline")
    }
  }
}

struct AssentView: View {
  let flow: PilotFlow
  @State private var confirmNo = false

  var body: some View {
    Screen {
      Spacer()
    } content: {
      Title(text: flow.consent.childTitle)
      Text(flow.consent.childBody)
        .font(.serif(.title2, weight: .regular))
        .lineSpacing(6)
        .fixedSize(horizontal: false, vertical: true)
      Hairline()
      Text("Adult: read this aloud, then wait for the child's own answer. If they say no, seem unsure or pull away, that is a no.")
        .font(.subheadline).foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    } actions: {
      Button(flow.consent.childAgree) { flow.childAgreed() }
        .buttonStyle(.primary)
        .accessibilityIdentifier("assent.yes")
      Button(flow.consent.childDecline) { confirmNo = true }
        .buttonStyle(.secondary)
        .accessibilityIdentifier("assent.no")
    }
    .confirmationDialog("Record that the child said no?", isPresented: $confirmNo, titleVisibility: .visible) {
      Button("Record no and finish") { flow.childSaidNo() }
      Button("Go back", role: .cancel) {}
    } message: {
      Text("Nothing is recorded. The visit is kept as a refusal so the study can count it.")
    }
  }
}

struct MicCheckView: View {
  let flow: PilotFlow

  var body: some View {
    Screen {
      Spacer()
      CloseButton(label: "Save and close") { flow.saveForLater() }
    } content: {
      Title(text: "Microphone check")
      Text("Hold the phone about a forearm's length from the child's mouth, where it will stay. Tap Check, then ask the child to say \u{201C}ahh\u{201D} until the bar stops.")
        .fixedSize(horizontal: false, vertical: true)
      LevelBar(level: flow.recorder.isRecording ? flow.recorder.level : 0)
        .padding(.vertical, 12)
      if flow.micPermissionDenied {
        Text("Microphone access is off. Turn it on in Settings, then come back.")
          .foregroundStyle(Theme.accent)
      } else if let level = flow.micLevel {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Image(systemName: level == .ok ? "checkmark" : "exclamationmark.circle")
            .foregroundStyle(level == .ok ? Theme.ink : Theme.accent)
          Text(PilotFlow.micText(level)).font(.serif(.title3))
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mic.result")
      } else if flow.recorder.isRecording {
        Text("Listening…").font(.serif(.title3)).foregroundStyle(Theme.muted)
      }
    } actions: {
      if flow.micLevel == .ok {
        Button("Start the words") { flow.startSession() }
          .buttonStyle(.primary).accessibilityIdentifier("mic.start")
        Button("Check again") { Task { await flow.runMicCheck() } }
          .buttonStyle(.quiet).disabled(flow.audioBusy)
      } else {
        Button(flow.micLevel == nil ? "Check" : "Check again") { Task { await flow.runMicCheck() } }
          .buttonStyle(.primary)
          .disabled(flow.audioBusy)
          .accessibilityIdentifier("mic.check")
        if flow.micLevel != nil {
          Button("Continue anyway") { flow.startSession() }
            .buttonStyle(.quiet).accessibilityIdentifier("mic.continue")
        }
      }
    }
  }
}
