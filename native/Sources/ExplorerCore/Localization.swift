import Foundation

public enum NativeLanguage {
  private static let lock = NSLock()
  private static var savedMode = "system"
  public static var mode: String {
    get { lock.lock(); defer { lock.unlock() }; return savedMode }
    set { lock.lock(); savedMode = ["system", "zh-CN", "zh-TW", "en"].contains(newValue) ? newValue : "system"; lock.unlock() }
  }
  // Reading the preferred languages takes a preferences lookup; NL runs for every
  // visible row, so the system choice is cached until the system locale changes.
  private static var systemLocale: String?
  private static var localeObserver: NSObjectProtocol?
  private static var formatLocales: [String: Locale] = [:]
  public static var locale: String {
    let mode = Self.mode
    if mode != "system" { return mode }
    lock.lock()
    if let systemLocale { lock.unlock(); return systemLocale }
    lock.unlock()
    let preferred = Locale.preferredLanguages.first?.replacingOccurrences(of: "_", with: "-").lowercased() ?? "en"
    let resolved = !preferred.hasPrefix("zh") ? "en"
      : preferred.contains("hant") || preferred.split(separator: "-").contains(where: { ["tw", "hk", "mo"].contains(String($0)) }) ? "zh-TW" : "zh-CN"
    lock.lock()
    systemLocale = resolved
    if localeObserver == nil {
      localeObserver = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
        lock.lock(); systemLocale = nil; formatLocales = [:]; lock.unlock()
      }
    }
    lock.unlock()
    return resolved
  }
  public static var formatLocale: Locale {
    let identifier = locale
    lock.lock(); defer { lock.unlock() }
    if let cached = formatLocales[identifier] { return cached }
    let created = Locale(identifier: identifier)
    formatLocales[identifier] = created
    return created
  }
  private static var dictionaries: [String: [String: String]] = [:]
  public static func load(from directory: URL) {
    for locale in ["en", "zh-TW"] {
      if let data = try? Data(contentsOf: directory.appendingPathComponent(locale + ".json")), let dictionary = try? JSONDecoder().decode([String: String].self, from: data) { lock.lock(); dictionaries[locale] = dictionary; lock.unlock() }
    }
  }
  private static let placeholder = try! NSRegularExpression(pattern: #"\{(\d+)\}"#)
  public static func translate(_ key: String, _ values: [String]) -> String {
    let locale = Self.locale
    lock.lock(); let template = dictionaries[locale]?[key] ?? key; lock.unlock()
    // Without values every {n} stays as written, so only templates that can change are scanned.
    guard !values.isEmpty, template.contains("{") else { return template }
    let value = NSMutableString(string: template)
    for match in placeholder.matches(in: template, range: NSRange(location: 0, length: (template as NSString).length)).reversed() {
      if let index = Int((template as NSString).substring(with: match.range(at: 1))), values.indices.contains(index) { value.replaceCharacters(in: match.range, with: values[index]) }
    }
    return value as String
  }
}
public func NL(_ key: String, _ values: Any...) -> String { NativeLanguage.translate(key, values.map { String(describing: $0) }) }
