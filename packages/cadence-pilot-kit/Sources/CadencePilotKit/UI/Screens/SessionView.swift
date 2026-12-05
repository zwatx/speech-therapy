import SwiftUI

/// The words and the checks. Child-facing while a word is up: big word, one button, neutral
/// words after each try. Adult controls sit behind the "Adult" menu.
struct SessionView: View {
  let flow: PilotFlow
  @State private var confirmEnd = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text(progress)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(Theme.muted)
          .accessibilityIdentifier("session.progress")
        Spacer()
        adultMenu
      }
      .frame(minHeight: 44)
      .padding(.leading, Theme.gutter)
      .padding(.trailing, Theme.gutter - 8)
      .padding(.top, 4)

      GeometryReader { geo in
        ScrollView {
          content
            .frame(maxWidth: Theme.readableWidth)
            .frame(maxWidth: .infinity, minHeight: geo.size.height)
            .padding(.horizontal, Theme.gutter)
        }
        .scrollBounceBehavior(.basedOnSize)
      }

      actions
        .frame(maxWidth: Theme.readableWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }
    .foregroundStyle(Theme.ink)
    .background(Theme.paper.ignoresSafeArea())
    .confirmationDialog("End the visit now?", isPresented: $confirmEnd, titleVisibility: .visible) {
      Button("End the visit", role: .destructive) { flow.endEarly() }
      Button("Keep going", role: .cancel) {}
    } message: {
      Text("Everything recorded so far is kept. Words not reached are marked incomplete.")
    }
  }

  // MARK: Parts

  private var progress: String {
    guard let record = flow.record, let step = flow.currentStep else { return "" }
    switch step {
    case .practice(let i): return "Word \(i + 1) of \(record.manifest.blocks.count)"
    case .guardTrial(let i): return "Check \(i + 1) of \(record.manifest.guards.count)"
    case .anchor(let i): return "Bonus word \(i + 1) of \(record.manifest.anchors.count)"
    }
  }

  private var adultMenu: some View {
    Menu {
      if flow.currentGuard != nil && !flow.stepReady {
        Button("Skip this check", systemImage: "forward") { flow.skipTry() }
      } else if !flow.stepReady && flow.currentBlock?.status != .refused {
        Button("Skip this try", systemImage: "forward") { flow.skipTry() }
      }
      if flow.currentBlock != nil && flow.currentBlock?.status != .refused && !flow.stepReady {
        Button("Child doesn't want this word", systemImage: "hand.raised") { flow.refuseBlock() }
      }
      Divider()
      Button("Save and finish later", systemImage: "pause") { flow.saveForLater() }
      Button("End the visit…", systemImage: "stop", role: .destructive) { confirmEnd = true }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "ellipsis.circle")
        Text("Adult")
      }
      .font(.subheadline.weight(.medium))
      .foregroundStyle(Theme.muted)
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Rectangle())
    }
    .disabled(flow.audioBusy)
    .accessibilityLabel("Adult options")
    .accessibilityIdentifier("session.adult")
  }

  @ViewBuilder private var content: some View {
    if flow.currentBlock?.status == .refused {
      Text("Ask the child if they want to continue with the visit.").font(.serif(.title2))
    } else if let block = flow.currentBlock {
      VStack(spacing: 28) {
        Spacer(minLength: 12)
        if block.kind == .practice { TryMarks(block: block) }
        TargetWordView(word: block.pilotWord)
          .accessibilityIdentifier("session.word")
        Button {
          Task { await flow.hearIt() }
        } label: {
          Label("Hear it", systemImage: "speaker.wave.2")
        }
        .buttonStyle(.pill)
        .opacity(flow.record?.canHearModel == true ? 1 : 0)
        .disabled(flow.audioBusy || flow.record?.canHearModel != true)
        .accessibilityHidden(flow.record?.canHearModel != true)
        .accessibilityHint("Says the word once. Only before the first try.")
        .accessibilityIdentifier("session.hear")
        Spacer(minLength: 12)
        feedback
      }
    } else if let check = flow.currentGuard {
      VStack(alignment: .leading, spacing: 20) {
        Spacer(minLength: 12)
        Text(guardTitle(check.type)).font(.serif(.title)).accessibilityAddTraits(.isHeader)
        if check.type == .wrongWord {
          TargetWordView(
            word: PilotWord(word: check.promptedWord, pronunciation: check.pronunciation, targetIndex: check.targetIndex, targetPhone: check.targetPhone, position: ""),
            highlight: false)
            .padding(.vertical, 8)
        }
        Text(guardScript(check))
          .font(.body)
          .lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 12)
        feedback.frame(maxWidth: .infinity)
      }
    }
  }

  private var feedback: some View {
    VStack(spacing: 8) {
      Text(flow.message)
        .font(.serif(.title2))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("session.message")
      if let hint = flow.adultHint {
        Text(hint)
          .font(.footnote)
          .foregroundStyle(Theme.muted)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("session.hint")
      }
    }
    .frame(minHeight: 72)
  }

  @ViewBuilder private var actions: some View {
    if flow.currentBlock?.status == .refused {
      Button("The child wants to continue") { flow.next() }.buttonStyle(.primary)
      Button("End the visit") { flow.endEarly() }.buttonStyle(.quiet)
    } else if flow.stepReady {
      Button(nextLabel) { flow.next() }
        .buttonStyle(.primary)
        .accessibilityIdentifier("session.next")
    } else {
      VStack(spacing: 10) {
        RecordButton(
          isRecording: flow.recorder.isRecording, level: flow.recorder.level,
          label: flow.currentGuard == nil ? "Record the word" : "Record the check"
        ) {
          if flow.recorder.isRecording { flow.recorder.stop() } else { Task { await flow.recordTake() } }
        }
        .disabled(flow.audioBusy && !flow.recorder.isRecording)
        .accessibilityIdentifier("session.record")
        Text(flow.recorder.isRecording ? "Tap to cancel" : "Tap to talk")
          .font(.footnote.weight(.medium))
          .foregroundStyle(Theme.muted)
          .accessibilityHidden(true)
      }
    }
  }

  private var nextLabel: String {
    if flow.isLastStep { return "Finish" }
    return flow.currentGuard == nil ? "Next word" : "Next"
  }

  private func guardTitle(_ type: GuardType) -> String {
    switch type {
    case .wrongWord: "Different word"
    case .quietRoom: "Quiet room"
    case .clap: "One clap"
    }
  }

  private func guardScript(_ check: GuardTrial) -> String {
    switch check.type {
    case .wrongWord:
      "Point to the word and say: \u{201C}This time, say \(check.spokenWord ?? "moon") instead.\u{201D} Then tap the button."
    case .quietRoom:
      "Ask everyone to stay still and quiet. Tap the button; it records two seconds of the room."
    case .clap:
      "Tap the button, then clap once near the phone."
    }
  }
}

struct FinishView: View {
  @Bindable var flow: PilotFlow
  @State private var confirmDelete = false

  var body: some View {
    Screen {
      Spacer()
      if !flow.exportHandedOff { CloseButton(label: "Finish later") { flow.saveForLater() } }
    } content: {
      Title(text: title)
      Text(subtitle).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
      if let record = flow.record {
        summary(record)
        if record.manifest.consent.childAssent { notes }
      }
    } actions: {
      if flow.exportHandedOff {
        Text("Exported. Delete the visit from the phone once the file has reached the study.")
          .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("finish.exported")
        Button("Delete this visit from the phone") { confirmDelete = true }
          .buttonStyle(.primary)
          .accessibilityIdentifier("finish.delete")
        Button("Keep it for now") { flow.doneAfterExport() }
          .buttonStyle(.quiet)
      } else {
        Button {
          Task { await flow.export() }
        } label: {
          if flow.isExporting { ProgressView().tint(Theme.paper) } else { Text("Export") }
        }
        .buttonStyle(.primary)
        .disabled(flow.isExporting)
        .accessibilityIdentifier("finish.export")
      }
    }
    .confirmationDialog("Delete this visit from the phone?", isPresented: $confirmDelete, titleVisibility: .visible) {
      Button("Delete", role: .destructive) { flow.deleteAfterExport() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Its recordings and the export are removed. The copy you shared is not affected.")
    }
  }

  private var title: String {
    switch flow.ending {
    case .finished: "All done"
    case .endedEarly: "Visit ended early"
    case .childSaidNo: "The child said no"
    }
  }

  private var subtitle: String {
    switch flow.ending {
    case .childSaidNo: "Nothing was recorded. Export the visit so the study can count the refusal."
    default: "Thank the child. Then export the recordings for the study."
    }
  }

  private func summary(_ record: VisitRecord) -> some View {
    let t = record.tally
    var rows: [(String, String)] = [
      ("Words finished", "\(t.completeBlocks) of \(record.manifest.blocks.count)")
    ]
    if t.refusedBlocks > 0 { rows.append(("Words not wanted", "\(t.refusedBlocks)")) }
    if record.manifest.consent.childAssent {
      rows += [
        ("Tries recorded", "\(t.recorded)"),
        ("Tries skipped", "\(t.skipped)"),
        ("Tries asked again", "\(t.reasked)"),
        ("Checks recorded", "\(t.guardsRecorded) of \(record.manifest.guards.count)"),
      ]
    }
    return VStack(spacing: 0) {
      ForEach(rows, id: \.0) { label, value in
        Hairline()
        HStack {
          Text(label)
          Spacer()
          Text(value).monospacedDigit().foregroundStyle(Theme.muted)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
      }
      Hairline()
    }
  }

  private var notes: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Notes").font(.headline)
      TextField(
        "Optional, for example \u{201C}fire alarm during word 3\u{201D}",
        text: Binding(get: { flow.record?.manifest.notes ?? "" }, set: { flow.record?.manifest.notes = $0 }),
        axis: .vertical
      )
      .lineLimit(3...6)
      .padding(12)
      .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.ink.opacity(0.2)))
      .disabled(flow.exportHandedOff)
      .accessibilityIdentifier("finish.notes")
      Text("No names or anything else that identifies the child.")
        .font(.footnote).foregroundStyle(Theme.muted)
    }
    .padding(.top, 8)
  }
}
