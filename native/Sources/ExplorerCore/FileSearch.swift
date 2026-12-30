import Foundation

public struct FileSearchResult: Sendable {
  public let entries: [FileEntry]
  public let truncated: Bool
  public let skipped: Int
  /// Contents were asked for in a folder Spotlight has not indexed.
  public var contentsUnavailable = false
}
public enum FileSearchMode: String, Sendable {
  case text, wildcard, regex
}

public enum FileSearchScope: String, CaseIterable, Sendable { case folder, descendants }
public enum FileSearchKind: String, CaseIterable, Sendable { case any, file, folder, image, video, audio, document, archive }
public enum FileSearchDate: String, CaseIterable, Sendable { case any, today, week, month }
public enum FileSearchSize: String, CaseIterable, Sendable { case any, empty, small, medium, large }

public struct FileSearchFilters: Equatable, Sendable {
  public var scope: FileSearchScope
  public var kind: FileSearchKind
  public var date: FileSearchDate
  public var size: FileSearchSize
  public var tag: String
  /// Free text also matches file contents where Spotlight has indexed the folder.
  public var contents: Bool

  public init(scope: FileSearchScope = .descendants, kind: FileSearchKind = .any, date: FileSearchDate = .any, size: FileSearchSize = .any, tag: String = "", contents: Bool = true) {
    self.scope = scope; self.kind = kind; self.date = date; self.size = size; self.tag = tag.trimmingCharacters(in: .whitespacesAndNewlines); self.contents = contents
  }

  /// The contents option is a search preference, not a filter that narrows results.
  public var isDefault: Bool { self == FileSearchFilters(contents: contents) }
  public var propertyList: [String: String] { ["scope": scope.rawValue, "kind": kind.rawValue, "date": date.rawValue, "size": size.rawValue, "tag": tag, "contents": contents ? "1" : "0"] }
  public init(propertyList: Any?) {
    let values = propertyList as? [String: String] ?? [:]
    self.init(scope: FileSearchScope(rawValue: values["scope"] ?? "") ?? .descendants,
              kind: FileSearchKind(rawValue: values["kind"] ?? "") ?? .any,
              date: FileSearchDate(rawValue: values["date"] ?? "") ?? .any,
              size: FileSearchSize(rawValue: values["size"] ?? "") ?? .any,
              tag: values["tag"] ?? "",
              contents: values["contents"] != "0")
  }

  public func matches(_ entry: FileEntry, now: Date = Date()) -> Bool {
    guard Self.kind(kind, matches: entry), matchesDate(entry, now: now), matchesSize(entry) else { return false }
    return tag.isEmpty || FinderTags.matches(entry.url, query: tag)
  }

  static func kind(_ kind: FileSearchKind, matches entry: FileEntry) -> Bool {
    switch kind {
    case .any: return true
    case .file: return !entry.isDirectory
    case .folder: return entry.isDirectory && !entry.isPackage
    case .image: return ["png", "jpg", "jpeg", "heic", "gif", "webp", "tif", "tiff", "bmp", "svg"].contains(entry.url.pathExtension.lowercased())
    case .video: return ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(entry.url.pathExtension.lowercased())
    case .audio: return ["mp3", "m4a", "aac", "wav", "flac", "aif", "aiff", "ogg", "opus", "wma", "alac"].contains(entry.url.pathExtension.lowercased())
    case .document: return ["pdf", "txt", "md", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "pages", "numbers", "key"].contains(entry.url.pathExtension.lowercased())
    case .archive: return ["zip", "zipx", "7z", "rar", "tar", "tgz", "tbz", "tbz2", "txz", "gz", "bz2", "xz"].contains(entry.url.pathExtension.lowercased())
    }
  }

  func dateRange(now: Date) -> SearchQuery.DateRange? {
    let calendar = Calendar.current
    switch date {
    case .any: return nil
    case .today:
      let day = calendar.dateInterval(of: .day, for: now)
      return SearchQuery.DateRange(lower: day?.start, upper: day?.end)
    case .week: return SearchQuery.DateRange(lower: calendar.date(byAdding: .day, value: -7, to: now), upper: nil)
    case .month: return SearchQuery.DateRange(lower: calendar.date(byAdding: .day, value: -30, to: now), upper: nil)
    }
  }

  var sizeRange: SearchQuery.SizeRange? {
    let megabyte: Int64 = 1024 * 1024
    switch size {
    case .any: return nil
    case .empty: return SearchQuery.SizeRange(lower: 0, upper: 0)
    case .small: return SearchQuery.SizeRange(lower: 1, upper: 10 * megabyte - 1)
    case .medium: return SearchQuery.SizeRange(lower: 10 * megabyte, upper: 100 * megabyte - 1)
    case .large: return SearchQuery.SizeRange(lower: 100 * megabyte, upper: nil)
    }
  }

  private func matchesDate(_ entry: FileEntry, now: Date) -> Bool {
    guard let range = dateRange(now: now) else { return true }
    guard let value = entry.modified else { return false }
    return range.contains(value)
  }

  private func matchesSize(_ entry: FileEntry) -> Bool {
    guard let range = sizeRange else { return true }
    return !entry.isDirectory && range.contains(entry.size)
  }
}

public enum FileSearch {
  private static func read(_ folders: [URL]) -> [Result<DirectorySnapshot, Error>] {
    if folders.count == 1 { return [Result { try DirectoryReader.read(folders[0]) }] }
    var results = [Result<DirectorySnapshot, Error>?](repeating: nil, count: folders.count)
    results.withUnsafeMutableBufferPointer { storage in
      // Each iteration writes only its own position.
      let results = storage
      DispatchQueue.concurrentPerform(iterations: folders.count) { index in results[index] = Result { try DirectoryReader.read(folders[index]) } }
    }
    return results.map { $0! }
  }

  /// Nil when the text needs full Unicode comparison.
  private static func asciiLowercased(_ text: String) -> [UInt8]? {
    text.utf8.allSatisfy { $0 >= 32 && $0 < 127 } ? text.utf8.map { $0 | (65...90 ~= $0 ? 32 : 0) } : nil
  }
  private static func asciiContains(_ name: String, _ text: [UInt8]) -> Bool? {
    name.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
      guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
      guard bytes.count >= text.count else { return false }
      return (0...bytes.count - text.count).contains { start in
        text.indices.allSatisfy { bytes[start + $0] | (65...90 ~= bytes[start + $0] ? 32 : 0) == text[$0] }
      }
    } ?? nil
  }

  /// Reads folders for names and properties; where Spotlight has indexed the folder it also
  /// finds contents and matches beyond the reading limit. `spotlight: false` reads only.
  public static func search(in directory: URL, query: String, showHidden: Bool, mode: FileSearchMode = .text, filters: FileSearchFilters = .init(),
                            now: Date = Date(), spotlight: Bool = true) throws -> FileSearchResult {
    let parsed = SearchQuery.parse(query, now: now)
    let text = parsed.text
    let matchAll = text.isEmpty
    let expression: NSRegularExpression?
    if mode == .text || matchAll { expression = nil } else {
      let pattern = mode == .wildcard
        ? "\\A" + text.map { $0 == "*" ? ".*" : $0 == "?" ? "." : NSRegularExpression.escapedPattern(for: String($0)) }.joined() + "\\z"
        : text
      do { expression = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
      catch { throw NSError(domain: "FileSearch", code: 1, userInfo: [NSLocalizedDescriptionKey: NL("正则表达式无效")]) }
    }
    let plain = expression == nil ? asciiLowercased(text) : nil
    func nameMatches(_ name: String) throws -> Bool {
      if matchAll { return true }
      if let plain, let found = asciiContains(name, plain) { return found }
      guard let expression else { return name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
      var found = false, timedOut = false
      let started = ProcessInfo.processInfo.systemUptime
      expression.enumerateMatches(in: name, options: .reportProgress, range: NSRange(name.startIndex..., in: name)) { result, _, stop in
        if Task.isCancelled || ProcessInfo.processInfo.systemUptime - started > 0.05 {
          timedOut = true; stop.pointee = true
        } else if result != nil { found = true; stop.pointee = true }
      }
      try Task.checkCancellation()
      if timedOut { throw NSError(domain: "FileSearch", code: 2, userInfo: [NSLocalizedDescriptionKey: NL("搜索表达式过于复杂")]) }
      return found
    }
    func accepts(_ entry: FileEntry) -> Bool { filters.matches(entry, now: now) && parsed.matches(entry) }

    var matches: [FileEntry] = []
    var found = Set<String>()
    var visited = 0, skipped = 0
    // Contents cannot be read from folder listings; such searches use the index only.
    if parsed.contents.isEmpty {
      var queue = [directory], cursor = 0
      // The next folders are read together but examined in queue order, so the results
      // and the point where a limit cuts them off do not depend on timing.
      var ahead: [Result<DirectorySnapshot, Error>] = [], firstAhead = 0
      while cursor < queue.count && visited < 30_000 && matches.count < 1_000 {
        try Task.checkCancellation()
        if cursor - firstAhead == ahead.count {
          firstAhead = cursor
          ahead = read(Array(queue[cursor..<min(queue.count, cursor + 8)]))
        }
        let loaded = ahead[cursor - firstAhead]; cursor += 1
        let snapshot: DirectorySnapshot
        do { snapshot = try loaded.get() }
        catch is CancellationError { throw CancellationError() }
        catch { if cursor == 1 { throw error }; skipped += 1; continue }
        skipped += snapshot.skippedCount
        for entry in snapshot.entries where showHidden || !entry.isHidden {
          try Task.checkCancellation(); visited += 1
          if try nameMatches(entry.name), accepts(entry) { matches.append(entry); found.insert(entry.url.standardizedFileURL.path) }
          if filters.scope == .descendants && entry.isDirectory && !entry.isSymbolicLink && !entry.isPackage { queue.append(entry.url) }
          if visited >= 30_000 || matches.count >= 1_000 { break }
        }
      }
    }
    var truncated = visited >= 30_000 || matches.count >= 1_000
    var contentsUnavailable = false
    if spotlight, matches.count < 1_000, let plan = SpotlightSearch.plan(parsed, mode: mode, filters: filters, now: now) {
      try Task.checkCancellation()
      let scope = directory.resolvingSymlinksInPath().standardizedFileURL
      let hits = SpotlightSearch.run(plan.predicate, in: scope, limit: 2_000)
      try Task.checkCancellation()
      var reachable: [String: Bool] = [:]
      // Same reach as reading folders: no hidden folders unless shown, no packages or links.
      func reachableFolder(_ url: URL) -> Bool {
        if url.path == scope.path { return true }
        guard url.path.count > scope.path.count else { return false }
        if let known = reachable[url.path] { return known }
        let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey, .isSymbolicLinkKey])
        let visible = showHidden || !(url.lastPathComponent.hasPrefix(".") || values?.isHidden == true)
        let result = visible && values?.isPackage != true && values?.isSymbolicLink != true && reachableFolder(url.deletingLastPathComponent())
        reachable[url.path] = result
        return result
      }
      for path in hits?.paths ?? [] where matches.count < 1_000 {
        try Task.checkCancellation()
        guard path.hasPrefix(scope.path + "/") else { continue }
        let components = path.dropFirst(scope.path.count + 1).split(separator: "/").map(String.init)
        guard !components.isEmpty, filters.scope == .descendants || components.count == 1 else { continue }
        let displayParent = components.dropLast().reduce(directory) { $0.appendingPathComponent($1, isDirectory: true) }
        let display = displayParent.appendingPathComponent(components.last!).standardizedFileURL.path
        guard !found.contains(display), reachableFolder(URL(fileURLWithPath: path).deletingLastPathComponent()),
              let entry = DirectoryReader.entry(at: URL(fileURLWithPath: path), displayParent: displayParent),
              showHidden || !entry.isHidden, accepts(entry) else { continue }
        // A name that does not match came from its contents.
        guard try plan.textInContents || nameMatches(entry.name) else { continue }
        matches.append(entry); found.insert(display)
      }
      // The index covered this folder, so the reading limit cut nothing off. No hits from
      // an indexed folder means nothing matched beyond the limit either.
      if let hits, !hits.paths.isEmpty || (truncated && SpotlightSearch.isIndexed(scope)) {
        truncated = hits.truncated || matches.count >= 1_000
      }
      if !parsed.contents.isEmpty, hits?.paths.isEmpty != false { contentsUnavailable = !SpotlightSearch.isIndexed(scope) }
    } else if !parsed.contents.isEmpty {
      contentsUnavailable = true
    }
    var result = FileSearchResult(entries: matches, truncated: truncated, skipped: skipped)
    result.contentsUnavailable = contentsUnavailable
    return result
  }
}
