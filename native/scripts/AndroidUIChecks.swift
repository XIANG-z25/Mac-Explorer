import AppKit
import ExplorerCore

/// The phone browser inside Explorer windows. No phone is needed: locations are checked as
/// URLs, and hosting is checked with the browser showing its no-phone state.
@MainActor
enum NativeAndroidChecks {
  static func run() async throws -> [String] {
    var checks: [String] = []
    func check(_ condition: Bool, _ text: String) throws {
      guard condition else { throw NativeSmoke.Failure(description: text) }
      checks.append(text); print("PASS Android: " + text)
    }
    func settle() async throws { try await Task.sleep(nanoseconds: 80_000_000) }

    // Locations as URLs: names survive any characters, and parents walk back to the storage.
    let camera = URL(string: "explorer://android?d=1-5-18d1-4ee1&s=65537&dn=Pixel%208&sn=%E5%86%85%E9%83%A8%E5%AD%98%E5%82%A8&p=10&n=DCIM&p=20&n=Camera%20%26%20%3D%2F%25")!
    try check(NativeAndroidBrowser.isLocation(camera) && !NativeAndroidBrowser.isLocation(URL(string: "explorer://computer")!), "Phone locations are recognised")
    try check(NativeAndroidBrowser.crumbs(for: camera).map(\.title) == ["Pixel 8", "内部存储", "DCIM", "Camera & =/%"], "Breadcrumbs name the phone, the storage and each folder")
    try check(NativeAndroidBrowser.title(of: camera) == "Camera & =/%", "The tab title is the current phone folder")
    let dcim = NativeAndroidBrowser.parent(of: camera)
    try check(dcim.map { NativeAndroidBrowser.crumbs(for: $0).map(\.title) } == ["Pixel 8", "内部存储", "DCIM"] && dcim.map(NativeAndroidBrowser.title) == "DCIM", "Up goes to the parent phone folder")
    let top = dcim.flatMap(NativeAndroidBrowser.parent)
    try check(top.map(NativeAndroidBrowser.title) == "内部存储" && top.flatMap(NativeAndroidBrowser.parent) == nil, "The storage's top level has no phone parent")
    let crumbs = NativeAndroidBrowser.crumbs(for: camera)
    try check(crumbs[0].url == crumbs[1].url && crumbs[1].url == top && crumbs[2].url == dcim, "Each breadcrumb opens its level")
    let phoneMenu = crumbs[0].menu.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
    try check(phoneMenu?.map(\.name) == ["d"] && phoneMenu?.first?.value == "1-5-18d1-4ee1" && crumbs[1].menu == top && crumbs[2].menu == dcim && crumbs[3].menu == camera,
      "The phone's chevron lists its storages and each folder's chevron its subfolders")
    let bare = URL(string: "explorer://android")!
    try check(NativeAndroidBrowser.crumbs(for: bare).map(\.title) == [NL("安卓手机（USB）")] && NativeAndroidBrowser.crumbs(for: bare)[0].menu == nil && NativeAndroidBrowser.parent(of: bare) == nil,
      "The bare phone location has one breadcrumb without a chevron")
    let menuBar = AddressBand()
    menuBar.SetNavigationState(AddressNavigationState(location: camera, crumbs: crumbs))
    let choices = [AddressCrumbChoice(title: "Camera & =/%", url: camera, icon: "folder"), AddressCrumbChoice(title: "Screenshots", url: top!, icon: "folder")]
    let listed = menuBar.breadcrumbBar.crumbMenuItems(choices, next: camera)
    try check(listed.map(\.title) == ["Camera & =/%", "Screenshots"] && listed.map(\.checked) == [true, nil], "A phone chevron menu lists folders and marks the next level")
    try check(menuBar.breadcrumbBar.crumbMenuItems([], next: nil).map(\.title) == [NL("没有子文件夹")], "An empty phone chevron menu says there are no subfolders")

    // Hosting in Explorer windows.
    let fm = FileManager.default, root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("native-android-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let suite = "local.macexplorer.android." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
    defaults.set(false, forKey: "versionControl")
    func makeBrowser() -> (BrowserController, NSWindow) {
      let browser = BrowserController(initial: root, defaults: defaults); browser.home = root
      browser.filePasteboard = NSPasteboard(name: .init(suite + UUID().uuidString))
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false; window.contentViewController = browser; browser.reload()
      return (browser, window)
    }
    let (first, firstWindow) = makeBrowser(), (second, secondWindow) = makeBrowser()
    defer {
      for (browser, window) in [(first, firstWindow), (second, secondWindow)] { browser.stopObserving(); browser.filePasteboard.releaseGlobally(); window.close() }
      defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root)
    }
    let phone = NativeAndroidBrowser.shared
    first.navigate(to: bare); try await settle()
    try check(first.showsAndroid && phone.owns(first) && phone.root.superview === first.androidContainer && !first.androidContainer.isHidden,
      "Opening the phone shows it inside the window, not in a separate window")
    try check(!NSApp.windows.contains { $0.isVisible && $0.title == NL("安卓手机（USB）") }, "No separate phone window opens")
    try check(first.tabs[first.activeTab].history.count == 2 && first.locationLabel(first.directory) == NL("安卓手机（USB）"), "The phone is an entry in the tab's history")
    second.navigate(to: bare); try await settle()
    try check(phone.owns(second) && phone.root.superview === second.androidContainer && first.showsAndroid && phone.root.superview !== first.androidContainer,
      "Another window showing the phone takes the shared browser")
    first.back(); try await settle()
    try check(!first.showsAndroid && first.directory.path == root.path && first.androidContainer.isHidden && phone.owns(second), "Going back leaves the phone without disturbing the other window")
    first.forward(); try await settle()
    try check(first.showsAndroid && phone.owns(first) && phone.root.superview === first.androidContainer, "Going forward shows the phone again")
    first.navigate(to: root); try await settle()
    try check(!first.showsAndroid && phone.owner == nil && phone.root.superview == nil, "Leaving the phone releases the browser")
    return checks
  }
}
