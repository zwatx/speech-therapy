import AVFoundation
import SwiftUI

// Layer 2, "Your sound": a live acoustic guide while recording (R: F3, S/SH: spectral
// peak, TH: flat spectrum). The DSP and meter live in the CadenceAcousticGuide package
// (packages/cadence-acoustic-guide); the app talks to it only through this seam, and
// PackageAcousticGuide adapts the package to it.

/// A live acoustic guide fed microphone buffers during a recording.
protocol AcousticGuide: AnyObject {
  /// Whether this guide has anything to show for the sound ("r", "s", "sh", …).
  func supports(soundID: String) -> Bool
  /// Called on the main actor when a recording of a supported sound starts.
  func begin(soundID: String, age: Int?)
  /// A sink for native-rate microphone buffers. It is called on the audio render thread,
  /// so it must be safe to call off the main actor and must not block.
  func makeBufferSink() -> @Sendable (AVAudioPCMBuffer) -> Void
  /// Called when the recording stops.
  func end()
  /// The meter to show under the word while recording. It is a guide, never a score.
  func meter() -> AnyView
}

/// Where the guide appears on the practice screen.
struct AcousticGuideSlot: View {
  let guide: (any AcousticGuide)?
  let soundID: String

  var body: some View {
    if let guide, guide.supports(soundID: soundID) {
      guide.meter()
    }
  }
}
