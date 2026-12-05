import Foundation

/// Writes an uncompressed ("stored") zip. WAV audio barely compresses, and storing keeps the
/// writer small, dependency-free and byte-for-byte reproducible.
enum StoredZip {
  struct Entry {
    var path: String
    var data: Data?  // nil for a directory
  }

  static func archive(_ entries: [Entry], modified: Date) -> Data {
    let (dosTime, dosDate) = dos(modified)
    var out = Data()
    var central = Data()
    for entry in entries {
      let name = Array(entry.path.utf8)
      let body = entry.data ?? Data()
      let crc = crc32(body)
      let offset = UInt32(out.count)
      func header(_ d: inout Data, central: Bool) {
        d.u32(central ? 0x0201_4B50 : 0x0403_4B50)
        if central { d.u16(20) }  // version made by
        d.u16(20)  // version needed
        d.u16(0x0800)  // UTF-8 names
        d.u16(0)  // stored
        d.u16(dosTime); d.u16(dosDate)
        d.u32(crc); d.u32(UInt32(body.count)); d.u32(UInt32(body.count))
        d.u16(UInt16(name.count)); d.u16(0)
        if central {
          d.u16(0); d.u16(0); d.u16(0)  // comment, disk, internal attributes
          d.u32(entry.data == nil ? 0x10 : 0)  // external attributes: directory flag
          d.u32(offset)
        }
        d.append(contentsOf: name)
      }
      header(&out, central: false)
      out.append(body)
      header(&central, central: true)
    }
    let centralOffset = UInt32(out.count)
    out.append(central)
    out.u32(0x0605_4B50); out.u16(0); out.u16(0)
    out.u16(UInt16(entries.count)); out.u16(UInt16(entries.count))
    out.u32(UInt32(central.count)); out.u32(centralOffset); out.u16(0)
    return out
  }

  private static func dos(_ date: Date) -> (UInt16, UInt16) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
    let day = UInt16(max((c.year ?? 1980) - 1980, 0) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
    return (time, day)
  }

  private static let table: [UInt32] = (0..<256).map { n in
    (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
  }

  static func crc32(_ data: Data) -> UInt32 {
    ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
  }
}

extension Data {
  fileprivate mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
  fileprivate mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
