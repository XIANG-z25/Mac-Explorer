import Foundation

@main struct GroupingChecks {
  static func main() throws {
    var checks = 0
    func expect(_ value: Bool, _ message: String) throws {
      guard value else { throw NSError(domain: "GroupingChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }; checks += 1
    }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!; calendar.firstWeekday = 2
    let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 14))!
    func date(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: now)! }
    func entry(_ name: String, _ modified: Date?, folder: Bool = false) -> FileEntry {
      FileEntry(url: URL(fileURLWithPath: "/fixture/" + name), name: name, isDirectory: folder, isSymbolicLink: false, isPackage: false, size: 1, modified: modified, isHidden: false, created: date(-90))
    }
    let input = [entry("old-folder", date(-100), folder: true), entry("file10.txt", now), entry("file2.txt", now), entry("yesterday.txt", date(-1)), entry("week.txt", date(-3)), entry("last-week.txt", date(-10)), entry("month.txt", date(-20)), entry("last-month.txt", date(-35)), entry("older.txt", date(-100)), entry("future.txt", date(2)), entry("unknown.txt", nil)]
    for sort in EntrySort.allCases { for ascending in [true, false] {
      let ordered = EntryQuery.apply(input, showHidden: false, query: "", sort: sort, ascending: ascending)
      for newest in [true, false] {
        let groups = EntryGrouping.apply(ordered, mode: .modified, newestFirst: newest, now: now, calendar: calendar)
        try expect(groups.first?.id == "folders", "Folders are pinned in every sort direction")
        try expect(groups.last?.id == "unknown", "Unknown dates are always last")
        try expect(groups.flatMap(\.entries).count == input.count, "Grouping preserves every entry")
        try expect(Set(groups.flatMap(\.entries).map(\.id)).count == input.count, "Grouping never duplicates entries")
        for group in groups { try expect(group.entries == ordered.filter { candidate in group.entries.contains { $0.id == candidate.id } }, "Group order retains the independent file sort") }
      }
    } }
    let groups = EntryGrouping.apply(input, mode: .modified, now: now, calendar: calendar)
    try expect(groups.map(\.id) == ["folders", "future", "today", "yesterday", "week", "last-week", "month", "last-month", "older", "unknown"], "Date intervals have no overlaps or gaps")
    try expect(EntryGrouping.apply(input, mode: .none).isEmpty, "None produces no artificial groups")
    try expect(EntryGrouping.apply([], mode: .modified).isEmpty, "Empty directories produce no empty headers")
    let inline = EntryGrouping.apply(input, mode: .modified, foldersFirst: false, now: now, calendar: calendar)
    try expect(!inline.contains { $0.id == "folders" } && inline.first { $0.id == "older" }?.entries.contains { $0.isDirectory } == true, "Unpinned folders use their actual modified date")
    try expect(EntryGrouping.apply(input, mode: .created, now: now, calendar: calendar).map(\.id) == ["folders", "older"], "Created grouping reads creation dates")
    let kinds = [entry("a.txt", now), entry("b.jpg", now), entry("c.zip", now)]
    let forward = EntryGrouping.apply(kinds, mode: .kind, newestFirst: false)
    let backward = EntryGrouping.apply(kinds, mode: .kind, newestFirst: true)
    try expect(forward.map(\.id) == backward.reversed().map(\.id), "Type group direction agrees with ascending and descending menus")
    var pacific = calendar; pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let dstNow = pacific.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!
    let previous = pacific.date(byAdding: .day, value: -1, to: dstNow)!
    let dst = EntryGrouping.apply([entry("today", dstNow), entry("previous", previous)], mode: .modified, now: dstNow, calendar: pacific)
    try expect(dst.map(\.id) == ["today", "yesterday"], "DST uses calendar days instead of 24-hour arithmetic")
    let midnight = calendar.startOfDay(for: now)
    try expect(EntryGrouping.apply([entry("boundary", midnight)], mode: .modified, now: now, calendar: calendar).first?.id == "today", "Midnight belongs to today")
    let large = (0..<10000).map { entry("file-\($0).txt", date(-($0 % 100))) }
    let started = Date()
    let sorted = EntryQuery.apply(large, showHidden: false, query: "", sort: .modified, ascending: false)
    let largeGroups = EntryGrouping.apply(sorted, mode: .modified, now: now, calendar: calendar)
    try expect(largeGroups.flatMap(\.entries).count == 10000, "10,000 entries retain complete grouped content")
    let elapsed = Date().timeIntervalSince(started) * 1000

    // Equal sort keys fall back to the name, then the full path, in both directions.
    let twins = [entry("b.txt", now), entry("a.txt", now), FileEntry(url: URL(fileURLWithPath: "/other/a.txt"), name: "a.txt", isDirectory: false, isSymbolicLink: false, isPackage: false, size: 1, modified: now, isHidden: false, created: date(-90)), entry("dir", now, folder: true)]
    for sort in EntrySort.allCases {
      let up = EntryQuery.apply(twins, showHidden: false, query: "", sort: sort, ascending: true).map(\.id)
      let down = EntryQuery.apply(twins, showHidden: false, query: "", sort: sort, ascending: false).map(\.id)
      try expect(up == ["/fixture/dir", "/fixture/a.txt", "/other/a.txt", "/fixture/b.txt"], "Ties order by name then path when sorting by \(sort.rawValue)")
      try expect(down == ["/fixture/dir", "/fixture/b.txt", "/other/a.txt", "/fixture/a.txt"], "Descending \(sort.rawValue) reverses files and keeps folders first")
    }
    try expect(EntryQuery.apply([entry("file10.txt", now), entry("File2.txt", now)], showHidden: false, query: "", sort: .name, ascending: true).map(\.name) == ["File2.txt", "file10.txt"], "Names compare numerically and ignore case")

    // Kind used to translate every catalog name per entry: 20,000 entries took seconds.
    let extensions = ["txt", "jpg", "pdf", "zip", "swift", "", "mov", "heic"]
    var many: [FileEntry] = []
    for index in 0..<20_000 {
      let ext = extensions[index % extensions.count]
      let name = "item-\((index * 7919) % 20_000)" + (ext.isEmpty ? "" : "." + ext)
      many.append(entry(name, date(-(index % 50)), folder: index % 97 == 0))
    }
    var timings: [String] = []
    for (label, run) in [("kind sort", { _ = EntryQuery.apply(many, showHidden: false, query: "", sort: .kind, ascending: true) }), ("name sort", { _ = EntryQuery.apply(many, showHidden: false, query: "", sort: .name, ascending: false) }), ("kind groups", { _ = EntryGrouping.apply(many, mode: .kind) }), ("date groups", { _ = EntryGrouping.apply(many, mode: .modified, now: now, calendar: calendar) })] as [(String, () -> Void)] {
      let begin = Date(); run(); let seconds = Date().timeIntervalSince(begin)
      timings.append("\(label) \(Int(seconds * 1000)) ms")
      try expect(seconds < 2, "20,000 entries: \(label) finishes within 2 s (took \(Int(seconds * 1000)) ms)")
    }
    let kindSorted = EntryQuery.apply(many, showHidden: false, query: "", sort: .kind, ascending: true).filter { !$0.isDirectory }
    try expect(zip(kindSorted, kindSorted.dropFirst()).allSatisfy { pair in pair.0.kind.compare(pair.1.kind, options: [.numeric, .caseInsensitive, .diacriticInsensitive], locale: NativeLanguage.formatLocale) != .orderedDescending }, "Kind sort keeps kinds in order")
    let kindGroups = EntryGrouping.apply(many, mode: .kind)
    try expect(kindGroups.flatMap(\.entries).count == many.count && kindGroups.allSatisfy { group in group.id == "folders" || group.entries.allSatisfy { "kind:" + $0.kind == group.id && $0.kind == group.title } }, "Kind groups hold exactly their own kind under its title")

    // Folders larger than one read batch keep every entry exactly once.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("grouping-read-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for index in 0..<5_000 { FileManager.default.createFile(atPath: folder.appendingPathComponent("f\(index).txt").path, contents: nil) }
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("dangling"), withDestinationURL: folder.appendingPathComponent("missing"))
    let snapshot = try DirectoryReader.read(folder)
    try expect(snapshot.entries.count == 5_002 && snapshot.skippedCount == 0, "Parallel read returns all 5,002 items")
    try expect(Set(snapshot.entries.map(\.id)).count == 5_002 && snapshot.entries.allSatisfy { $0.id == $0.url.path && $0.url.deletingLastPathComponent().path == folder.path }, "Each item appears once with its own path")
    try expect(snapshot.entries.first { $0.name == "sub" }?.isDirectory == true && snapshot.entries.first { $0.name == "dangling" }.map { $0.isSymbolicLink && !$0.isDirectory } == true, "Folders and dangling links keep their kinds")
    print("GroupingChecks: \(checks) assertions passed; sort and group 10,000 entries: \(elapsed) ms; \(timings.joined(separator: ", ")); read 5,002 items: \(Int(snapshot.elapsedMilliseconds)) ms")
  }
}
