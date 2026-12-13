import Foundation

public enum EntrySort: String, CaseIterable, Sendable {
  case name
  case modified
  case created
  case added
  case size
  case kind
}

public enum EntryQuery {
  public static func apply(
    _ entries: [FileEntry],
    showHidden: Bool,
    query: String,
    sort: EntrySort,
    ascending: Bool,
    foldersFirst: Bool = true
  ) -> [FileEntry] {
    let locale = NativeLanguage.formatLocale
    let textOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let nameOptions: String.CompareOptions = [.numeric, .caseInsensitive, .diacriticInsensitive]
    let visible = entries.filter { entry in
      (showHidden || !entry.isHidden)
        && (query.isEmpty || entry.name.range(of: query, options: textOptions, locale: locale) != nil)
    }
    guard visible.count > 1 else { return visible }
    // Sort positions over plain key arrays, not entries: moving or copying a FileEntry
    // retains every field it holds. Names are copied into Foundation strings once, on
    // first use; Foundation would otherwise convert a Swift string on every comparison.
    let collation = locale as NSLocale
    let directories = foldersFirst ? visible.map(\.isDirectory) : []
    let dates: [Date?]
    switch sort {
    case .modified: dates = visible.map(\.modified)
    case .created: dates = visible.map(\.created)
    case .added: dates = visible.map(\.added)
    default: dates = []
    }
    let sizes = sort == .size ? visible.map(\.size) : []
    let kinds = sort == .kind ? visible.map { NSString(string: $0.kind) } : []
    var names = [NSString?](repeating: nil, count: visible.count)
    func name(_ index: Int) -> NSString {
      if let known = names[index] { return known }
      let created = NSString(string: visible[index].name)
      names[index] = created
      return created
    }
    func compareNames(_ left: Int, _ right: Int) -> ComparisonResult {
      let leftName = name(left)
      return leftName.compare(name(right) as String, options: nameOptions, range: NSRange(location: 0, length: leftName.length), locale: collation)
    }
    var order = Array(visible.indices)
    order.sort { left, right in
      if foldersFirst && directories[left] != directories[right] { return directories[left] }

      var order: ComparisonResult
      switch sort {
      case .name:
        order = compareNames(left, right)
      case .modified, .created, .added:
        switch (dates[left], dates[right]) {
        case let (leftDate?, rightDate?): order = compare(leftDate, rightDate)
        case (nil, .some): order = .orderedAscending
        case (.some, nil): order = .orderedDescending
        case (nil, nil): order = .orderedSame
        }
      case .size:
        order = compare(sizes[left], sizes[right])
      case .kind:
        order = kinds[left].compare(kinds[right] as String, options: nameOptions, range: NSRange(location: 0, length: kinds[left].length), locale: collation)
      }
      if order == .orderedSame, sort != .name {
        order = compareNames(left, right)
      }
      if order == .orderedSame {
        order = visible[left].id.compare(visible[right].id, options: .literal)
      }
      return ascending ? order == .orderedAscending : order == .orderedDescending
    }
    return order.map { visible[$0] }
  }

  private static func compare<Value: Comparable>(_ left: Value, _ right: Value) -> ComparisonResult {
    if left < right { return .orderedAscending }
    if left > right { return .orderedDescending }
    return .orderedSame
  }
}
