import AppKit
import ExplorerCore

/// Archive opening with and without Keka. Keka itself is never launched: the opener is
/// replaced, so the checks see only which archives would be handed over.
@MainActor
enum NativeKekaChecks {
  static func run() async throws -> [String] {
    let fm = FileManager.default, root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("native-keka-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let first = root.appendingPathComponent("a.zip"), second = root.appendingPathComponent("b.7z"), text = root.appendingPathComponent("note.txt")
    for file in [first, second, text] { try Data("fixture".utf8).write(to: file) }
    let suite = "local.macexplorer.keka." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
    defaults.set(false, forKey: "versionControl")
    defaults.set(["view": "details", "iconSize": 64, "sort": "name", "ascending": true], forKey: "defaultFolderView")
    let browser = BrowserController(initial: root, defaults: defaults); browser.home = root
    browser.filePasteboard = NSPasteboard(name: .init(suite))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentViewController = browser; browser.reload()
    let locate = NativeKeka.locate, opener = NativeKeka.opener
    var handed: [[URL]] = [], failure: Error?
    NativeKeka.opener = { archives, _, completion in handed.append(archives); completion(failure) }
    defer {
      NativeKeka.locate = locate; NativeKeka.opener = opener
      browser.stopObserving(); browser.filePasteboard.releaseGlobally(); window.close()
      defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root)
    }
    var checks: [String] = []
    func check(_ condition: Bool, _ text: String) throws {
      guard condition else { throw NativeSmoke.Failure(description: text) }
      checks.append(text); print("PASS Keka: " + text)
    }
    let deadline = Date().addingTimeInterval(8)
    while browser.loading || browser.entries.count < 3 {
      guard Date() < deadline else { throw NativeSmoke.Failure(description: "Keka fixture load timed out") }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    func archiveWindows() -> Int { NSApp.windows.filter { NativeArchiveWindow.owns($0) && $0.isVisible }.count }
    func titles() -> [String] { browser.contextItems().map(\.title) }
    func settle() async throws { try await Task.sleep(nanoseconds: 50_000_000) }

    NativeKeka.locate = { URL(fileURLWithPath: "/Applications/Keka.app") }
    let windowsBefore = archiveWindows()
    browser.selectedPaths = [first.path]; browser.openSelected(); try await settle()
    try check(handed == [[first]] && archiveWindows() == windowsBefore, "Opening an archive hands it to Keka instead of the built-in preview")
    try check(browser.message == NL("已交给 Keka 解压"), "The status bar says the archive went to Keka")
    try check(titles().contains(NL("用 Keka 解压")) && titles().contains(NL("查看压缩包内容"))
      && !titles().contains(NL("解压到当前目录")) && !titles().contains(NL("解压到…")), "The archive menu offers Keka and the contents view, not the built-in extraction")
    browser.selectedPaths = [first.path, second.path]; try await settle()
    let item = browser.contextItems().first { $0.title == NL("用 Keka 解压") }
    try check(item?.enabled == true, "Several selected archives can go to Keka together")
    item?.action?(); try await settle()
    try check(handed.last.map { Set($0) } == Set([first, second]), "Keka receives every selected archive")
    browser.selectedPaths = [first.path, text.path]; try await settle()
    try check(browser.contextItems().first { $0.title == NL("用 Keka 解压") }?.enabled == false, "A selection with other files does not go to Keka")
    browser.selectedPaths = [text.path]; try await settle()
    try check(!titles().contains(NL("用 Keka 解压")), "Other files have no Keka command")
    failure = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError, userInfo: [NSLocalizedDescriptionKey: "denied"])
    browser.selectedPaths = [first.path]; browser.openSelected(); try await settle()
    try check(browser.lastError == NL("无法用 Keka 打开：{0}", "denied"), "A Keka launch failure is reported")
    failure = nil

    NativeKeka.locate = { nil }
    let count = handed.count
    browser.selectedPaths = [first.path]; try await settle()
    try check(titles().contains(NL("解压到当前目录")) && !titles().contains(NL("用 Keka 解压")), "Without Keka the built-in extraction stays in the menu")
    try check(!NativeKeka.extract([first]) { _ in } && handed.count == count, "Without Keka nothing is handed over")
    return checks
  }
}
