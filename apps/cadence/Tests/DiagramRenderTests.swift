import SwiftUI
import Testing

@testable import Cadence

/// Renders every sound's diagram to a PNG for visual review. Runs only when
/// CADENCE_RENDER_DIR is set (pass TEST_RUNNER_CADENCE_RENDER_DIR to xcodebuild).
@Suite("Diagram render", .enabled(if: ProcessInfo.processInfo.environment["CADENCE_RENDER_DIR"] != nil))
struct DiagramRenderTests {
  @Test(arguments: [ColorScheme.light, .dark])
  func renderAllDiagrams(scheme: ColorScheme) throws {
    let directory = try #require(ProcessInfo.processInfo.environment["CADENCE_RENDER_DIR"])
    let grid = VStack(alignment: .leading, spacing: 8) {
      ForEach(0..<6, id: \.self) { row in
        HStack(spacing: 8) {
          ForEach(0..<4, id: \.self) { column in
            let sound = Sounds.all[row * 4 + column]
            VStack(spacing: 2) {
              MouthDiagram(placement: .forSound(sound.id), progress: 1).frame(width: 240, height: 200)
              Text(sound.title).font(.caption).foregroundStyle(Theme.ink)
            }
          }
        }
      }
    }
    .padding(12)
    .background(Theme.paper)
    .environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: grid)
    renderer.scale = 1
    let image = try #require(renderer.uiImage)
    let data = try #require(image.pngData())
    try data.write(to: URL(filePath: directory).appending(path: "diagrams-\(scheme == .dark ? "dark" : "light").png"))
  }

  /// Frames of the motion, to check interpolation by eye: the R entrance, and the slow
  /// walk through "robe", "sun" and "thumb" (every 0.15 s).
  @Test(arguments: [("r", "robe"), ("s", "sun"), ("th", "thumb"), ("m", "moon")])
  func renderMotionFrames(soundID: String, text: String) throws {
    let directory = try #require(ProcessInfo.processInfo.environment["CADENCE_RENDER_DIR"])
    let word = try #require(WordLibrary.word(text, soundID: soundID))
    let articulation = WordArticulation(word: word)
    let entrance = MouthMotion.entrance(to: articulation.targetPose)
    let walk = articulation.motion(pace: .slow, from: articulation.targetPose)
    let entranceTimes = stride(from: 0.0, through: 1.2, by: 0.1).map { $0 }
    let walkTimes = stride(from: 0.0, through: articulation.playLength(pace: .slow) + 0.9, by: 0.15).map { $0 }
    func frame(_ motion: MouthMotion, _ t: Double) -> some View {
      VStack(spacing: 0) {
        MouthDiagram(pose: motion.pose(at: t), cycle: t).frame(width: 160, height: 134)
        Text(String(format: "%.2f s%@", t, motion.step(at: t).map { " · \(articulation.steps[$0].phone)" } ?? ""))
          .font(.caption2).foregroundStyle(Theme.muted)
      }
    }
    let columns = 8
    let all: [(MouthMotion, Double)] = entranceTimes.map { (entrance, $0) } + walkTimes.map { (walk, $0) }
    let grid = VStack(alignment: .leading, spacing: 4) {
      ForEach(0..<((all.count + columns - 1) / columns), id: \.self) { row in
        HStack(spacing: 4) {
          ForEach(0..<columns, id: \.self) { column in
            let index = row * columns + column
            if index < all.count { frame(all[index].0, all[index].1) }
          }
        }
      }
    }
    .padding(8)
    .background(Theme.paper)
    let renderer = ImageRenderer(content: grid)
    renderer.scale = 1.5
    let data = try #require(renderer.uiImage?.pngData())
    try data.write(to: URL(filePath: directory).appending(path: "motion-\(text).png"))
  }
}
