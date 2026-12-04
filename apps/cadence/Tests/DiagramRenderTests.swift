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
}
