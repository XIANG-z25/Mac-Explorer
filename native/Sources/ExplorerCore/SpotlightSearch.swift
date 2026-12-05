import Foundation
import CoreServices

/// Reads the system Spotlight index. Hits are candidates only: callers check every
/// property again on the file itself, so a stale index can add nothing that does not
/// match. File contents are the one criterion only the index can answer.
enum SpotlightSearch {
  struct Hits { let paths: [String]; let truncated: Bool }

  /// Synchronous; run away from the main thread. nil when the query cannot run.
  static func run(_ predicate: String, in scope: URL, limit: Int) -> Hits? {
    guard let query = MDQueryCreate(kCFAllocatorDefault, predicate as CFString, nil, nil) else { return nil }
    MDQuerySetSearchScope(query, [scope.path] as CFArray, 0)
    MDQuerySetMaxCount(query, CFIndex(limit))
    guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return nil }
    let count = MDQueryGetResultCount(query)
    var paths: [String] = []
    paths.reserveCapacity(count)
    for index in 0..<count {
      guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
      let item = unsafeBitCast(raw, to: MDItem.self)
      if let path = MDItemCopyAttribute(item, kMDItemPath) as? String { paths.append(path) }
    }
    return Hits(paths: paths, truncated: count >= limit)
  }

  /// Whether Spotlight knows anything under the folder (external, network and
  /// excluded locations are usually not indexed). A location without an index answers
  /// at once; a large indexed one such as the home folder gathers every item for
  /// seconds before reporting the first, so a query still gathering after `wait`
  /// counts as indexed.
  static func isIndexed(_ scope: URL, wait: TimeInterval = 0.5) -> Bool {
    // A bare "*" name never matches; every indexed item conforms to public.item.
    guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemContentTypeTree == \"public.item\"" as CFString, nil, nil) else { return false }
    MDQuerySetSearchScope(query, [scope.path] as CFArray, 0)
    MDQuerySetMaxCount(query, 1)
    // The query is used only on its own queue.
    let queue = DispatchQueue(label: "SpotlightSearch.isIndexed")
    MDQuerySetDispatchQueue(query, queue)
    guard queue.sync(execute: { MDQueryExecute(query, 0) }) else { return false }
    defer { queue.sync { MDQueryStop(query) } }
    let deadline = ProcessInfo.processInfo.systemUptime + wait
    while true {
      let (count, complete) = queue.sync { (MDQueryGetResultCount(query), MDQueryIsGatheringComplete(query)) }
      if count > 0 { return true }
      if complete { return false }
      if ProcessInfo.processInfo.systemUptime >= deadline { return true }
      usleep(5_000)
    }
  }

  /// A quoted query value; `*` and `?` stay wildcards only when asked.
  static func literal(_ value: String, wildcards: Bool = false) -> String {
    var result = ""
    for character in value {
      if character == "\\" || character == "\"" || (!wildcards && (character == "*" || character == "?")) { result.append("\\") }
      result.append(character)
    }
    return result
  }

  static func words(_ value: String) -> [String] {
    value.split(whereSeparator: { $0.isWhitespace }).map(String.init)
  }

  private static func time(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(identifier: "UTC")
    return "$time.iso(\(formatter.string(from: date)))"
  }

  private static func kindClause(_ kind: FileSearchKind) -> String? {
    switch kind {
    case .folder: return "kMDItemContentType == \"public.folder\""
    case .image: return "kMDItemContentTypeTree == \"public.image\""
    case .video: return "kMDItemContentTypeTree == \"public.movie\""
    case .audio: return "kMDItemContentTypeTree == \"public.audio\""
    case .archive: return "kMDItemContentTypeTree == \"public.archive\""
    case .any, .file, .document: return nil
    }
  }

  struct Plan: Equatable {
    let predicate: String
    /// The free text may have matched contents, not the name.
    let textInContents: Bool
  }

  /// The index query for a search, or nil when the index cannot narrow it (a regular
  /// expression, or nothing but a tag).
  static func plan(_ query: SearchQuery, mode: FileSearchMode, filters: FileSearchFilters, now: Date = Date()) -> Plan? {
    var clauses: [String] = []
    var textInContents = false
    if !query.text.isEmpty {
      var alternatives: [String] = []
      switch mode {
      case .text: alternatives.append("kMDItemFSName == \"*\(literal(query.text))*\"cd")
      case .wildcard: alternatives.append("kMDItemFSName == \"\(literal(query.text, wildcards: true))\"cd")
      case .regex: break
      }
      let terms = words(query.text)
      if mode == .text, filters.contents, !terms.isEmpty {
        alternatives.append("(" + terms.map { "kMDItemTextContent == \"\(literal($0))*\"cdw" }.joined(separator: " && ") + ")")
        textInContents = true
      }
      if alternatives.isEmpty { if query.contents.isEmpty { return nil } }
      else { clauses.append(alternatives.count == 1 ? alternatives[0] : "(" + alternatives.joined(separator: " || ") + ")") }
    }
    for name in query.names { clauses.append("kMDItemFSName == \"*\(literal(name))*\"cd") }
    for content in query.contents {
      clauses += words(content).map { "kMDItemTextContent == \"\(literal($0))*\"cdw" }
    }
    if !query.extensions.isEmpty {
      let names = query.extensions.map { "kMDItemFSName == \"*.\(literal($0))\"c" }
      clauses.append(names.count == 1 ? names[0] : "(" + names.joined(separator: " || ") + ")")
    }
    // Any of the typed kinds; the menu kind applies as well.
    let typed = query.kinds.map(kindClause)
    if !typed.isEmpty, !typed.contains(nil) {
      let values = typed.compactMap { $0 }
      clauses.append(values.count == 1 ? values[0] : "(" + values.joined(separator: " || ") + ")")
    }
    if let menu = kindClause(filters.kind) { clauses.append(menu) }
    var sizes = query.sizes, dates = query.dates
    if let size = filters.sizeRange { sizes.append(size) }
    if let date = filters.dateRange(now: now) { dates.append(date) }
    for size in sizes {
      if let lower = size.lower { clauses.append("kMDItemFSSize >= \(lower)") }
      if let upper = size.upper { clauses.append("kMDItemFSSize <= \(upper)") }
    }
    for date in dates {
      if let lower = date.lower { clauses.append("kMDItemFSContentChangeDate >= \(time(lower))") }
      if let upper = date.upper { clauses.append("kMDItemFSContentChangeDate < \(time(upper))") }
    }
    guard !clauses.isEmpty else { return nil }
    return Plan(predicate: clauses.joined(separator: " && "), textInContents: textInContents)
  }
}
