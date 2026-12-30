import Foundation
import Darwin

public enum DirectoryReader {
  private static let resourceKeys: Set<URLResourceKey> = [
    .nameKey,
    .isDirectoryKey,
    .isSymbolicLinkKey,
    .isPackageKey,
    .fileSizeKey,
    .contentModificationDateKey,
    .creationDateKey,
    .addedToDirectoryDateKey,
    .isHiddenKey,
    .fileResourceIdentifierKey,
  ]

  /// Synchronous filesystem work; callers should run this away from the main thread.
  public static func read(_ directory: URL) throws -> DirectorySnapshot {
    try Task.checkCancellation()
    let started = ProcessInfo.processInfo.systemUptime
    let host = directory.host?.lowercased() ?? ""
    guard directory.isFileURL,
      directory.baseURL == nil,
      directory.path.hasPrefix("/"),
      !directory.path.contains("\0"),
      host.isEmpty || host == "localhost",
      directory.user == nil,
      directory.password == nil,
      directory.port == nil,
      directory.query == nil,
      directory.fragment == nil
    else {
      throw ReadError.invalidURL
    }

    let manager = FileManager.default
    // Foundation's directory enumerator does not itself follow a directory symlink.
    let resolvedDirectory = directory.resolvingSymlinksInPath()
    // Availability comes from lstat flags, which never download online-only files.
    let cloud = CloudItems.isCloudPath(resolvedDirectory.path)
    var (entries, skippedCount) = try readBulk(resolvedDirectory, displayParent: directory, cloud: cloud, manager: manager)
      ?? readFoundation(resolvedDirectory, displayParent: directory, cloud: cloud, manager: manager)
    NTFSFileTable.restoreCreationDates(&entries, in: resolvedDirectory.path)
    try Task.checkCancellation()

    return DirectorySnapshot(
      directory: directory,
      entries: entries,
      skippedCount: skippedCount,
      elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1_000
    )
  }

  static func readFoundation(_ directory: URL, displayParent: URL, cloud: Bool, manager: FileManager) throws -> ([FileEntry], Int) {
    let directoryValues = try directory.resourceValues(forKeys: [.isDirectoryKey])
    guard directoryValues.isDirectory == true else { throw ReadError.notDirectory }
    try Task.checkCancellation()
    let urls = try manager.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: Array(resourceKeys),
      options: []
    )
    // Reading the prefetched values back costs several microseconds per item, so large
    // folders build entries on all cores. Batches keep cancellation prompt; order is kept.
    var built = [FileEntry?](repeating: nil, count: urls.count)
    let batch = 4_096, chunk = 256
    var start = 0
    while start < urls.count {
      try Task.checkCancellation()
      let end = min(urls.count, start + batch)
      let chunks = (end - start + chunk - 1) / chunk
      let first = start
      built.withUnsafeMutableBufferPointer { storage in
        // Each chunk writes only its own positions.
        let results = storage
        let fill = { (index: Int) in
          let lower = first + index * chunk
          for position in lower..<min(end, lower + chunk) {
            results[position] = try? makeEntry(urls[position], displayParent: displayParent, cloud: cloud, manager: manager)
          }
        }
        if chunks == 1 { fill(0) } else { DispatchQueue.concurrentPerform(iterations: chunks, execute: fill) }
      }
      start = end
    }
    try Task.checkCancellation()
    var entries: [FileEntry] = []
    entries.reserveCapacity(urls.count)
    for entry in built { if let entry { entries.append(entry) } }
    return (entries, urls.count - entries.count)
  }

  /// One item, for results that do not come from listing its folder (Spotlight hits).
  /// `displayParent` keeps the caller's path spelling, e.g. through a symlinked folder.
  public static func entry(at url: URL, displayParent: URL? = nil) -> FileEntry? {
    let parent = url.deletingLastPathComponent()
    guard let entry = try? makeEntry(url, displayParent: displayParent ?? parent,
      cloud: CloudItems.isCloudPath(parent.resolvingSymlinksInPath().path), manager: FileManager()) else { return nil }
    var entries = [entry]
    NTFSFileTable.restoreCreationDates(&entries, in: parent.path)
    return entries[0]
  }

  /// Filesystems whose bulk results were compared with Foundation's; network shares were not.
  private static let bulkFilesystems: Set<String> = ["apfs", "hfs", "exfat", "msdos", "macfuse", "osxfuse"]

  /// Names and attributes of a whole folder in a few system calls. Nil means the Foundation
  /// path must read it, which also raises the errors the interface recognises.
  static func readBulk(_ directory: URL, displayParent: URL, cloud: Bool, manager: FileManager) throws -> ([FileEntry], Int)? {
    let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    defer { Darwin.close(descriptor) }
    var filesystem = statfs(), info = stat()
    guard fstatfs(descriptor, &filesystem) == 0, fstat(descriptor, &info) == 0,
          bulkFilesystems.contains(withUnsafeBytes(of: &filesystem.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) else { return nil }
    let volume = UInt64(bitPattern: Int64(info.st_dev))

    var wanted = attrlist()
    wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
      | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FNDRINFO)
      | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID) | attrgroup_t(ATTR_CMN_ADDEDTIME)
    wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
    wanted.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
    let capacity = 128 * 1024
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
    defer { buffer.deallocate() }

    let base = displayParent.path.hasSuffix("/") ? displayParent.path : displayParent.path + "/"
    var entries: [FileEntry] = [], skipped = 0
    while true {
      try Task.checkCancellation()
      let count = getattrlistbulk(descriptor, &wanted, buffer, capacity, 0)
      if count == 0 { return (entries, skipped) }
      if count < 0 { if errno == EINTR { continue }; return nil }
      var record = UnsafeRawPointer(buffer)
      for _ in 0..<count {
        // Fields follow in the order of their attribute bits, and only when returned.
        var field = record + MemoryLayout<UInt32>.size
        defer { record += Int(record.loadUnaligned(as: UInt32.self)) }
        func next<T>(_ type: T.Type) -> T { defer { field += MemoryLayout<T>.size }; return field.loadUnaligned(as: type) }
        let returned = next(attribute_set_t.self)
        func has(_ attribute: Int32) -> Bool { returned.commonattr & attrgroup_t(attribute) != 0 }
        // Counting from 2001 like Foundation keeps the same rounding, so dates compare equal.
        func date(_ value: timespec) -> Date { Date(timeIntervalSinceReferenceDate: Double(value.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + Double(value.tv_nsec) * 1e-9) }

        guard has(ATTR_CMN_NAME) else { skipped += 1; continue }
        let start = field, reference = next(attrreference_t.self)
        let bytes = UnsafeRawBufferPointer(start: start + Int(reference.attr_dataoffset), count: Int(reference.attr_length)).prefix { $0 != 0 }
        guard has(ATTR_CMN_OBJTYPE), !bytes.isEmpty else { skipped += 1; continue }
        let name = String(decoding: bytes, as: UTF8.self)
        let type = next(fsobj_type_t.self)
        // Foundation leaves out ._ files, the sidecars of volumes without metadata, but not folders or links.
        if type == UInt32(VREG.rawValue), bytes.starts(with: [UInt8(ascii: "."), UInt8(ascii: "_")]) { continue }
        let created = has(ATTR_CMN_CRTIME) ? date(next(timespec.self)) : nil
        let modified = has(ATTR_CMN_MODTIME) ? date(next(timespec.self)) : nil
        var finderFlags: UInt16 = 0
        if has(ATTR_CMN_FNDRINFO) { finderFlags = UInt16(bigEndian: (field + 8).loadUnaligned(as: UInt16.self)); field += 32 }
        let flags = has(ATTR_CMN_FLAGS) ? next(UInt32.self) : 0
        var identifier: Data?
        if has(ATTR_CMN_FILEID) { identifier = withUnsafeBytes(of: (volume, next(UInt64.self))) { Data($0) } }
        var added: Date?
        if has(ATTR_CMN_ADDEDTIME) { let value = next(timespec.self); if value.tv_sec != 0 || value.tv_nsec != 0 { added = date(value) } }
        let mountStatus = returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 ? next(UInt32.self) : 0
        let size = returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 ? next(Int64.self) : 0

        let isLink = type == UInt32(VLNK.rawValue), folder = type == UInt32(VDIR.rawValue)
        // Links, mount points and the system's firmlinks (/Users, /Applications) describe
        // what they lead to, which this folder's own record does not hold.
        if isLink || mountStatus != 0 || flags & UInt32(SF_FIRMLINK) != 0 {
          if let entry = try? makeEntry(directory.appendingPathComponent(name), displayParent: displayParent, cloud: cloud, manager: manager) { entries.append(entry) }
          else { skipped += 1 }
          continue
        }
        var entry = FileEntry(
          url: URL(fileURLWithPath: base + name, isDirectory: folder),
          name: name,
          isDirectory: folder,
          isSymbolicLink: false,
          isPackage: folder && isPackage(name, in: directory, bundleFlag: finderFlags & 0x2000 != 0),
          size: folder ? 0 : size,
          modified: modified,
          isHidden: flags & UInt32(UF_HIDDEN) != 0 || finderFlags & 0x4000 != 0 || bytes.first == UInt8(ascii: "."),
          created: created,
          resourceIdentifier: identifier,
          added: added
        )
        if cloud { entry.cloud = flags & UInt32(SF_DATALESS) != 0 ? .onlineOnly : .local }
        entries.append(entry)
      }
    }
  }

  /// Which extensions are packages depends on the installed apps, so only a plain folder
  /// name, which can never be one, skips the system lookup.
  private static func isPackage(_ name: String, in parent: URL, bundleFlag: Bool) -> Bool {
    guard bundleFlag || name.dropFirst().contains(".") else { return false }
    let url = parent.appendingPathComponent(name, isDirectory: true)
    return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? bundleFlag
  }

  private static func makeEntry(_ url: URL, displayParent: URL, cloud: Bool, manager: FileManager) throws -> FileEntry? {
    let values = try url.resourceValues(forKeys: resourceKeys)
    guard let isLink = values.isSymbolicLink,
      var isDirectory = values.isDirectory
    else { return nil }
    var isPackage = values.isPackage ?? false
    if isLink {
      // Follow only to classify the target, never to enumerate its contents.
      // Link metadata remains usable even when the target does not exist.
      var targetIsDirectory: ObjCBool = false
      isDirectory = manager.fileExists(atPath: url.path, isDirectory: &targetIsDirectory)
        && targetIsDirectory.boolValue
      isPackage = false
      if isDirectory {
        isPackage = (try? url.resolvingSymlinksInPath().resourceValues(
          forKeys: [.isPackageKey]
        ).isPackage) ?? false
      }
    }
    var entry = FileEntry(
      url: displayParent.appendingPathComponent(url.lastPathComponent, isDirectory: isDirectory),
      name: values.name ?? url.lastPathComponent,
      isDirectory: isDirectory,
      isSymbolicLink: isLink,
      isPackage: isDirectory && isPackage,
      size: isDirectory ? 0 : Int64(values.fileSize ?? 0),
      modified: values.contentModificationDate,
      isHidden: (values.isHidden ?? false) || url.lastPathComponent.hasPrefix("."),
      created: values.creationDate,
      resourceIdentifier: values.fileResourceIdentifier as? Data,
      added: values.addedToDirectoryDate
    )
    if cloud { entry.cloud = CloudItems.quickState(url.path) }
    return entry
  }

  private enum ReadError: LocalizedError {
    case invalidURL
    case notDirectory

    var errorDescription: String? {
      switch self {
      case .invalidURL: return NL("文件夹地址无效")
      case .notDirectory: return NL("路径不是文件夹")
      }
    }
  }
}
