import Foundation

/// Windows-style property search in the search box: `大小:>1GB 修改日期:本周 类型:图片 内容:预算`.
/// Only known keys are parsed; unknown keys and values that do not parse stay plain text,
/// so a name that contains a colon still searches as before.
public struct SearchQuery: Equatable, Sendable {
  /// Inclusive byte bounds.
  public struct SizeRange: Equatable, Sendable {
    public var lower: Int64?
    public var upper: Int64?
    public func contains(_ value: Int64) -> Bool { (lower.map { value >= $0 } ?? true) && (upper.map { value <= $0 } ?? true) }
  }
  /// Lower bound inclusive, upper bound exclusive.
  public struct DateRange: Equatable, Sendable {
    public var lower: Date?
    public var upper: Date?
    public func contains(_ value: Date) -> Bool { (lower.map { value >= $0 } ?? true) && (upper.map { value < $0 } ?? true) }
  }

  /// Free text: matched against names, and against contents where Spotlight can.
  public var text = ""
  public var names: [String] = []
  /// Spotlight-only; folders that are not indexed cannot be searched by content.
  public var contents: [String] = []
  public var extensions: [String] = []
  /// Any of these kinds.
  public var kinds: [FileSearchKind] = []
  public var sizes: [SizeRange] = []
  public var dates: [DateRange] = []
  public var tags: [String] = []

  public init() {}

  public var hasProperties: Bool {
    !names.isEmpty || !contents.isEmpty || !extensions.isEmpty || !kinds.isEmpty || !sizes.isEmpty || !dates.isEmpty || !tags.isEmpty
  }
  public var isEmpty: Bool { text.isEmpty && !hasProperties }

  /// Every property except free text and contents.
  public func matches(_ entry: FileEntry) -> Bool {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    guard names.allSatisfy({ entry.name.range(of: $0, options: options) != nil }) else { return false }
    if !extensions.isEmpty, !extensions.contains(entry.url.pathExtension.lowercased()) { return false }
    if !kinds.isEmpty, !kinds.contains(where: { FileSearchFilters.kind($0, matches: entry) }) { return false }
    if !sizes.isEmpty, entry.isDirectory || !sizes.allSatisfy({ $0.contains(entry.size) }) { return false }
    if !dates.isEmpty {
      guard let modified = entry.modified, dates.allSatisfy({ $0.contains(modified) }) else { return false }
    }
    return tags.allSatisfy { FinderTags.matches(entry.url, query: $0) }
  }

  enum Key { case name, content, size, modified, kind, ext, tag }
  static let keys: [String: Key] = [
    "名称": .name, "名稱": .name, "文件名": .name, "檔名": .name, "name": .name, "filename": .name,
    "内容": .content, "內容": .content, "content": .content, "contents": .content,
    "大小": .size, "size": .size,
    "修改日期": .modified, "日期": .modified, "datemodified": .modified, "modified": .modified, "date": .modified,
    "类型": .kind, "類型": .kind, "种类": .kind, "種類": .kind, "kind": .kind, "type": .kind,
    "扩展名": .ext, "擴展名": .ext, "副檔名": .ext, "ext": .ext, "extension": .ext, "fileext": .ext,
    "标记": .tag, "標記": .tag, "标签": .tag, "標籤": .tag, "tag": .tag, "tags": .tag,
  ]

  public static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> SearchQuery {
    var query = SearchQuery()
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokens = tokenize(trimmed)
    var plain: [String] = []
    var parsedAny = false
    var index = 0
    while index < tokens.count {
      let token = tokens[index]; index += 1
      guard !token.quoted, let colon = token.text.firstIndex(where: { $0 == ":" || $0 == "：" }),
            let key = keys[token.text[..<colon].lowercased()] else { plain.append(token.text); continue }
      var value = String(token.text[token.text.index(after: colon)...])
      var original = token.text
      // "大小: >1GB" — the value may follow the key after a space.
      if value.isEmpty, index < tokens.count { value = tokens[index].text; original += " " + tokens[index].text; index += 1 }
      let trimmedValue = value.trimmingCharacters(in: .whitespaces)
      var applied = !trimmedValue.isEmpty
      if applied {
        switch key {
        case .name: query.names.append(trimmedValue)
        case .content: query.contents.append(trimmedValue)
        case .tag: query.tags.append(trimmedValue)
        case .ext:
          let values = list(trimmedValue).map { value -> String in
            var item = value.lowercased()
            if item.hasPrefix("*") { item.removeFirst() }
            if item.hasPrefix(".") { item.removeFirst() }
            return item
          }.filter { !$0.isEmpty }
          if values.isEmpty { applied = false } else { query.extensions += values }
        case .kind:
          let values = list(trimmedValue).map { kindNames[$0.lowercased()] }
          if values.isEmpty || values.contains(nil) { applied = false } else { query.kinds += values.compactMap { $0 } }
        case .size:
          if let range = sizeRange(trimmedValue) { query.sizes.append(range) } else { applied = false }
        case .modified:
          if let range = dateRange(trimmedValue, now: now, calendar: calendar) { query.dates.append(range) } else { applied = false }
        }
      }
      if applied { parsedAny = true } else { plain.append(original) }
    }
    // Without any property the text is exactly what was typed, as before.
    query.text = parsedAny ? plain.joined(separator: " ") : trimmed
    return query
  }

  // MARK: Tokens

  struct Token { var text: String; var raw: String; var quoted: Bool }  // raw keeps the quotes

  /// Splits on whitespace outside quotes; quotes are removed from `text`.
  static func tokenize(_ value: String) -> [Token] {
    var tokens: [Token] = []
    var text = "", raw = "", quoted = false, inQuote = false, closing: Character = "\""
    func flush() {
      if !raw.isEmpty { tokens.append(Token(text: text, raw: raw, quoted: quoted)) }
      text = ""; raw = ""; quoted = false
    }
    for character in value {
      if inQuote {
        raw.append(character)
        if character == closing { inQuote = false } else { text.append(character) }
      } else if character == "\"" || character == "“" || character == "「" {
        if raw.isEmpty { quoted = true }
        closing = character == "“" ? "”" : character == "「" ? "」" : "\""
        inQuote = true; raw.append(character)
      } else if character.isWhitespace {
        flush()
      } else {
        text.append(character); raw.append(character)
      }
    }
    flush()
    return tokens
  }

  static func list(_ value: String) -> [String] {
    value.split(whereSeparator: { ",;|，；、".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  // MARK: Values

  static let kindNames: [String: FileSearchKind] = [
    "文件夹": .folder, "資料夾": .folder, "文件夾": .folder, "目录": .folder, "目錄": .folder, "folder": .folder, "folders": .folder, "directory": .folder,
    "文件": .file, "檔案": .file, "file": .file, "files": .file,
    "图片": .image, "圖片": .image, "图像": .image, "圖像": .image, "照片": .image, "picture": .image, "pictures": .image, "image": .image, "images": .image, "photo": .image, "photos": .image,
    "视频": .video, "視頻": .video, "影片": .video, "电影": .video, "電影": .video, "video": .video, "videos": .video, "movie": .video, "movies": .video,
    "音乐": .audio, "音樂": .audio, "音频": .audio, "音訊": .audio, "歌曲": .audio, "music": .audio, "audio": .audio, "song": .audio, "songs": .audio,
    "文档": .document, "文檔": .document, "document": .document, "documents": .document, "doc": .document, "docs": .document,
    "压缩文件": .archive, "压缩包": .archive, "压缩": .archive, "壓縮檔": .archive, "壓縮": .archive, "archive": .archive, "archives": .archive, "zip": .archive,
  ]

  private static let kilobyte: Int64 = 1024
  /// Windows size names: 空 0, 微小 < 16 KB, 小 < 1 MB, 中 < 128 MB, 大 < 1 GB, 巨大 < 4 GB, 特大 ≥ 4 GB.
  private static let sizeNames: [String: SizeRange] = {
    let kb = kilobyte, mb = kb * 1024, gb = mb * 1024
    let ranges: [([String], SizeRange)] = [
      (["空", "empty"], SizeRange(lower: 0, upper: 0)),
      (["微小", "tiny"], SizeRange(lower: 0, upper: 16 * kb - 1)),
      (["小", "small"], SizeRange(lower: 16 * kb, upper: mb - 1)),
      (["中", "medium"], SizeRange(lower: mb, upper: 128 * mb - 1)),
      (["大", "large"], SizeRange(lower: 128 * mb, upper: gb - 1)),
      (["巨大", "huge"], SizeRange(lower: gb, upper: 4 * gb - 1)),
      (["特大", "极大", "極大", "gigantic"], SizeRange(lower: 4 * gb, upper: nil)),
    ]
    var result: [String: SizeRange] = [:]
    for (names, range) in ranges { for name in names { result[name] = range } }
    return result
  }()

  static func sizeRange(_ value: String) -> SizeRange? {
    let value = value.lowercased().replacingOccurrences(of: " ", with: "")
    if let named = sizeNames[value] { return named }
    if let separator = value.range(of: "..") {
      guard let lower = bytes(String(value[..<separator.lowerBound])), let upper = bytes(String(value[separator.upperBound...])), lower <= upper else { return nil }
      return SizeRange(lower: lower, upper: upper)
    }
    let (operation, rest) = comparison(value)
    guard let amount = bytes(rest) else { return nil }
    switch operation {
    case ">": return amount == .max ? nil : SizeRange(lower: amount + 1, upper: nil)
    case ">=": return SizeRange(lower: amount, upper: nil)
    case "<": return amount == 0 ? nil : SizeRange(lower: nil, upper: amount - 1)
    case "<=": return SizeRange(lower: nil, upper: amount)
    default: return SizeRange(lower: amount, upper: amount)
    }
  }

  static func comparison(_ value: String) -> (String, String) {
    for operation in [">=", "<=", "＞＝", "＜＝", ">", "<", "＞", "＜", "="] where value.hasPrefix(operation) {
      let normalized = operation.replacingOccurrences(of: "＞", with: ">").replacingOccurrences(of: "＜", with: "<").replacingOccurrences(of: "＝", with: "=")
      return (normalized, String(value.dropFirst(operation.count)))
    }
    return ("", value)
  }

  /// "1.5GB", "500 mb", "12k", "2048" (bytes). Units are binary, as in Windows.
  static func bytes(_ value: String) -> Int64? {
    let units: [(String, Int64)] = [("tb", 1 << 40), ("t", 1 << 40), ("gb", 1 << 30), ("g", 1 << 30), ("mb", 1 << 20), ("m", 1 << 20),
      ("kb", 1 << 10), ("k", 1 << 10), ("字节", 1), ("bytes", 1), ("b", 1)]
    var number = value.lowercased(), scale: Int64 = 1
    for (unit, factor) in units where number.hasSuffix(unit) { number.removeLast(unit.count); scale = factor; break }
    guard !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let amount = Double(number), amount >= 0 else { return nil }
    let result = (amount * Double(scale)).rounded()
    return result < Double(Int64.max) ? Int64(result) : nil
  }

  static func dateRange(_ value: String, now: Date, calendar: Calendar) -> DateRange? {
    let value = value.lowercased().replacingOccurrences(of: " ", with: "")
    if let separator = value.range(of: "..") {
      guard let lower = period(String(value[..<separator.lowerBound]), now: now, calendar: calendar),
            let upper = period(String(value[separator.upperBound...]), now: now, calendar: calendar), lower.start < upper.end else { return nil }
      return DateRange(lower: lower.start, upper: upper.end)
    }
    let (operation, rest) = comparison(value)
    guard let base = period(rest, now: now, calendar: calendar) else { return nil }
    switch operation {
    case ">": return DateRange(lower: base.end, upper: nil)
    case ">=": return DateRange(lower: base.start, upper: nil)
    case "<": return DateRange(lower: nil, upper: base.start)
    case "<=": return DateRange(lower: nil, upper: base.end)
    default: return DateRange(lower: base.start, upper: base.end)
    }
  }

  /// A named period ("本周", "lastmonth") or a calendar date, month or year.
  static func period(_ value: String, now: Date, calendar: Calendar) -> DateInterval? {
    func shifted(_ component: Calendar.Component, by offset: Int) -> DateInterval? {
      guard let date = calendar.date(byAdding: component, value: offset, to: now) else { return nil }
      return calendar.dateInterval(of: component, for: date)
    }
    switch value {
    case "今天", "today": return shifted(.day, by: 0)
    case "昨天", "yesterday": return shifted(.day, by: -1)
    case "本周", "本週", "这周", "這週", "thisweek": return shifted(.weekOfYear, by: 0)
    case "上周", "上週", "lastweek": return shifted(.weekOfYear, by: -1)
    case "本月", "这个月", "thismonth": return shifted(.month, by: 0)
    case "上月", "上个月", "上個月", "lastmonth": return shifted(.month, by: -1)
    case "今年", "thisyear": return shifted(.year, by: 0)
    case "去年", "lastyear": return shifted(.year, by: -1)
    default: break
    }
    // 2024-03-05, 2024/3/5, 2024.3.5, 2024年3月5日, 2024-03, 2024
    let parts = value.replacingOccurrences(of: "日", with: "").split(whereSeparator: { "-/.年月".contains($0) }).map(String.init)
    guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
          let year = Int(parts[0]), parts[0].count == 4 else { return nil }
    var components = DateComponents(year: year, month: parts.count > 1 ? Int(parts[1]) : 1, day: parts.count > 2 ? Int(parts[2]) : 1)
    components.calendar = calendar
    guard components.isValidDate, let start = calendar.date(from: components) else { return nil }
    return calendar.dateInterval(of: parts.count == 3 ? .day : parts.count == 2 ? .month : .year, for: start)
  }
}
