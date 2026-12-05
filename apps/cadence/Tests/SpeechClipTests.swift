import Foundation
import Testing

@testable import Cadence

@Suite("Recorded word clips")
struct SpeechClipTests {
  @Test("Clip names match scripts/render_speech_clips.py")
  func names() {
    #expect(WordSpeaker.clipName(for: "rabbit") == "word-rabbit")
    #expect(WordSpeaker.clipName(for: "yo-yo") == "word-yo-yo")
    #expect(WordSpeaker.clipName(for: "Ice Cream") == "word-ice-cream")
  }

  @Test("Every practice word and sound example has a bundled clip")
  func everyWordHasAClip() {
    let missing = PracticeVocabulary.words.map(\.word).filter { WordSpeaker.clipURL(for: $0) == nil }
    #expect(missing.isEmpty, "No clip for: \(missing.prefix(10))")
    let examples = Sounds.all.map(\.example).filter { WordSpeaker.clipURL(for: $0) == nil }
    #expect(examples.isEmpty, "No clip for examples: \(examples)")
  }
}

@Suite("Sound timings in the word clips")
struct WordSoundTimingTests {
  @Test("Every practice word has one timing per sound, in order, inside its clip")
  func timings() throws {
    for entry in PracticeVocabulary.words {
      let sounds = try #require(WordSounds.sounds(for: entry.word), "\(entry.word)")
      #expect(sounds.map(\.phone) == entry.pronunciations[0], "\(entry.word)")
      for (a, b) in zip(sounds, sounds.dropFirst()) { #expect(a.end <= b.start + 0.001) }
      #expect(sounds.allSatisfy { $0.end >= $0.start }, "\(entry.word)")
    }
  }
}
