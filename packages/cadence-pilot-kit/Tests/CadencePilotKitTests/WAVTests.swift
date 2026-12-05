import XCTest

@testable import CadencePilotKit

final class WAVTests: XCTestCase {
  func testHeaderIs16kMonoPCM16() throws {
    let samples: [Float] = [0, 0.5, -0.5, 1, -1, 2, -2, .nan]
    let data = WAV.encode(samples)
    let b = [UInt8](data)
    XCTAssertEqual(data.count, 44 + samples.count * 2)
    XCTAssertEqual(String(decoding: b[0..<4], as: UTF8.self), "RIFF")
    XCTAssertEqual(String(decoding: b[8..<16], as: UTF8.self), "WAVEfmt ")
    func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    XCTAssertEqual(u32(4), 36 + samples.count * 2)  // RIFF size
    XCTAssertEqual(u32(16), 16)  // fmt chunk size
    XCTAssertEqual(u16(20), 1)  // PCM
    XCTAssertEqual(u16(22), 1)  // mono
    XCTAssertEqual(u32(24), 16_000)
    XCTAssertEqual(u32(28), 32_000)  // byte rate
    XCTAssertEqual(u16(32), 2)  // block align
    XCTAssertEqual(u16(34), 16)  // bits
    XCTAssertEqual(String(decoding: b[36..<40], as: UTF8.self), "data")
    XCTAssertEqual(u32(40), samples.count * 2)

    let info = try WAV.decode(data)
    XCTAssertEqual(info.sampleRate, 16_000)
    XCTAssertEqual(info.channels, 1)
    XCTAssertEqual(info.bitsPerSample, 16)
    XCTAssertEqual(info.samples, [0, 16384, -16384, 32767, -32767, 32767, -32767, 0])
  }

  func testRoundTripsSyntheticSpeech() throws {
    let samples = SyntheticCapture.samples(.speech)
    let info = try WAV.decode(WAV.encode(samples))
    XCTAssertEqual(info.samples.count, samples.count)
    for (a, b) in zip(info.samples, samples) { XCTAssertEqual(Float(a) / 32767, b, accuracy: 1.0 / 32767) }
  }
}
