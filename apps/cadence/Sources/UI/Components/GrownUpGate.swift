import SwiftUI

/// Whether a grown-up has passed the press-and-hold gate. Settings stays open until the app
/// goes to the background; erasing and leaving for iOS Settings ask every time.
struct GrownUpLock: Equatable {
  /// Debug UI tests only (`-cadence-skip-gate`): never ask.
  var bypassed = false
  private(set) var settingsUnlocked = false

  var settingsOpen: Bool { bypassed || settingsUnlocked }

  mutating func unlockSettings() { settingsUnlocked = true }

  /// Locks again once the app is in the background. A brief interruption (Control Center, a
  /// call banner) only makes it inactive and leaves Settings open.
  mutating func scenePhaseChanged(to phase: ScenePhase) {
    if phase == .background { settingsUnlocked = false }
  }
}

/// "For grown-ups": hold the button for two seconds while a ring fills. VoiceOver gets an
/// action and a confirm step instead of the timed hold.
struct GrownUpGate: View {
  static let holdDuration: TimeInterval = 2

  var message = "Press and hold to continue."
  let pass: () -> Void
  /// Shown as a close button when the gate is a sheet.
  var cancel: (() -> Void)?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var progress: Double = 0
  @State private var holding = false
  @State private var passed = false
  @State private var confirming = false
  /// Steps the ring with Reduce Motion instead of sweeping it.
  @State private var stepper: Task<Void, Never>?
  @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 104

  var body: some View {
    VStack(spacing: 0) {
      if let cancel {
        HStack {
          Button(action: cancel) { Image(systemName: "xmark") }
            .buttonStyle(.glassIcon)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("gate.cancel")
          Spacer()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
      }
      FitOrScroll {
        Spacer(minLength: 24)
        VStack(spacing: 10) {
          Text("For grown-ups")
            .font(.serif(.largeTitle))
            .accessibilityAddTraits(.isHeader)
          Text(message)
            .font(.body)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Theme.gutter)
        Spacer(minLength: 28)
        holdButton
        Text(holding ? "Keep holding…" : "Hold for 2 seconds")
          .font(.subheadline.weight(.medium))
          .foregroundStyle(Theme.muted)
          .padding(.top, 14)
          .accessibilityHidden(true)
        Spacer(minLength: 24)
      }
    }
    .foregroundStyle(Theme.ink)
    .page()
    .sensoryFeedback(.success, trigger: passed)
    .onDisappear { stepper?.cancel() }
    .alert("Continue as a grown-up?", isPresented: $confirming) {
      Button("Continue", action: complete)
      Button("Cancel", role: .cancel) {}
    }
  }

  private var holdButton: some View {
    ZStack {
      Circle().stroke(Theme.hairline, lineWidth: 6)
      Circle()
        .trim(from: 0, to: progress)
        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
        .rotationEffect(.degrees(-90))
      Image(systemName: passed ? "lock.open.fill" : "lock.fill")
        .font(.system(size: size * 0.3, weight: .semibold))
        .foregroundStyle(Theme.accent)
        .frame(width: size - 22, height: size - 22)
        .background(Circle().fill(Theme.accentWash))
    }
    .frame(width: size, height: size)
    .contentShape(Circle())
    .onLongPressGesture(
      minimumDuration: Self.holdDuration, maximumDistance: 40, perform: complete,
      onPressingChanged: pressingChanged)
    .accessibilityElement()
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("Continue")
    .accessibilityHint("For grown-ups. Asks you to confirm.")
    .accessibilityAction { confirming = true }
    .accessibilityIdentifier("gate.hold")
  }

  private func pressingChanged(_ pressing: Bool) {
    guard !passed else { return }
    holding = pressing
    stepper?.cancel()
    if pressing {
      if reduceMotion {
        // Four still steps rather than a sweeping ring.
        stepper = Task {
          for step in 1...4 {
            try? await Task.sleep(for: .seconds(Self.holdDuration / 4))
            guard !Task.isCancelled else { return }
            progress = Double(step) / 4
          }
        }
      } else {
        withAnimation(.linear(duration: Self.holdDuration)) { progress = 1 }
      }
    } else {
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { progress = 0 }
    }
  }

  private func complete() {
    guard !passed else { return }
    stepper?.cancel()
    holding = false
    progress = 1
    passed = true
    pass()
  }
}

extension View {
  /// Shows the grown-up gate as a sheet, then runs `action` once it is passed and the sheet
  /// has gone. Debug UI tests skip the gate (`-cadence-skip-gate`).
  func grownUpGate(
    isPresented: Binding<Bool>, message: String, perform action: @escaping () -> Void
  ) -> some View {
    modifier(GrownUpGateSheet(isPresented: isPresented, message: message, action: action))
  }
}

private struct GrownUpGateSheet: ViewModifier {
  @Environment(AppModel.self) private var app
  @Binding var isPresented: Bool
  let message: String
  let action: () -> Void
  @State private var passed = false

  func body(content: Content) -> some View {
    content
      .sheet(
        isPresented: Binding(
          get: { isPresented && !app.grownUp.bypassed }, set: { isPresented = $0 }),
        onDismiss: {
          // Act only after the sheet has gone, so a dialog or iOS Settings can follow.
          guard passed else { return }
          passed = false
          action()
        }
      ) {
        GrownUpGate(
          message: message,
          pass: {
            passed = true
            isPresented = false
          },
          cancel: { isPresented = false }
        )
        .presentationDetents([.large])
        .presentationBackground(Theme.paper)
      }
      .onChange(of: isPresented) { _, shown in
        guard shown, app.grownUp.bypassed else { return }
        isPresented = false
        action()
      }
  }
}

/// Cadence's page in the iOS Settings app (microphone and camera switches).
@MainActor
enum SystemSettings {
  static func open() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
  }
}
