import AppKit
import ExplorerCore

/// Typing a name, arrow keys and renaming must reach the files after every way of opening a folder, and must
/// bring the affected file on screen in every layout.
@MainActor
enum NativeFileKeyboardChecks {
  static func run() async throws -> [String] {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("explorer-keyboard-" + UUID().uuidString)
    let folder = root.appendingPathComponent("Alpha"), empty = root.appendingPathComponent("Empty")
    for url in [folder, empty] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    for url in [root, folder] {
      for index in 0..<300 { try Data().write(to: url.appendingPathComponent(String(format: "file %03d.txt", index))) }
      for name in ["zebra.txt", ".hidden-item"] { try Data().write(to: url.appendingPathComponent(name)) }
    }
    let keyboardVisible = ExplorerFocus.keyboardVisible
    defer { ExplorerFocus.keyboardVisible = keyboardVisible; try? fm.removeItem(at: root) }
    var checks: [String] = []
    func check(_ value: Bool, _ text: String) throws { guard value else { throw NativeSmoke.Failure(description: text) }; checks.append(text); print("PASS keyboard: " + text) }
    func sidebarRow(_ view: NSView) -> ExplorerSidebarRow? { view as? ExplorerSidebarRow ?? view.subviews.lazy.compactMap(sidebarRow).first }

    for layout in [ExplorerLayoutMode.details, .icons, .list, .tiles, .content] {
      let suite = "local.macexplorer.keyboard." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
      defaults.set(false, forKey: "versionControl"); defaults.set(["view": layout.rawValue], forKey: "defaultFolderView")
      let browser = BrowserController(initial: root, defaults: defaults); browser.home = root
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false; window.contentViewController = browser; browser.reload()
      defer { browser.stopObserving(); window.close(); defaults.removePersistentDomain(forName: suite) }
      let pane: NSView = layout == .details ? browser.table : browser.collection
      var clock: TimeInterval = 0
      func settle(_ done: () -> Bool = { true }) async throws {
        let deadline = Date().addingTimeInterval(20)
        repeat {
          guard Date() < deadline else { throw NativeSmoke.Failure(description: "\(layout): keyboard check timed out") }
          try await Task.sleep(nanoseconds: 20_000_000)
        } while browser.loading || !done()
        window.contentView?.layoutSubtreeIfNeeded()
      }
      func event(_ text: String, _ code: UInt16) -> NSEvent {
        clock += 5
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: clock, windowNumber: window.windowNumber, context: nil,
          characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
      }
      func press(_ code: UInt16) { pane.keyDown(with: event("", code)); window.contentView?.layoutSubtreeIfNeeded() }
      func selected() -> String? { browser.selectedEntries().count == 1 ? browser.selectedEntries().first?.name : nil }
      func selectionIsVisible() -> Bool {
        guard let id = browser.selectedPaths.first, let row = browser.displayRows.firstIndex(where: { $0.entry.map { browser.entries[$0].id == id } == true }),
              var frame = layout == .details ? browser.table.rect(ofRow: row) : browser.collectionLayout.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame else { return false }
        frame.size.width = min(frame.width, 40)
        return pane.visibleRect.insetBy(dx: -1, dy: -1).contains(frame)
      }
      func typeReachesFiles(_ step: String) throws {
        browser.selectedPaths = []; browser.content.scrollTo(.zero)
        let consumed = browser.handleKey(event("z", 6)) == nil
        window.contentView?.layoutSubtreeIfNeeded()
        try check(consumed && selected() == "zebra.txt" && selectionIsVisible(), "\(layout): typing finds and reveals a file \(step)")
      }

      try await settle(); try typeReachesFiles("in a new window")
      ExplorerFocus.keyboardVisible = true
      browser.navigate(to: folder); try await settle(); try typeReachesFiles("after opening a folder")
      browser.back(); try await settle(); try typeReachesFiles("after going back")
      browser.navigate(to: empty); try await settle(); browser.back(); try await settle(); try typeReachesFiles("after leaving an empty folder")
      ExplorerFocus.keyboardVisible = false
      guard let place = sidebarRow(browser.view) else { throw NativeSmoke.Failure(description: "Missing sidebar row") }
      for (control, target, step) in [(browser.backButton, folder, "after clicking a toolbar button"), (place, root, "after clicking the sidebar"),
                                      (place, root, "after clicking the current place again")] as [(NSView, URL, String)] {
        guard window.makeFirstResponder(control) else { throw NativeSmoke.Failure(description: "\(layout): control refuses the focus") }
        browser.navigate(to: target); try await settle(); try typeReachesFiles(step)
      }
      browser.navigate(to: empty); try await settle()
      ExplorerFocus.keyboardVisible = true; window.makeFirstResponder(browser.upButton)
      browser.navigate(to: folder); try await settle()
      try check(window.firstResponder === browser.upButton, "\(layout): a control reached with the keyboard keeps the focus")
      ExplorerFocus.keyboardVisible = false; window.makeFirstResponder(browser.search)
      browser.navigate(to: root); try await settle()
      try check(window.firstResponder is NSTextView && browser.search.currentEditor() != nil, "\(layout): loading leaves a text field being edited alone")
      window.makeFirstResponder(pane)

      browser.selectedPaths = []
      try check(browser.handleKey(event(".", 47)) == nil && browser.selectedPaths.isEmpty && !browser.showHidden, "\(layout): a period leaves hidden items hidden")
      browser.toggleHidden(); try await settle { browser.entries.contains { $0.isHidden } }
      try check(browser.handleKey(event(".", 47)) == nil && selected() == ".hidden-item", "\(layout): a period finds hidden items being shown")
      browser.toggleHidden(); try await settle { !browser.entries.contains { $0.isHidden } }

      press(119); try check(selected() == "zebra.txt" && selectionIsVisible(), "\(layout): End reveals the last file")
      press(115); try check(selected() == "Alpha" && selectionIsVisible(), "\(layout): Home reveals the first file")
      for _ in 0..<30 { press(layout == .list ? 124 : 125) }
      try check(selected() != "Alpha" && selectionIsVisible(), "\(layout): arrow keys keep the selection on screen")
      browser.content.scrollTo(.zero); browser.selectedPaths = [root.appendingPathComponent("zebra.txt").path]; browser.executeAction("rename")
      guard let editor = window.firstResponder as? NSTextView else { throw NativeSmoke.Failure(description: "\(layout): renaming a file off screen does not start") }
      try check(editor.string == "zebra.txt" && selectionIsVisible(), "\(layout): renaming reveals a file off screen")
      editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      try check(window.firstResponder === pane, "\(layout): cancelling a rename returns to the files")
    }
    return checks
  }
}
