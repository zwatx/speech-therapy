import Foundation

/// Visible lip and jaw targets per sound, for the "Your lips and jaw" layer.
///
/// Directions follow standard phonetic descriptions (bilabial closure for P/B/M, labiodental
/// F/V, dental TH, rounded postalveolars, spread S/Z, rounded W). The numbers are starting
/// bands on the child-normalized 0–1 scale, not validated thresholds: they say which way a
/// feature should move, never how correct a sound was. Sounds made inside the mouth (K, G,
/// T, D, N, L, Y, H, NG) have no target here because the lips can't show them.
nonisolated struct MouthTarget: Sendable {
  enum Statistic: Sendable {
    /// The feature should reach the band at some point in the window (a gesture).
    case peak
    /// The feature should stay in the band through the window (a posture).
    case typical
  }

  struct Rule: Sendable {
    let feature: MouthFeature
    let statistic: Statistic
    let band: ClosedRange<Double>
    /// What to say when the value is below / above the band.
    let below: String?
    let above: String?
  }

  let soundIDs: Set<String>
  /// What the child should see, in the live mirror.
  let look: String
  let rules: [Rule]
  /// Shown with the result so nobody reads the lips as the whole story.
  let caveat: String?
}

nonisolated enum MouthTargets {
  static func target(for soundID: String) -> MouthTarget? {
    all.first { $0.soundIDs.contains(soundID) }
  }

  static let all: [MouthTarget] = [
    MouthTarget(
      soundIDs: ["p", "b", "m"], look: "Lips together",
      rules: [
        .init(
          feature: .lipClosure, statistic: .peak, band: 0.45...1,
          below: "Press your lips all the way together.", above: nil)
      ], caveat: nil),
    MouthTarget(
      soundIDs: ["f", "v"], look: "Top teeth on your bottom lip",
      rules: [
        .init(
          feature: .lowerLipTuck, statistic: .peak, band: 0.35...1,
          below: "Tuck your bottom lip up under your top teeth.", above: nil),
        .init(
          feature: .tongueOut, statistic: .peak, band: 0...0.35, below: nil,
          above: "Keep your tongue inside for this one."),
      ], caveat: nil),
    MouthTarget(
      soundIDs: ["th", "voiced-th"], look: "Tongue peeks out",
      rules: [
        .init(
          feature: .tongueOut, statistic: .peak, band: 0.12...1,
          below: "Let your tongue tip peek out a little.", above: nil),
        .init(
          feature: .lowerLipTuck, statistic: .peak, band: 0...0.55, below: nil,
          above: "Keep your bottom lip away from your teeth."),
      ],
      caveat: "Some people make TH with the tongue just behind the teeth. If so, we can’t see it."
    ),
    MouthTarget(
      soundIDs: ["sh", "ch", "j", "zh"], look: "Lips round and forward",
      rules: [
        .init(
          feature: .rounding, statistic: .peak, band: 0.3...1,
          below: "Round your lips and push them forward.", above: nil)
      ], caveat: nil),
    MouthTarget(
      soundIDs: ["s", "z"], look: "Small smile, teeth close",
      rules: [
        .init(
          feature: .jawOpen, statistic: .typical, band: 0...0.45, below: nil,
          above: "Bring your teeth closer together."),
        .init(
          feature: .tongueOut, statistic: .peak, band: 0...0.25, below: nil,
          above: "Keep your tongue behind your teeth."),
        .init(
          feature: .rounding, statistic: .typical, band: 0...0.45, below: nil,
          above: "Relax your lips into a small smile."),
      ], caveat: nil),
    MouthTarget(
      soundIDs: ["w"], look: "Lips in a small circle",
      rules: [
        .init(
          feature: .rounding, statistic: .peak, band: 0.4...1,
          below: "Round your lips more, like a small circle.", above: nil)
      ], caveat: nil),
    MouthTarget(
      soundIDs: ["r"], look: "Lips just a little round",
      rules: [
        .init(
          // No "too round" hint: rounding can't tell R from W.
          feature: .rounding, statistic: .peak, band: 0.1...1,
          below: "Round your lips just a little.", above: nil)
      ],
      caveat: "Lips look the same for R and W, so this can’t tell them apart. Listen to your sound too."
    ),
  ]
}
