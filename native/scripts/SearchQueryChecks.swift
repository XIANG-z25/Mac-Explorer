import Foundation

@main
enum SearchQueryChecks {
  static func main() throws {
    var count = 0
    func check(_ value: Bool, _ title: String) throws {
      guard value else { throw NSError(domain: "SearchQueryChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: title]) }
      count += 1; print("PASS Search: " + title)
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.firstWeekday = 2
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 15))!
    func parse(_ value: String) -> SearchQuery { SearchQuery.parse(value, now: now, calendar: calendar) }
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d))! }
    let gb: Int64 = 1 << 30, mb: Int64 = 1 << 20

    // Parsing
    try check(parse("大小:>1GB").sizes == [.init(lower: gb + 1, upper: nil)] && parse("大小:>1GB").text.isEmpty, "大小:>1GB")
    try check(parse("size:>=1.5gb").sizes == [.init(lower: gb + gb / 2, upper: nil)], "English key, decimal amount and >=")
    let mixed = parse("report 大小:<500MB")
    try check(mixed.text == "report" && mixed.sizes == [.init(lower: nil, upper: 500 * mb - 1)], "Free text alongside a property")
    try check(parse("大小:10MB..20MB").sizes == [.init(lower: 10 * mb, upper: 20 * mb)], "Size range")
    try check(parse("大小:巨大").sizes == [.init(lower: gb, upper: 4 * gb - 1)] && parse("size:empty").sizes == [.init(lower: 0, upper: 0)], "Windows size names")
    try check(parse("大小: >1GB").sizes.count == 1 && parse("大小: >1GB").text.isEmpty, "A value may follow the key after a space")
    try check(parse("修改日期:今天").dates == [.init(lower: day(2026, 12, 4), upper: day(2026, 12, 5))], "修改日期:今天")
    try check(parse("datemodified:thisweek").dates == [.init(lower: day(2026, 11, 30), upper: day(2026, 12, 7))], "This week starts on the calendar's first weekday")
    try check(parse("修改日期:>2024-01-01").dates == [.init(lower: day(2024, 1, 2), upper: nil)], "After a date excludes that day")
    try check(parse("修改日期:<=2024/3/5").dates == [.init(lower: nil, upper: day(2024, 3, 6))], "Up to and including a date")
    try check(parse("date:2024-03").dates == [.init(lower: day(2024, 3, 1), upper: day(2024, 4, 1))] && parse("日期:2024年3月5日").dates.count == 1, "Month and Chinese date forms")
    try check(parse("修改日期:2024-01-01..2024-01-31").dates == [.init(lower: day(2024, 1, 1), upper: day(2024, 2, 1))], "Date range")
    try check(parse("类型:图片,视频").kinds == [.image, .video] && parse("kind:music").kinds == [.audio], "Kinds")
    try check(parse("扩展名:.PDF;docx").extensions == ["pdf", "docx"] && parse("ext:*.zip").extensions == ["zip"], "Extensions")
    try check(parse("名称:\"季度 报告\"").names == ["季度 报告"] && parse("内容:预算").contents == ["预算"], "Quoted names and contents")
    let traditional = parse("副檔名:pdf 類型:圖片 修改日期:本週")
    try check(traditional.extensions == ["pdf"] && traditional.kinds == [.image] && traditional.dates.count == 1, "Traditional Chinese keys")
    try check(parse("10:30 meeting").text == "10:30 meeting" && !parse("10:30 meeting").hasProperties, "Unknown keys stay text")
    try check(parse("  my \"file\"  ").text == "my \"file\"", "Plain text is unchanged without properties")
    try check(parse("大小:abc").text == "大小:abc" && parse("大小:abc").sizes.isEmpty, "An unreadable value stays text")
    try check(parse("\"大小:1\"").sizes.isEmpty && parse("\"大小:1\" 扩展名:txt").text == "大小:1", "A quoted token is text")

    // Spotlight query text
    let plain = SpotlightSearch.plan(parse("报告"), mode: .text, filters: FileSearchFilters(), now: now)
    try check(plain?.predicate == "(kMDItemFSName == \"*报告*\"cd || (kMDItemTextContent == \"报告*\"cdw))" && plain?.textInContents == true,
      "Free text searches names and contents")
    let namesOnly = SpotlightSearch.plan(parse("报告"), mode: .text, filters: FileSearchFilters(contents: false), now: now)
    try check(namesOnly?.predicate == "kMDItemFSName == \"*报告*\"cd" && namesOnly?.textInContents == false, "Contents can be turned off")
    try check(SpotlightSearch.plan(parse("^a.*"), mode: .regex, filters: FileSearchFilters(), now: now) == nil, "Regular expressions are not sent to the index")
    try check(SpotlightSearch.literal("a\"b*?\\") == "a\\\"b\\*\\?\\\\" && SpotlightSearch.literal("a*", wildcards: true) == "a*", "Query values are escaped")
    let props = SpotlightSearch.plan(parse("大小:>1GB 扩展名:mp4 类型:视频"), mode: .text, filters: FileSearchFilters(), now: now)?.predicate ?? ""
    try check(props.contains("kMDItemFSName == \"*.mp4\"c") && props.contains("kMDItemContentTypeTree == \"public.movie\"")
      && props.contains("kMDItemFSSize >= \(gb + 1)"), "Properties narrow the index query")
    let dated = SpotlightSearch.plan(parse("修改日期:今天"), mode: .text, filters: FileSearchFilters(), now: now)?.predicate ?? ""
    try check(dated == "kMDItemFSContentChangeDate >= $time.iso(2026-12-04T00:00:00Z) && kMDItemFSContentChangeDate < $time.iso(2026-12-05T00:00:00Z)", "Dates use UTC times")

    // Filters
    let stored = FileSearchFilters(propertyList: FileSearchFilters(kind: .audio, contents: false).propertyList)
    try check(stored.kind == .audio && !stored.contents && FileSearchFilters(propertyList: nil).contents, "Filters persist, contents default on")
    try check(FileSearchFilters(contents: false).isDefault, "The contents option is not an active filter")

    // Matching on real files, folder reading only
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("search-query-check-" + UUID().uuidString)
    try fm.createDirectory(at: root.appendingPathComponent("docs/.hidden"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func make(_ path: String, size: Int64 = 3, modified: Date? = nil) throws {
      let url = root.appendingPathComponent(path)
      fm.createFile(atPath: url.path, contents: Data("abc".utf8))
      let handle = try FileHandle(forWritingTo: url); try handle.truncate(atOffset: UInt64(size)); try handle.close()
      if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }
    try make("big.bin", size: 2 * mb)
    try make("small.txt")
    try make("photo.JPG")
    try make("docs/季度报告.pdf", modified: day(2019, 6, 1))
    try make("docs/.hidden/secret.pdf")
    func names(_ query: String, mode: FileSearchMode = .text, filters: FileSearchFilters = FileSearchFilters()) throws -> [String] {
      try FileSearch.search(in: root, query: query, showHidden: false, mode: mode, filters: filters, now: now, spotlight: false).entries.map(\.name).sorted()
    }
    try check(try names("大小:>1MB") == ["big.bin"], "Size property finds large files")
    try check(try names("类型:图片") == ["photo.JPG"], "Kind property")
    try check(try names("扩展名:pdf") == ["季度报告.pdf"], "Extension property searches subfolders, not hidden ones")
    try check(try names("修改日期:<2020-01-01") == ["季度报告.pdf"], "Date property")
    try check(try names("报告 扩展名:pdf") == ["季度报告.pdf"] && (try names("报告 扩展名:txt")).isEmpty, "Text and properties combine")
    try check(try names("*.bin 大小:>1MB", mode: .wildcard) == ["big.bin"], "Properties work with wildcards")
    try check(try names("small") == ["small.txt"], "Plain name search is unchanged")
    let content = try FileSearch.search(in: root, query: "内容:预算", showHidden: false, now: now, spotlight: false)
    try check(content.entries.isEmpty && content.contentsUnavailable, "Contents without the index report it")
    // Temporary folders are never indexed; the answer must not wait for a full gather.
    let started = ProcessInfo.processInfo.systemUptime
    let indexed = SpotlightSearch.isIndexed(root.resolvingSymlinksInPath())
    try check(!indexed && ProcessInfo.processInfo.systemUptime - started < 1, "A folder without an index is recognised at once")
    print("SearchQueryChecks: \(count) checks passed; Spotlight query text plus one index probe of a temporary folder.")
  }
}
