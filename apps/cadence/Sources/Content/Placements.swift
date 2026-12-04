import CoreGraphics

/// Where things go for each sound, for the "How it's made" side-view diagram. This is
/// reference material ("how this sound is usually made"), not feedback.
nonisolated struct Placement: Equatable, Sendable {
  enum Lips: Equatable, Sendable { case relaxed, closed, rounded, spread, onTeeth, open }
  enum Tip: Equatable, Sendable {
    case rest, ridge, nearRidge, betweenTeeth, behindRidge, down, floating
  }
  enum Body: Equatable, Sendable { case rest, backUp, middleUp, bunched }
  enum Air: Equatable, Sendable { case mouth, nose, burst }

  let lips: Lips
  let jaw: CGFloat  // 0 closed … 1 wide open
  let tip: Tip
  let body: Body
  let air: Air
  let voice: Bool

  static let rest = Placement(
    lips: .relaxed, jaw: 0.25, tip: .rest, body: .rest, air: .mouth, voice: false)

  static func forSound(_ id: String) -> Placement {
    switch id {
    case "p": .init(lips: .closed, jaw: 0.05, tip: .rest, body: .rest, air: .burst, voice: false)
    case "b": .init(lips: .closed, jaw: 0.05, tip: .rest, body: .rest, air: .burst, voice: true)
    case "m": .init(lips: .closed, jaw: 0.05, tip: .rest, body: .rest, air: .nose, voice: true)
    case "t": .init(lips: .relaxed, jaw: 0.2, tip: .ridge, body: .rest, air: .burst, voice: false)
    case "d": .init(lips: .relaxed, jaw: 0.2, tip: .ridge, body: .rest, air: .burst, voice: true)
    case "n": .init(lips: .relaxed, jaw: 0.2, tip: .ridge, body: .rest, air: .nose, voice: true)
    case "k": .init(lips: .relaxed, jaw: 0.3, tip: .down, body: .backUp, air: .burst, voice: false)
    case "g": .init(lips: .relaxed, jaw: 0.3, tip: .down, body: .backUp, air: .burst, voice: true)
    case "ng": .init(lips: .relaxed, jaw: 0.3, tip: .down, body: .backUp, air: .nose, voice: true)
    case "f": .init(lips: .onTeeth, jaw: 0.1, tip: .rest, body: .rest, air: .mouth, voice: false)
    case "v": .init(lips: .onTeeth, jaw: 0.1, tip: .rest, body: .rest, air: .mouth, voice: true)
    case "s":
      .init(lips: .spread, jaw: 0.05, tip: .nearRidge, body: .rest, air: .mouth, voice: false)
    case "z":
      .init(lips: .spread, jaw: 0.05, tip: .nearRidge, body: .rest, air: .mouth, voice: true)
    case "sh":
      .init(lips: .rounded, jaw: 0.1, tip: .behindRidge, body: .rest, air: .mouth, voice: false)
    case "zh":
      .init(lips: .rounded, jaw: 0.1, tip: .behindRidge, body: .rest, air: .mouth, voice: true)
    case "ch":
      .init(lips: .rounded, jaw: 0.1, tip: .behindRidge, body: .rest, air: .burst, voice: false)
    case "j":
      .init(lips: .rounded, jaw: 0.1, tip: .behindRidge, body: .rest, air: .burst, voice: true)
    case "l": .init(lips: .relaxed, jaw: 0.35, tip: .ridge, body: .rest, air: .mouth, voice: true)
    case "r":
      .init(lips: .rounded, jaw: 0.25, tip: .floating, body: .bunched, air: .mouth, voice: true)
    case "w": .init(lips: .rounded, jaw: 0.2, tip: .rest, body: .backUp, air: .mouth, voice: true)
    case "y":
      .init(lips: .spread, jaw: 0.2, tip: .down, body: .middleUp, air: .mouth, voice: true)
    case "h": .init(lips: .open, jaw: 0.6, tip: .rest, body: .rest, air: .mouth, voice: false)
    case "th":
      .init(lips: .relaxed, jaw: 0.3, tip: .betweenTeeth, body: .rest, air: .mouth, voice: false)
    case "voiced-th":
      .init(lips: .relaxed, jaw: 0.3, tip: .betweenTeeth, body: .rest, air: .mouth, voice: true)
    default: .rest
    }
  }
}
