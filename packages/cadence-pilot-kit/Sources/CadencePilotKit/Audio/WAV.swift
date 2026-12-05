import Foundation

/// 16 kHz mono PCM16 little-endian WAV with a plain 44-byte header, as the export requires.
public enum WAV {
  public static let sampleRate = 16_000

  public struct Info: Equatable, Sendable {
    public var sampleRate: Int
    public var channels: Int
    public var bitsPerSample: Int
    public var samples: [Int16]
  }

  public enum DecodeError: Error { case notWAV, unsupported }

  /// Float samples in -1…1 (clamped) to PCM16.
  public static func encode(_ samples: [Float]) -> Data {
    let pcm = samples.map { Int16((max(-1, min(1, $0.isFinite ? $0 : 0)) * 32767).rounded()) }
    let dataBytes = pcm.count * 2
    var d = Data(capacity: 44 + dataBytes)
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataBytes))
    d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16)
    u16(1)  // PCM
    u16(1)  // mono
    u32(UInt32(sampleRate))
    u32(UInt32(sampleRate * 2))  // byte rate
    u16(2)  // block align
    u16(16)  // bits per sample
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(dataBytes))
    pcm.withUnsafeBufferPointer { buffer in
      for s in buffer { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
    }
    return d
  }

  /// Reads back what `encode` writes (PCM, `fmt ` then `data`). For tests and checks.
  public static func decode(_ data: Data) throws -> Info {
    let b = [UInt8](data)
    guard b.count >= 44, String(decoding: b[0..<4], as: UTF8.self) == "RIFF",
      String(decoding: b[8..<12], as: UTF8.self) == "WAVE"
    else { throw DecodeError.notWAV }
    func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    var i = 12
    var format: (rate: Int, channels: Int, bits: Int)?
    while i + 8 <= b.count {
      let id = String(decoding: b[i..<i + 4], as: UTF8.self), size = u32(i + 4)
      let body = i + 8
      if id == "fmt " {
        guard u16(body) == 1 else { throw DecodeError.unsupported }
        format = (u32(body + 4), u16(body + 2), u16(body + 14))
      } else if id == "data", let f = format {
        guard body + size <= b.count else { throw DecodeError.notWAV }
        let samples = stride(from: body, to: body + size - 1, by: 2).map {
          Int16(bitPattern: UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8)
        }
        return Info(sampleRate: f.rate, channels: f.channels, bitsPerSample: f.bits, samples: samples)
      }
      i = body + size + (size & 1)
    }
    throw DecodeError.notWAV
  }
}
