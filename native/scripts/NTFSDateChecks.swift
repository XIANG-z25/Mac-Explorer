import Darwin
import Foundation

@main
struct NTFSDateChecks {
  static func main() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("NTFSDateChecks-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    var count = 0
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw NSError(domain: "NTFSDateChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
      count += 1
    }
    let epoch: UInt64 = 116_444_736_000_000_000
    func ticks(_ seconds: UInt64, _ rest: UInt64 = 0) -> UInt64 { epoch + seconds * 10_000_000 + rest }
    func put(_ value: UInt64, _ size: Int, _ offset: Int, _ bytes: inout [UInt8]) { for index in 0..<size { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) } }
    /// A file record as NTFS writes it, with the sector tails moved into the update sequence.
    func record(_ size: Int, created: UInt64, modified: UInt64, name: String, used: Bool = true, torn: Bool = false) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: size)
      bytes.replaceSubrange(0..<4, with: Array("FILE".utf8))
      let sectors = size / 512, first = (48 + (sectors + 1) * 2 + 7) / 8 * 8
      put(48, 2, 4, &bytes); put(UInt64(sectors + 1), 2, 6, &bytes); put(UInt64(first), 2, 20, &bytes); put(used ? 1 : 0, 2, 22, &bytes); put(UInt64(size), 4, 28, &bytes)
      var offset = first
      func attribute(_ type: UInt64, _ value: [UInt8]) {
        let length = (24 + value.count + 7) / 8 * 8
        put(type, 4, offset, &bytes); put(UInt64(length), 4, offset + 4, &bytes); put(UInt64(value.count), 4, offset + 16, &bytes); put(24, 2, offset + 20, &bytes)
        bytes.replaceSubrange(offset + 24..<offset + 24 + value.count, with: value); offset += length
      }
      var information = [UInt8](repeating: 0, count: 72); put(created, 8, 0, &information); put(modified, 8, 8, &information); attribute(0x10, information)
      let units = Array(name.utf16); var title = [UInt8](repeating: 0, count: 66); title[64] = UInt8(units.count)
      attribute(0x30, title + units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
      put(0xFFFF_FFFF, 4, offset, &bytes)
      for sector in 1...sectors {
        let end = sector * 512
        bytes[48 + sector * 2] = bytes[end - 2]; bytes[49 + sector * 2] = bytes[end - 1]
        bytes[end - 2] = torn && sector == sectors ? 9 : 7; bytes[end - 1] = 0
      }
      bytes[48] = 7; bytes[49] = 0
      return bytes
    }
    // 200 records put the last ones beyond the first 64 KB read.
    let modified = timespec(tv_sec: 1_623_020_950, tv_nsec: 123_456_700), other = timespec(tv_sec: 1_000_000_000, tv_nsec: 0)
    for size in [1_024, 4_096] {
      var table: [UInt8] = []
      for index in 0..<200 {
        switch index {
        case 0: table += record(size, created: ticks(1), modified: ticks(1), name: "$MFT")
        case 41: table += record(size, created: ticks(1_588_716_489), modified: ticks(1_623_020_950), name: "unused", used: false)
        case 42: table += record(size, created: ticks(1_588_716_489), modified: ticks(1_623_020_950), name: "torn", torn: true)
        case 43: table += [UInt8](repeating: 0, count: size)
        case 44: table += record(size, created: 1_588_716_489, modified: ticks(1_623_020_950), name: "from-mac.txt")
        case 45: table += record(size, created: 0, modified: ticks(1_623_020_950), name: "none.txt")
        default: table += record(size, created: ticks(1_588_716_489 + UInt64(index), 1_234_567), modified: ticks(1_623_020_950, 1_234_567), name: "照片 é \(index).jpg")
        }
      }
      let file = root.appendingPathComponent("table-\(size)"); try Data(table).write(to: file)
      guard let reader = NTFSFileTable(table: file.path) else { throw NSError(domain: "NTFSDateChecks", code: 2) }
      func created(_ index: UInt64, _ time: timespec = modified, _ name: String = "") -> timespec? { reader.creationTime(inode: index, modified: time, name: name) }
      for index: UInt64 in [30, 199, 31] {
        try check(created(index)?.tv_sec == 1_588_716_489 + Int(index) && created(index)?.tv_nsec == 123_456_700, "Stored creation time keeps its 100 ns precision")
      }
      try check(created(50, other, "照片 e\u{301} 50.jpg") != nil, "A changed modification time still matches by name in either Unicode form")
      try check(created(50, other, "someone-else.jpg") == nil, "A record of another item yields no date")
      try check(created(41) == nil && created(42) == nil && created(43) == nil, "Unused, torn and empty records yield no date")
      try check(created(44, other, "from-mac.txt")?.tv_sec == 1_588_716_489, "A creation date the driver stored as Unix seconds is recovered")
      try check(created(45, other, "none.txt") == nil, "A zero creation date is no date")
      try check(created(200) == nil && created(UInt64(UInt32.max)) == nil && created(.max) == nil, "Records outside the table yield no date")
    }
    // Damaged lengths and offsets must end the search instead of reading out of bounds.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<2_000 {
      var bytes = record(1_024, created: ticks(5), modified: ticks(1_623_020_950), name: "fuzz.txt")
      for _ in 0..<6 { let position = Int.random(in: 4..<180, using: &random); bytes[position] = UInt8.random(in: 0...255, using: &random) }
      put(1_024, 4, 28, &bytes)
      let file = root.appendingPathComponent("fuzz"); try Data(bytes).write(to: file)
      _ = NTFSFileTable(table: file.path)?.creationTime(inode: 0, modified: modified, name: "fuzz.txt")
    }
    try check(true, "Damaged records are handled")
    let plain = root.appendingPathComponent("plain"); try Data(repeating: 1, count: 4_096).write(to: plain)
    let link = root.appendingPathComponent("link"); try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("table-1024"))
    try check(NTFSFileTable(table: plain.path) == nil && NTFSFileTable(table: link.path) == nil && NTFSFileTable(table: root.path) == nil, "Other files, links and folders are not file tables")
    try check(NTFSFileTable(containing: root.path) == nil && !NTFSFileTable.isMacFUSE(root.path), "Ordinary disks are never searched for a file table")
    try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: plain.path)
    try check(try DirectoryReader.read(root).entries.first { $0.name == "plain" }?.created?.timeIntervalSince1970 == 0, "A real 1970 creation date on an ordinary disk is kept")
    print("NTFSDateChecks: \(count) assertions passed; synthetic file tables only.")
  }
}
