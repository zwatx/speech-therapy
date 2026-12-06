import SwiftUI

/// First run, one question per page: welcome, name, age, then the sound check.
struct OnboardingView: View {
  enum Step: Int, CaseIterable {
    case welcome, name, age, ready
  }

  @Environment(AppModel.self) private var app
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var step: Step = .welcome
  @State private var forward = true
  @State private var name = ""
  @State private var age = 8
  @State private var showingNote = false
  @AppStorage(Preferences.holdToTalkKey) private var holdToTalk = true
  @FocusState private var nameFocused: Bool
  @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 52
  @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 28

  private var displayName: String? {
    Profile(name: name, age: age).displayName
  }

  var body: some View {
    ZStack {
      AmbientBackground(intensity: step == .welcome ? 1.4 : 1)
      VStack(spacing: 0) {
        header
        Group {
          switch step {
          case .welcome: welcome
          case .name: namePage
          case .age: agePage
          case .ready: readyPage
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(step)
        .transition(pageTransition)
        actions
      }
      .page()
    }
    .sheet(isPresented: $showingNote) { ParentNoteSheet() }
    .sensoryFeedback(.selection, trigger: age)
  }

  // MARK: Header

  private var header: some View {
    HStack {
      if step != .welcome {
        Button {
          go(to: Step(rawValue: step.rawValue - 1) ?? .welcome)
        } label: {
          Image(systemName: "chevron.left")
        }
        .buttonStyle(.glassIcon)
        .accessibilityLabel("Back")
        Spacer()
        PageDots(count: 3, current: step.rawValue - 1)
        Spacer()
        Color.clear.frame(width: 44, height: 44)
      } else {
        Spacer()
        Button {
          showingNote = true
        } label: {
          Image(systemName: "info")
        }
        .buttonStyle(.glassIcon)
        .accessibilityLabel("For grown-ups")
      }
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 56)
  }

  // MARK: Pages

  // Each page scrolls when it is taller than the screen, as at the largest text sizes.
  private var welcome: some View {
    FitOrScroll {
      Spacer(minLength: 16)
      HeroWave()
        .frame(height: 150)
        .padding(.horizontal, Theme.gutter + 24)
        .padding(.bottom, 28)
      VStack(spacing: 10) {
        Text("Cadence")
          .font(.system(size: titleSize, weight: .medium, design: .serif))
          .accessibilityAddTraits(.isHeader)
        Text("Speech practice that listens.")
          .font(.title3.weight(.medium))
          .foregroundStyle(Theme.muted)
      }
      .multilineTextAlignment(.center)
      .padding(.horizontal, Theme.gutter)
      Spacer(minLength: 16)
    }
  }

  private var namePage: some View {
    FitOrScroll {
      Spacer(minLength: 16)
      VStack(spacing: 28) {
        HeroSymbol(systemName: "person.crop.circle.badge.plus", size: 104)
        Text("Who’s practicing?")
          .font(.serif(.largeTitle))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        TextField("First name", text: $name)
          .font(.system(size: nameSize, weight: .medium, design: .serif))
          .multilineTextAlignment(.center)
          .textContentType(.givenName)
          .textInputAutocapitalization(.words)
          .autocorrectionDisabled()
          .submitLabel(.next)
          .focused($nameFocused)
          .onSubmit { go(to: .age) }
          .padding(.horizontal, 24)
          .padding(.vertical, 8)
          .frame(minHeight: 68)
          .background(Capsule().fill(Theme.wash))
          .padding(.horizontal, 12)
          .accessibilityIdentifier("setup.name")
        Text("Optional. It’s only used on this iPhone.")
          .font(.footnote)
          .foregroundStyle(Theme.muted)
          .multilineTextAlignment(.center)
      }
      .padding(.horizontal, Theme.gutter)
      Spacer(minLength: 16)
      Spacer(minLength: 16)
    }
    .onAppear { nameFocused = true }
  }

  private var agePage: some View {
    FitOrScroll {
      Spacer(minLength: 16)
      VStack(spacing: 28) {
        Text(displayName.map { "How old is \($0)?" } ?? "How old are they?")
          .font(.serif(.largeTitle))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, Theme.gutter)
        AgeDial(age: $age)
        Text("Practice words are picked for this age.")
          .font(.footnote)
          .foregroundStyle(Theme.muted)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Theme.gutter)
      }
      Spacer(minLength: 16)
      Spacer(minLength: 16)
    }
  }

  /// The sound check's only intro when it starts from setup: what it is, who holds the
  /// phone, and how to record.
  private var readyPage: some View {
    FitOrScroll {
      Spacer(minLength: 12)
      VStack(spacing: 24) {
        CheckSoundsCloud(bubbleSize: 46, spacing: 10, maxWidth: 46 * 6 + 10 * 5)
        VStack(spacing: 8) {
          Text("Quick sound check")
            .font(.serif(.largeTitle))
            .accessibilityAddTraits(.isHeader)
          Text("12 words · about 2 minutes")
            .font(.headline)
            .foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.center)
        VStack(spacing: 16) {
          Text("Hand the phone to \(displayName ?? "your child")")
            .font(.title3.weight(.medium))
            .multilineTextAlignment(.center)
          TalkSteps(holdToTalk: holdToTalk)
        }
      }
      .padding(.horizontal, Theme.gutter)
      Spacer(minLength: 12)
    }
  }

  // MARK: Actions

  @ViewBuilder
  private var actions: some View {
    VStack(spacing: 6) {
      switch step {
      case .welcome:
        Button("Get started") { go(to: .name) }
          .buttonStyle(.primary)
          .accessibilityIdentifier("setup.getStarted")
      case .name:
        Button(displayName == nil ? "Skip" : "Continue") { go(to: .age) }
          .buttonStyle(.primary)
          .accessibilityIdentifier("setup.next")
      case .age:
        Button("Continue") { go(to: .ready) }
          .buttonStyle(.primary)
          .accessibilityIdentifier("setup.next")
      case .ready:
        Button("Start sound check") { save(thenCheck: true) }
          .buttonStyle(.primary)
          .accessibilityIdentifier("setup.start")
        Button("Choose a sound instead") { save(thenCheck: false) }
          .buttonStyle(.quiet)
          .accessibilityIdentifier("setup.skip")
      }
    }
    .padding(.horizontal, Theme.gutter)
    .padding(.bottom, 12)
  }

  private var pageTransition: AnyTransition {
    if reduceMotion { return .opacity }
    let insertion: Edge = forward ? .trailing : .leading
    let removal: Edge = forward ? .leading : .trailing
    return .asymmetric(
      insertion: .move(edge: insertion).combined(with: .opacity),
      removal: .move(edge: removal).combined(with: .opacity))
  }

  private func go(to next: Step) {
    forward = next.rawValue > step.rawValue
    if next != .name { nameFocused = false }
    withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.12)) {
      step = next
    }
  }

  private func save(thenCheck: Bool) {
    app.store.saveProfile(Profile(name: name, age: age))
    app.tab = thenCheck ? .today : .sounds
    if thenCheck {
      app.cover = .soundCheck(skipIntro: true)
    }
  }
}

/// Small dots for the onboarding questions.
struct PageDots: View {
  let count: Int
  let current: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<count, id: \.self) { index in
        Capsule()
          .fill(index == current ? Theme.ink : Theme.hairline)
          .frame(width: index == current ? 22 : 8, height: 8)
      }
    }
    .animation(reduceMotion ? nil : .spring(duration: 0.3), value: current)
    .padding(.vertical, 10)
    .accessibilityElement()
    .accessibilityLabel("Step \(current + 1) of \(count)")
  }
}

/// Ages 6 to 12 on a snapping dial. Scroll or tap a number.
struct AgeDial: View {
  @Binding var age: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The number centered in the dial; set after layout so the dial opens on the current age.
  @State private var centered: Int?
  private let item: CGFloat = 88

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Circle()
          .fill(Theme.accent)
          .frame(width: 108, height: 108)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 0) {
            ForEach(Array(Profile.ages), id: \.self) { value in
              Button {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.35)) { centered = value }
              } label: {
                Text("\(value)")
                  .font(.system(size: value == age ? 60 : 34, weight: .medium, design: .serif))
                  .foregroundStyle(value == age ? Theme.onAccent : Theme.faint)
                  .monospacedDigit()
                  .frame(width: item, height: 130)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("\(value) years old")
              .accessibilityAddTraits(value == age ? .isSelected : [])
              .accessibilityIdentifier("age.\(value)")
              .id(value)
            }
          }
          .scrollTargetLayout()
        }
        .contentMargins(.horizontal, max(0, (proxy.size.width - item) / 2), for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $centered, anchor: .center)
        .animation(reduceMotion ? nil : .spring(duration: 0.25), value: age)
        .onAppear { centered = age }
        .onChange(of: centered) { _, value in if let value { age = value } }
      }
    }
    .frame(height: 140)
  }
}

/// The welcome graphic: a voice wave in the brand colors.
struct HeroWave: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
      let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
      Canvas { canvas, size in
        let bar: CGFloat = 7
        let gap: CGFloat = 5
        let count = Int((size.width + gap) / (bar + gap))
        let x0 = (size.width - (CGFloat(count) * (bar + gap) - gap)) / 2
        for i in 0..<count {
          let p = Double(i) / Double(max(count - 1, 1))
          let envelope = pow(sin(p * .pi), 1.4)
          let wave =
            0.55 * abs(sin(p * 9 + t * 2.4)) + 0.3 * abs(sin(p * 23 - t * 3.1))
            + 0.15 * abs(sin(p * 41 + t * 1.7))
          let half = max(bar / 2, CGFloat(envelope * wave) * size.height / 2)
          let rect = CGRect(x: x0 + CGFloat(i) * (bar + gap), y: size.height / 2 - half, width: bar, height: half * 2)
          let color = p < 0.5 ? Theme.accent : Theme.accent
          canvas.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .color(color.opacity(0.5 + envelope * 0.5)))
        }
      }
    }
    .accessibilityHidden(true)
  }
}

/// The twelve sounds in the check, floating in a loose cloud.
struct CheckSoundsCloud: View {
  var bubbleSize: CGFloat = 58
  var spacing: CGFloat = 12
  var maxWidth: CGFloat = 330
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = false

  var body: some View {
    let sounds = Sounds.checkWords.compactMap { Sounds.sound(id: $0.soundID) }
    FlowLayout(spacing: spacing, lineSpacing: spacing) {
      ForEach(Array(sounds.enumerated()), id: \.element.id) { index, sound in
        SoundBubble(sound: sound, size: bubbleSize)
          .scaleEffect(shown ? 1 : 0.4)
          .opacity(shown ? 1 : 0)
          .animation(
            reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.4).delay(Double(index) * 0.04),
            value: shown)
      }
    }
    .frame(maxWidth: maxWidth)
    .accessibilityHidden(true)
    .onAppear { shown = true }
  }
}

/// The grown-up note, kept off the main screens.
struct ParentNoteSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          Label("Practice, not a diagnosis", systemImage: "heart.text.square")
          Label("Still learning to listen, so it can be wrong", systemImage: "ear")
          Label("Practice history stays on this iPhone", systemImage: "lock.iphone")
          Label(
            "Recordings are sent to the feedback service you set up on your home network",
            systemImage: "wifi")
        }
        Section {
          Text(
            "If you’re worried about your child’s speech, talk with a speech-language pathologist."
          )
          .foregroundStyle(Theme.muted)
        }
      }
      .navigationTitle("For grown-ups")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", systemImage: "checkmark") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }
}

#Preview {
  OnboardingView().environment(AppModel(store: .inMemory()))
}
