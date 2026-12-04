import Foundation
import Darwin

/// Availability of a File Provider (OneDrive, iCloud Drive and similar) item.
public enum CloudItemState: String, Sendable, Hashable, CaseIterable {
  case onlineOnly, local, syncing, error

  public var title: String {
    switch self {
    case .onlineOnly: return NL("仅在联机时可用")
    case .local: return NL("在此设备上可用")
    case .syncing: return NL("正在同步")
    case .error: return NL("同步错误")
    }
  }
}

public struct CloudActionResult: Equatable, Sendable {
  public var files = 0
  public var skipped = 0
  public var failed = 0
  public init(files: Int = 0, skipped: Int = 0, failed: Int = 0) { self.files = files; self.skipped = skipped; self.failed = failed }
}

/// Reads and changes cloud availability without opening file contents: a read of an
/// online-only ("dataless") file makes the provider download it.
public enum CloudItems {
  /// File Provider domains (~/Library/CloudStorage) and iCloud Drive. Pass a path with
  /// symlinks resolved, so ~/OneDrive matches its CloudStorage target.
  public static func isCloudPath(_ path: String, home: String = NSHomeDirectory()) -> Bool {
    let home = home.hasSuffix("/") ? String(home.dropLast()) : home
    return [home + "/Library/CloudStorage/", home + "/Library/Mobile Documents/"].contains { root in
      path.hasPrefix(root) && path.count > root.count
    }
  }

  /// `lstat` only: never opens the item and never follows a link.
  public static func isDataless(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
  }

  public static func quickState(_ path: String) -> CloudItemState { isDataless(path) ? .onlineOnly : .local }

  public static func state(dataless: Bool, isDirectory: Bool, hidden: Bool, uploaded: Bool?, uploading: Bool?,
    downloading: Bool?, failed: Bool, excluded: Bool?) -> CloudItemState {
    if failed { return .error }
    if uploading == true || downloading == true { return .syncing }
    if dataless { return .onlineOnly }
    // Hidden bookkeeping files such as .DS_Store are never uploaded; do not show them as pending.
    if !isDirectory, !hidden, uploaded == false, excluded != true { return .syncing }
    return .local
  }

  /// A fresh listing wins when it disagrees with an older background read about
  /// whether the data is on this Mac; otherwise the richer background state is shown.
  public static func merged(listed: CloudItemState?, read: CloudItemState?) -> CloudItemState? {
    guard let listed else { return nil }
    guard let read else { return listed }
    if (listed == .local && read == .onlineOnly) || (listed == .onlineOnly && read == .local) { return listed }
    return read
  }

  private static let syncKeys: Set<URLResourceKey> = [
    .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemIsDownloadingKey,
    .ubiquitousItemUploadingErrorKey, .ubiquitousItemDownloadingErrorKey,
    .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemIsExcludedFromSyncKey,
  ]

  /// Each item costs a provider query (about 1 ms); call away from the main thread.
  public static func detailedState(_ url: URL, isDirectory: Bool) -> CloudItemState {
    var fresh = url
    fresh.removeAllCachedResourceValues()
    let dataless = isDataless(url.path)
    guard let values = try? fresh.resourceValues(forKeys: syncKeys) else { return dataless ? .onlineOnly : .local }
    return state(dataless: dataless, isDirectory: isDirectory, hidden: url.lastPathComponent.hasPrefix("."),
      uploaded: values.ubiquitousItemIsUploaded, uploading: values.ubiquitousItemIsUploading,
      downloading: values.ubiquitousItemIsDownloading,
      failed: values.ubiquitousItemUploadingError != nil || values.ubiquitousItemDownloadingError != nil
        || values.ubiquitousItemHasUnresolvedConflicts == true,
      excluded: values.ubiquitousItemIsExcludedFromSync)
  }

  public static func detailedStates(_ items: [(url: URL, isDirectory: Bool)]) throws -> [String: CloudItemState] {
    var states: [String: CloudItemState] = [:]
    for item in items {
      try Task.checkCancellation()
      states[item.url.path] = detailedState(item.url, isDirectory: item.isDirectory)
    }
    return states
  }

  /// Runs `body` with this thread refusing to download online-only files: reads fail
  /// with EDEADLK instead. The previous thread policy is restored afterwards.
  public static func withoutDownloading<T>(_ body: () throws -> T) rethrows -> T {
    let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    defer {
      _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
        previous >= 0 ? previous : IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)
    }
    return try body()
  }

  public enum ActionError: LocalizedError {
    case tooManyItems
    public var errorDescription: String? { NL("项目过多，请选择较小的文件夹。") }
  }

  /// Visits regular files in the selection and inside selected folders. Links are never
  /// followed and provider trash folders are skipped.
  public static func regularFiles(_ urls: [URL], limit: Int = 100_000, visit: (URL) throws -> Void) throws {
    var count = 0
    func next(_ url: URL) throws {
      try Task.checkCancellation()
      count += 1
      if count > limit { throw ActionError.tooManyItems }
      try visit(url)
    }
    for url in urls {
      var info = stat()
      guard lstat(url.path, &info) == 0 else { continue }
      switch info.st_mode & S_IFMT {
      case S_IFREG: try next(url)
      case S_IFDIR:
        guard url.lastPathComponent != ".Trash" else { continue }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { continue }
        while let item = items.nextObject() as? URL {
          try Task.checkCancellation()
          let values = try? item.resourceValues(forKeys: Set(keys))
          if values?.isSymbolicLink == true { continue }
          if values?.isDirectory == true {
            if item.lastPathComponent == ".Trash" { items.skipDescendants() }
            continue
          }
          if values?.isRegularFile == true { try next(item) }
        }
      default: continue
      }
    }
  }

  /// Asks the provider to download online-only files. A folder request does not download
  /// its contents, so each file is requested individually.
  public static func download(_ urls: [URL], limit: Int = 100_000) throws -> CloudActionResult {
    var result = CloudActionResult()
    try regularFiles(urls, limit: limit) { file in
      guard isDataless(file.path) else { return }
      do { try FileManager.default.startDownloadingUbiquitousItem(at: file); result.files += 1 } catch { result.failed += 1 }
    }
    return result
  }

  /// Removes local copies of files the provider reports as fully uploaded. Files with
  /// pending uploads or conflicts are skipped; the provider also refuses them.
  public static func freeUpSpace(_ urls: [URL], limit: Int = 100_000) throws -> CloudActionResult {
    var result = CloudActionResult()
    try regularFiles(urls, limit: limit) { file in
      guard !isDataless(file.path) else { return }
      var fresh = file
      fresh.removeAllCachedResourceValues()
      let values = try? fresh.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey])
      guard values?.ubiquitousItemIsUploaded == true, values?.ubiquitousItemIsUploading != true,
            values?.ubiquitousItemHasUnresolvedConflicts != true else {
        // Hidden bookkeeping files such as .DS_Store are never uploaded; they are not reported.
        if !file.lastPathComponent.hasPrefix(".") { result.skipped += 1 }
        return
      }
      do { try FileManager.default.evictUbiquitousItem(at: file); result.files += 1 } catch { result.failed += 1 }
    }
    return result
  }
}
