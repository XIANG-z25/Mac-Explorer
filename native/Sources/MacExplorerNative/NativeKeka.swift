import AppKit
import ExplorerCore

/// Daily extracts archives with Keka when it is installed. Keka opens them as it does from
/// Finder, with its own destination, filename encoding, password and queue settings. Other
/// builds, and Macs without Keka, keep the built-in extraction.
@MainActor
enum NativeKeka {
  static let bundleIdentifier = "com.aone.keka"

  /// Keka's location, or nil to use the built-in extraction. Checks replace this and
  /// `opener` so that no application is launched.
  static var locate: () -> URL? = {
    guard NativeUpdateCoordinator.isPersonalBuild else { return nil }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
  }

  static var opener: (_ archives: [URL], _ application: URL, _ completion: @escaping (Error?) -> Void) -> Void = { archives, application, completion in
    NSWorkspace.shared.open(archives, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
      DispatchQueue.main.async { completion(error) }
    }
  }

  static var isAvailable: Bool { locate() != nil }

  /// Hands the archives to Keka. Returns false, without calling `completion`, when Keka
  /// is not used, so the caller can fall back to the built-in extraction.
  @discardableResult
  static func extract(_ archives: [URL], completion: @escaping (Error?) -> Void) -> Bool {
    guard !archives.isEmpty, let application = locate() else { return false }
    opener(archives, application, completion)
    return true
  }
}
