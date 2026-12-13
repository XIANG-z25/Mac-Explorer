import AppKit
import ExplorerCore
import Darwin

/// Long-session behaviour: closed browsers are freed and repeated navigation,
/// sorting and grouping over a large folder do not keep accumulating memory.
@MainActor
enum NativeSoakChecks {
  static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return status == KERN_SUCCESS ? info.phys_footprint : 0
  }

  static func run() async throws -> [String] {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("native-soak-" + UUID().uuidString)
    let big = root.appendingPathComponent("big"), small = root.appendingPathComponent("small")
    try fm.createDirectory(at: big, withIntermediateDirectories: true); try fm.createDirectory(at: small, withIntermediateDirectories: true)
    let extensions = ["txt", "jpg", "pdf", "zip", "swift", "", "mov", "md"]
    for index in 0..<3_000 {
      let ext = extensions[index % extensions.count]
      fm.createFile(atPath: big.appendingPathComponent("item-\(index)" + (ext.isEmpty ? "" : "." + ext)).path, contents: nil)
    }
    for index in 0..<40 { try fm.createDirectory(at: big.appendingPathComponent("folder-\(index)"), withIntermediateDirectories: false) }
    for index in 0..<20 { fm.createFile(atPath: small.appendingPathComponent("note-\(index).txt").path, contents: Data("note".utf8)) }
    let suite = "local.macexplorer.soak." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
    let pasteboard = NSPasteboard(name: .init(suite))
    defer { pasteboard.releaseGlobally(); defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }
    var checks: [String] = []
    func check(_ ok: Bool, _ text: String) throws { guard ok else { throw NativeSmoke.Failure(description: text) }; checks.append(text); print("PASS soak: " + text) }
    func until(_ browser: BrowserController, line: UInt = #line, _ condition: () -> Bool) async throws {
      let deadline = Date().addingTimeInterval(10)
      while !condition() {
        guard Date() < deadline else { throw NativeSmoke.Failure(description: "Soak check timed out at line \(line): loading=\(browser.loading), directory=\(browser.directory.path), entries=\(browser.entries.count)") }
        try await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    func settle() async throws { for _ in 0..<10 { try await Task.sleep(nanoseconds: 30_000_000) } }

    func session(rounds: Int) async throws -> (BrowserController?, UInt64, UInt64) {
      let browser = BrowserController(initial: big, defaults: defaults); browser.home = root; browser.filePasteboard = pasteboard
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false; window.contentViewController = browser; browser.reload()
      try await until(browser) { !browser.loading && browser.entries.count == 3_040 }
      browser.setView(.details); browser.view.layoutSubtreeIfNeeded()
      var warm: UInt64 = 0
      let sorts: [EntrySort] = [.kind, .name, .modified, .size]
      let groups: [EntryGroupMode] = [.none, .kind, .modified]
      for round in 0..<rounds {
        browser.navigate(to: small)
        try await until(browser) { !browser.loading && browser.entries.count == 20 }
        browser.back()
        try await until(browser) { !browser.loading && browser.directory.path == big.path && browser.entries.count == 3_040 }
        browser.sort = sorts[round % sorts.count]; browser.ascending = round % 2 == 0; browser.recompute()
        try await until(browser) { !browser.loading && browser.entries.count == 3_040 }
        browser.setGrouping(groups[round % groups.count])
        browser.selectedPaths = [big.appendingPathComponent("item-\(round).txt").path]
        browser.view.layoutSubtreeIfNeeded()
        if round == 4 { try await settle(); warm = footprint() }
      }
      try await settle()
      let end = footprint()
      // The app closes windows this way: stop observing, then drop the window.
      browser.stopObserving(); window.contentViewController = nil; window.close()
      return (browser, warm, end)
    }

    weak var released: BrowserController?
    var warm: UInt64 = 0, end: UInt64 = 0
    do {
      let (browser, before, after) = try await session(rounds: 40)
      released = browser; warm = before; end = after
    }
    try await settle()
    try check(released == nil, "A closed browser window frees its controller")
    let growth = Int64(end) - Int64(warm)
    try check(growth < 48 * 1_048_576, "35 rounds of navigation, sorting and grouping over 3,040 items keep memory flat (\(growth / 1_048_576) MB)")
    return checks
  }
}
