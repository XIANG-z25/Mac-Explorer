import Foundation
import Darwin

@main
enum CloudDriveChecks {
  static func main() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("native-cloud-drives-" + UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let storage = root.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    for name in ["OneDrive-Contoso", "Box", "Dropbox", "GoogleDrive-Work", "Not A Provider"] {
      try manager.createDirectory(at: storage.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
    }
    let volume = storage.appendingPathComponent("Box", isDirectory: true)
    try manager.createSymbolicLink(at: root.appendingPathComponent("Dropbox"), withDestinationURL: storage.appendingPathComponent("Dropbox"))
    let drives = NativeCloudDrives.discover(home: root, mountedVolumes: [volume])
    guard drives.map(\.name) == ["OneDrive-Contoso", "Box Drive", "Dropbox", "GoogleDrive-Work"] else {
      throw NSError(domain: "CloudDriveChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cloud providers are detected, named, ordered and deduplicated"])
    }
    guard drives.map(\.url.path).allSatisfy({ $0.hasPrefix(root.path) }) else {
      throw NSError(domain: "CloudDriveChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cloud discovery does not return paths outside its candidate set"])
    }
    guard drives.allSatisfy({ $0.sourceURLs.allSatisfy(\.isFileURL) }),
          let dropbox = drives.first(where: { $0.provider == .dropbox }),
          dropbox.sourceURLs.contains(root.appendingPathComponent("Dropbox").standardizedFileURL),
          drives.filter({ $0.provider == .dropbox }).count == 1 else {
      throw NSError(domain: "CloudDriveChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Legacy symlinks do not duplicate a File Provider root"])
    }
    var count = 3
    func check(_ value: Bool, _ title: String) throws {
      guard value else { throw NSError(domain: "CloudDriveChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: title]) }
      count += 1
    }
    // Cloud locations
    let home = "/Users/example"
    try check(CloudItems.isCloudPath(home + "/Library/CloudStorage/OneDrive-个人/文档/a.docx", home: home)
      && CloudItems.isCloudPath(home + "/Library/Mobile Documents/com~apple~CloudDocs/x", home: home + "/"), "OneDrive and iCloud Drive items are cloud paths")
    try check(!CloudItems.isCloudPath(home + "/Library/CloudStorage/", home: home) && !CloudItems.isCloudPath(home + "/Library/CloudStorageX/a", home: home)
      && !CloudItems.isCloudPath(home + "/OneDrive/a", home: home) && !CloudItems.isCloudPath("/Volumes/OneDrive/a", home: home), "Provider roots, name prefixes, unresolved links and volumes are not cloud items")
    // Sync state precedence
    func state(dataless: Bool = false, directory: Bool = false, hidden: Bool = false, uploaded: Bool? = true, uploading: Bool? = false, downloading: Bool? = false, failed: Bool = false, excluded: Bool? = false) -> CloudItemState {
      CloudItems.state(dataless: dataless, isDirectory: directory, hidden: hidden, uploaded: uploaded, uploading: uploading, downloading: downloading, failed: failed, excluded: excluded)
    }
    try check(state() == .local && state(dataless: true) == .onlineOnly, "Downloaded and online-only files are distinguished")
    try check(state(dataless: true, downloading: true) == .syncing && state(uploading: true) == .syncing && state(uploaded: false) == .syncing, "Transfers and pending uploads show as syncing")
    try check(state(dataless: true, uploading: true, failed: true) == .error, "Errors and conflicts take precedence")
    try check(state(hidden: true, uploaded: false) == .local && state(directory: true, uploaded: false) == .local && state(uploaded: false, excluded: true) == .local
      && state(uploaded: nil) == .local, "Hidden files, folders, excluded and unknown items are never stuck as pending")
    try check(CloudItems.merged(listed: .local, read: .onlineOnly) == .local && CloudItems.merged(listed: .onlineOnly, read: .local) == .onlineOnly
      && CloudItems.merged(listed: .onlineOnly, read: .syncing) == .syncing && CloudItems.merged(listed: .local, read: .error) == .error
      && CloudItems.merged(listed: .local, read: nil) == .local && CloudItems.merged(listed: nil, read: .local) == nil, "A fresh listing overrides stale availability; background reads add sync detail")
    // Local fixtures: never dataless, never in a cloud folder
    let tree = root.appendingPathComponent("tree", isDirectory: true), outside = root.appendingPathComponent("outside", isDirectory: true)
    for folder in [tree.appendingPathComponent("a/b"), tree.appendingPathComponent(".Trash"), outside] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
    for file in [tree.appendingPathComponent("one.txt"), tree.appendingPathComponent("a/two.txt"), tree.appendingPathComponent("a/b/three.txt"), tree.appendingPathComponent(".hidden"), tree.appendingPathComponent(".Trash/old.txt"), outside.appendingPathComponent("linked.txt")] {
      try Data("payload".utf8).write(to: file)
    }
    try manager.createSymbolicLink(at: tree.appendingPathComponent("a/folder-link"), withDestinationURL: outside)
    try manager.createSymbolicLink(at: tree.appendingPathComponent("file-link"), withDestinationURL: outside.appendingPathComponent("linked.txt"))
    try check(mkfifo(tree.appendingPathComponent("pipe").path, 0o600) == 0, "FIFO fixture created")
    var visited: [String] = []
    let base = tree.resolvingSymlinksInPath().path
    try CloudItems.regularFiles([tree, tree.appendingPathComponent("file-link")]) { visited.append(String($0.resolvingSymlinksInPath().path.dropFirst(base.count + 1))) }
    try check(visited.sorted() == [".hidden", "a/b/three.txt", "a/two.txt", "one.txt"], "Folder actions visit regular files only; links, FIFOs and provider trash are skipped: \(visited.sorted())")
    do { try CloudItems.regularFiles([tree], limit: 2) { _ in }; try check(false, "Limit enforced") } catch CloudItems.ActionError.tooManyItems { count += 1 }
    let cancelled = Task.detached { try CloudItems.regularFiles([tree]) { _ in } }
    cancelled.cancel()
    do { try await cancelled.value; try check(false, "Cancellation stops folder actions") } catch is CancellationError { count += 1 }
    try check(!CloudItems.isDataless(tree.appendingPathComponent("one.txt").path) && !CloudItems.isDataless(tree.appendingPathComponent("missing").path)
      && CloudItems.quickState(tree.appendingPathComponent("one.txt").path) == .local, "Local files are never reported online-only")
    try check(try CloudItems.download([tree]) == CloudActionResult(), "Download requests nothing for local files")
    let freed = try CloudItems.freeUpSpace([tree])
    try check(freed == CloudActionResult(files: 0, skipped: 3) && (try Data(contentsOf: tree.appendingPathComponent("a/b/three.txt"))) == Data("payload".utf8),
      "Free up space skips files without a confirmed upload, does not count hidden files, and preserves contents")
    let snapshot = try DirectoryReader.read(tree)
    try check(snapshot.entries.allSatisfy { $0.cloud == nil }, "Folders outside cloud storage carry no availability state")
    try check(try CloudItems.detailedStates([(tree.appendingPathComponent("one.txt"), false)]) == [tree.appendingPathComponent("one.txt").path: .local], "Background reads of local files report available")
    // Download guard is scoped to the calling thread and restored
    let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    let inside = CloudItems.withoutDownloading { CloudItems.withoutDownloading { getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) } }
    let process = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
    try check(inside == IOPOL_MATERIALIZE_DATALESS_FILES_OFF && getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) == before
      && process != IOPOL_MATERIALIZE_DATALESS_FILES_OFF, "Download guard applies to the reading thread only and is restored, also when nested")
    try check(CloudItems.withoutDownloading { (try? Data(contentsOf: tree.appendingPathComponent("one.txt"))) == Data("payload".utf8) }, "Local files stay readable under the guard")
    print("CloudDriveChecks: \(count) checks passed; temporary fixtures only.")
  }
}
