import Darwin
import Foundation

/// Creation dates of NTFS disks mounted through macFUSE, as Mounty does with ntfs-3g.
/// The disk stores them, but macFUSE reports every one as 1970, so they are read from
/// the volume's own file table. Read-only; anything unexpected yields no date.
final class NTFSFileTable {
  private static let blockSize = 65_536
  /// 100 ns intervals between 1601, where NTFS time starts, and 1970.
  private static let unixEpoch: Int64 = 116_444_736_000_000_000
  private let descriptor: Int32
  private let recordSize: Int
  private var block: [UInt8] = []
  private var blockStart: Int64 = -1

  /// Nil unless the filesystem is an NTFS disk mounted through macFUSE.
  convenience init?(containing path: String) {
    var filesystem = statfs()
    guard statfs(path, &filesystem) == 0 else { return nil }
    self.init(filesystem)
  }
  convenience init?(containing descriptor: Int32) {
    var filesystem = statfs()
    guard fstatfs(descriptor, &filesystem) == 0 else { return nil }
    self.init(filesystem)
  }
  private convenience init?(_ filesystem: statfs) {
    guard Self.isMacFUSE(filesystem) else { return nil }
    var filesystem = filesystem
    let root = withUnsafeBytes(of: &filesystem.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    self.init(table: root + "/$MFT")
  }
  init?(table path: String) {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    var info = stat(), header = [UInt8](repeating: 0, count: 32)
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      // Cached pages of the table are not refreshed when the driver changes a record.
      fcntl(descriptor, F_NOCACHE, 1) == 0,
      pread(descriptor, &header, header.count, 0) == header.count, header.starts(with: Array("FILE".utf8)),
      let size = Self.number(header, 28, 4), [1_024, 2_048, 4_096].contains(size)
    else { Darwin.close(descriptor); return nil }
    self.descriptor = descriptor; recordSize = Int(size)
  }
  deinit { Darwin.close(descriptor) }

  private static func isMacFUSE(_ filesystem: statfs) -> Bool {
    var filesystem = filesystem
    return ["macfuse", "osxfuse"].contains(withUnsafeBytes(of: &filesystem.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
  }
  static func isMacFUSE(_ path: String) -> Bool {
    var filesystem = statfs()
    return statfs(path, &filesystem) == 0 && isMacFUSE(filesystem)
  }

  /// The driver's inode number is the item's record number. A record that matches neither
  /// the item's modification time nor its name belongs to something else.
  func creationTime(inode: UInt64, modified: timespec, name: String) -> timespec? {
    guard let record = record(inode), let start = Self.number(record, 20, 2) else { return nil }
    let ticks = Int64(modified.tv_sec).multipliedReportingOverflow(by: 10_000_000)
    let expected = ticks.overflow ? nil : UInt64(exactly: ticks.partialValue &+ Int64(modified.tv_nsec) / 100 &+ Self.unixEpoch)
    var offset = Int(start), created: UInt64?, matches = false
    while let type = Self.number(record, offset, 4), type != 0xFFFF_FFFF,
      let length = Self.number(record, offset + 4, 4).map(Int.init), length >= 24, offset + length <= record.count {
      defer { offset += length }
      // Both attributes below are always stored inside the record.
      guard type == 0x10 || type == 0x30, record[offset + 8] == 0,
        let size = Self.number(record, offset + 16, 4).map(Int.init), let position = Self.number(record, offset + 20, 2).map(Int.init),
        position + size <= length else { continue }
      let value = offset + position
      if type == 0x10, size >= 32 {
        created = Self.number(record, value, 8)
        matches = expected != nil && Self.number(record, value + 8, 8) == expected
      } else if type == 0x30, size >= 66, !matches {
        let characters = Int(record[value + 64])
        guard 66 + characters * 2 <= size else { continue }
        let units = (0..<characters).map { UInt16(record[value + 66 + $0 * 2]) | UInt16(record[value + 67 + $0 * 2]) << 8 }
        matches = String(decoding: units, as: UTF16.self) == name
      }
      if matches, created != nil { break }
    }
    guard matches, let created else { return nil }
    return Self.time(created)
  }

  /// Zero means no date. The driver also stores a creation date set from macOS as plain
  /// Unix seconds, which would otherwise read as the first hours of 1601.
  static func time(_ value: UInt64) -> timespec? {
    guard value > 0, let value = Int64(exactly: value) else { return nil }
    if value < 100_000_000_000 { return timespec(tv_sec: Int(value), tv_nsec: 0) }
    let ticks = value - unixEpoch
    let seconds = Int((Double(ticks) / 10_000_000).rounded(.down)), rest = Int(ticks - Int64(seconds) * 10_000_000)
    return timespec(tv_sec: seconds, tv_nsec: rest * 100)
  }

  private func record(_ number: UInt64) -> [UInt8]? {
    guard number <= UInt64(UInt32.max) else { return nil }
    let offset = Int64(number) * Int64(recordSize), start = offset - offset % Int64(Self.blockSize)
    if start != blockStart {
      var bytes = [UInt8](repeating: 0, count: Self.blockSize)
      let count = pread(descriptor, &bytes, bytes.count, off_t(start))
      guard count > 0 else { return nil }
      block = Array(bytes.prefix(count)); blockStart = start
    }
    let position = Int(offset - start)
    guard position + recordSize <= block.count else { return nil }
    var record = Array(block[position..<position + recordSize])
    guard record.starts(with: Array("FILE".utf8)), let flags = Self.number(record, 22, 2), flags & 1 != 0,
      // The last two bytes of every 512 are kept aside to detect a torn write.
      let sequence = Self.number(record, 4, 2).map(Int.init), let count = Self.number(record, 6, 2).map(Int.init),
      count == recordSize / 512 + 1, sequence + count * 2 <= 510 else { return nil }
    for index in 1..<count {
      let end = index * 512, saved = sequence + index * 2
      guard record[end - 2] == record[sequence], record[end - 1] == record[sequence + 1] else { return nil }
      record[end - 2] = record[saved]; record[end - 1] = record[saved + 1]
    }
    return record
  }
  private static func number(_ bytes: [UInt8], _ offset: Int, _ size: Int) -> UInt64? {
    guard offset >= 0, offset + size <= bytes.count else { return nil }
    return (0..<size).reduce(0) { $0 | UInt64(bytes[offset + $1]) << UInt64($1 * 8) }
  }
}

extension NTFSFileTable {
  private static func date(_ time: timespec) -> Date { Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000) }

  /// Replaces the 1970 dates macFUSE made up with the stored ones, or with none.
  static func restoreCreationDates(_ entries: inout [FileEntry], in directory: String) {
    func missing(_ entry: FileEntry) -> Bool { entry.created?.timeIntervalSince1970 == 0 }
    guard entries.contains(where: missing), isMacFUSE(directory) else { return }
    let table = NTFSFileTable(containing: directory)
    var items: [(index: Int, inode: UInt64, modified: timespec)] = []
    for index in entries.indices where missing(entries[index]) {
      entries[index].created = nil
      var info = stat()
      if table != nil, lstat(directory + "/" + entries[index].url.lastPathComponent, &info) == 0 { items.append((index, info.st_ino, info.st_mtimespec)) }
    }
    guard let table else { return }
    // Records of one folder tend to sit together, so this order needs the fewest reads.
    items.sort { $0.inode < $1.inode }
    for item in items {
      if Task.isCancelled { return }
      entries[item.index].created = table.creationTime(inode: item.inode, modified: item.modified, name: entries[item.index].url.lastPathComponent).map(date)
    }
  }

  static func creationDate(of path: String, _ info: stat) -> Date? {
    NTFSFileTable(containing: path)?
      .creationTime(inode: info.st_ino, modified: info.st_mtimespec, name: (path as NSString).lastPathComponent).map(date)
  }
}
