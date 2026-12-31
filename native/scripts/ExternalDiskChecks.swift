import Darwin
import Foundation

/// Copies and moves a folder between this Mac and disk images in the formats external disks use.
/// The images live in a temporary folder and are attached without showing up in Finder.
@main
struct ExternalDiskChecks {
  static func main() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ExternalDiskChecks-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    var mounted: [String] = [], count = 0
    defer {
      for mount in mounted { _ = try? hdiutil(["detach", "-quiet", mount]) }
      // Never remove the folder while a disk is still attached inside it.
      if mounted.allSatisfy({ !isMountPoint($0) }) { try? fm.removeItem(at: root) }
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw NSError(domain: "ExternalDiskChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
      count += 1
    }

    // Folder contents by relative path; the sidecars kept for another item are listed apart.
    func contents(_ folder: URL) throws -> (items: [String: String], sidecars: [String]) {
      var items: [String: String] = [:], sidecars: [String] = []
      func walk(_ path: String, _ relative: String) throws {
        let names = Set(try rawNames(path))
        for name in names {
          let child = path + "/" + name, key = relative + name.precomposedStringWithCanonicalMapping
          if name.hasPrefix("._"), names.contains(String(name.dropFirst(2))) { sidecars.append(key); continue }
          var info = stat()
          guard lstat(child, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
          let note = getxattr(child, "com.apple.metadata:note", nil, 0, 0, XATTR_NOFOLLOW)
          let folder = info.st_mode & S_IFMT == S_IFDIR
          // Two seconds is the coarsest precision among these formats.
          items[key] = folder ? "folder \(note)" : "\(fm.contents(atPath: child)?.hashValue ?? 0) \(note) \(info.st_mtimespec.tv_sec / 2)"
          if folder { try walk(child, key + "/") }
        }
      }
      try walk(folder.path, "")
      return (items, sidecars)
    }
    func sample(_ folder: URL) throws {
      for name in ["子目录/深", "empty", "Some.app/Contents", "!first"] { try fm.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
      let sidecar = Data([0, 5, 0x16, 7, 0, 2, 0, 0]) + Data(repeating: 0, count: 60)
      for (index, name) in ["a.txt", "(1).txt", "!bang", "é.txt", "zero", "子目录/b.bin", "子目录/深/文件.dat", "Some.app/Contents/Info.plist", "!first/#x", "._orphan", "子目录/._loose"].enumerated() {
        let file = folder.appendingPathComponent(name)
        try (name == "zero" ? Data() : name.contains("._loose") ? sidecar : Data(repeating: UInt8(65 + index), count: name.hasSuffix(".bin") ? 300_000 : 10 + index)).write(to: file)
        // The system itself does not carry attributes over for files that are named ._ something.
        if !file.lastPathComponent.hasPrefix("._") { try check(setxattr(file.path, "com.apple.metadata:note", "note", 4, 0, 0) == 0, "Attribute fixture") }
        // Dates finer than any of these formats can store must not be reported as lost.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000.123_456 + Double(index) * 1_001)], ofItemAtPath: file.path)
      }
      try check(setxattr(folder.appendingPathComponent("子目录").path, "com.apple.metadata:note", "note", 4, 0, 0) == 0, "Folder attribute fixture")
    }

    let local = root.appendingPathComponent("local")
    try fm.createDirectory(at: local, withIntermediateDirectories: true)
    for (format, size) in [("ExFAT", "20m"), ("MS-DOS FAT32", "40m"), ("HFS+", "20m")] {
      let id = format.filter(\.isLetter), image = root.appendingPathComponent(id + ".sparseimage"), disk = root.appendingPathComponent("mount-" + id)
      try fm.createDirectory(at: disk, withIntermediateDirectories: true)
      _ = try hdiutil(["create", "-quiet", "-size", size, "-type", "SPARSE", "-fs", format, "-volname", "CHECK", image.path])
      mounted.append(disk.path)
      _ = try hdiutil(["attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path])
      try check(isMountPoint(disk.path), "\(format) image is attached")

      func folder(_ parent: URL, _ name: String) throws -> URL {
        let url = parent.appendingPathComponent(id + "-" + name)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
      }
      var problems: [String] = []
      let control = FileTransferControl(onProblem: { problems.append($0.message); return .skip })
      let source = try folder(local, "source").appendingPathComponent("资料 (1)")
      try sample(source)
      let expected = try contents(source).items
      func transfer(_ item: URL, to parent: URL, move: Bool, _ step: String) throws -> URL {
        problems = []
        let result = FileActions.transfer([item], to: parent, move: move, control: control), copy = parent.appendingPathComponent(item.lastPathComponent)
        try check(result.errors.isEmpty && problems.isEmpty && result.succeeded.count == 1, "\(format): \(step) succeeds without a question: \(problems + result.errors)")
        let found = try contents(copy)
        let changed = Set(expected.keys).union(found.items.keys).filter { expected[$0] != found.items[$0] }.sorted().map { "\($0): \(expected[$0] ?? "none") became \(found.items[$0] ?? "none")" }
        try check(changed.isEmpty, "\(format): \(step) keeps every item, date and attribute: \(changed)")
        // Any other name here is a leftover staging folder or a sidecar without its item.
        try check(Set(try rawNames(parent.path)).isSubset(of: [item.lastPathComponent, "._" + item.lastPathComponent]), "\(format): \(step) leaves nothing else behind")
        if move { try check(rawNames(item.deletingLastPathComponent().path).isEmpty, "\(format): \(step) removes the whole source") }
        else { try check(contents(item).items == expected, "\(format): \(step) leaves the source alone") }
        return copy
      }
      let outward = try transfer(source, to: folder(disk, "copied"), move: false, "Copying to the disk")
      let within = try transfer(outward, to: folder(disk, "within"), move: false, "Copying within the disk")
      let back = try transfer(within, to: folder(local, "back"), move: false, "Copying back")
      try check(contents(back).sidecars.isEmpty, "\(format): Copying back creates no stray ._ files")
      _ = try transfer(outward, to: folder(disk, "renamed"), move: true, "Moving within the disk")
      _ = try transfer(within, to: folder(local, "returned"), move: true, "Moving back")
      _ = try transfer(source, to: folder(disk, "moved"), move: true, "Moving to the disk")

      // Earlier versions left copies of the sidecars in folders on the Mac. They must not get
      // in the way of copying such a folder to a disk, nor survive moving it there.
      let strays = try folder(local, "strays").appendingPathComponent("旧资料")
      try fm.createDirectory(at: strays.appendingPathComponent("sub"), withIntermediateDirectories: true)
      let header = Data([0, 5, 0x16, 7, 0, 2, 0, 0]) + Data(repeating: 0, count: 16) + Data([0, 1, 0, 0, 0, 9, 0, 0, 0, 38, 0, 0, 0, 32]) + Data(repeating: 0, count: 32)
      for name in ["a.txt", "sub/b.txt"] {
        let file = strays.appendingPathComponent(name)
        try Data(name.utf8).write(to: file)
        try header.write(to: file.deletingLastPathComponent().appendingPathComponent("._" + file.lastPathComponent))
        try check(setxattr(file.path, "com.apple.metadata:note", "note", 4, 0, 0) == 0, "Stray fixture")
      }
      try header.write(to: strays.appendingPathComponent("._sub"))
      for move in [false, true] {
        problems = []
        let parent = try folder(disk, "strays-\(move)"), result = FileActions.transfer([strays], to: parent, move: move, control: control)
        try check(result.errors.isEmpty && problems.isEmpty, "\(format): A folder with stray ._ files transfers without a question: \(problems + result.errors)")
        let found = try contents(parent.appendingPathComponent("旧资料")).items
        try check(Set(found.keys) == ["a.txt", "sub", "sub/b.txt"] || format == "HFS+", "\(format): Only the items themselves arrive: \(found.keys.sorted())")
        try check(found["a.txt"]?.contains(" 4 ") == true && found["sub/b.txt"]?.contains(" 4 ") == true, "\(format): Attributes come from the items, not from the stray files")
        try check(rawNames(strays.deletingLastPathComponent().path).isEmpty == move, "\(format): The source with stray files is \(move ? "removed" : "kept")")
      }

      // Cancelling between files leaves neither a partial copy nor a staging folder.
      let large = try folder(local, "large").appendingPathComponent("many")
      try fm.createDirectory(at: large, withIntermediateDirectories: true)
      for index in 0..<40 {
        let file = large.appendingPathComponent("item \(index)")
        try Data(repeating: 7, count: 2_000).write(to: file)
        try check(setxattr(file.path, "com.apple.metadata:note", "note", 4, 0, 0) == 0, "Cancel fixture")
      }
      var seen = 0
      weak var running: FileTransferControl?
      let stopping = FileTransferControl(onProblem: { _ in .skip }, onPhase: { phase in
        if phase == .properties { seen += 1; if seen == 5 { running?.cancel() } }
      })
      running = stopping
      let halfway = try folder(disk, "cancelled")
      let stopped = FileActions.transfer([large], to: halfway, move: false, control: stopping)
      try check(stopping.isCancelled && stopped.succeeded.isEmpty, "\(format): The transfer was cancelled")
      try check(rawNames(halfway.path).isEmpty, "\(format): Cancelling leaves nothing behind: \(rawNames(halfway.path))")
      try check(fm.contentsOfDirectory(atPath: large.path).count == 40, "\(format): Cancelling keeps the source")
      _ = try hdiutil(["detach", "-quiet", disk.path])
      mounted.removeAll { $0 == disk.path }
    }
    print("PASS: \(count) external disk assertions on ExFAT, FAT32 and HFS+ images.")
  }

  static func hdiutil(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: arguments.joined(separator: " ")]) }
  }
  static func isMountPoint(_ path: String) -> Bool {
    var folder = stat(), parent = stat()
    return stat(path, &folder) == 0 && stat(path + "/..", &parent) == 0
      && (folder.st_dev != parent.st_dev || folder.st_ino == parent.st_ino)
  }
  /// FileManager hides ._ files, which are exactly what must not be left behind.
  static func rawNames(_ folder: String) throws -> [String] {
    guard let stream = opendir(folder) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { closedir(stream) }
    var names: [String] = []
    while let entry = readdir(stream) {
      let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
      if name != "." && name != ".." { names.append(name) }
    }
    return names
  }
}
