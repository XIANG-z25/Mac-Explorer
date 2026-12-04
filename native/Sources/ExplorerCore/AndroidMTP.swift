import Foundation
import Darwin

public struct AndroidDevice: Decodable, Sendable, Hashable {
  public let id: String
  public var name: String
  public init(id: String, name: String) { self.id = id; self.name = name }
}
public struct AndroidStorage: Decodable, Sendable, Equatable {
  public let id: UInt32
  public let name: String
  public var capacity: UInt64?
  public var free: UInt64?
  public init(id: UInt32, name: String, capacity: UInt64? = nil, free: UInt64? = nil) {
    self.id = id; self.name = name; self.capacity = capacity; self.free = free
  }
}
public struct AndroidDeviceInfo: Decodable, Sendable, Equatable {
  public let name: String?
  public let model: String?
  public let manufacturer: String?
  public let storages: [AndroidStorage]
  /// The name set on the phone (Settings › About), otherwise maker and model.
  public var displayName: String? {
    if let name, !name.isEmpty { return name }
    let parts = [manufacturer, model].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }
}
public struct AndroidItem: Decodable, Sendable, Hashable {
  public let id: UInt32
  public let name: String
  public let directory: Bool
  /// Nil until a large folder's details arrive; always nil for folders.
  public var size: UInt64?
  public var modified: Date?
  public init(id: UInt32, name: String, directory: Bool, size: UInt64? = nil, modified: Date? = nil) {
    self.id = id; self.name = name; self.directory = directory; self.size = size; self.modified = modified
  }
  private enum Keys: String, CodingKey { case id, name, directory, size, modified }
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Keys.self)
    id = try values.decode(UInt32.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    directory = try values.decode(Bool.self, forKey: .directory)
    size = try values.decodeIfPresent(UInt64.self, forKey: .size)
    modified = try values.decodeIfPresent(Int64.self, forKey: .modified).map { Date(timeIntervalSince1970: TimeInterval($0)) }
  }
}
public struct AndroidListing: Sendable, Equatable {
  public var items: [AndroidItem]
  /// False when sizes and dates of a large folder still need `details`.
  public var complete: Bool
  public init(items: [AndroidItem], complete: Bool) { self.items = items; self.complete = complete }
}
public struct AndroidItemDetails: Sendable, Equatable {
  public let size: UInt64?
  public let modified: Date?
}
public struct AndroidSaveProgress: Decodable, Sendable, Equatable {
  public var bytes: UInt64
  public var total: UInt64
  public var files: Int
  public var totalFiles: Int
  public var bytesPerSecond: Double?
}

/// All USB work lives in a helper process, not the main application.
public struct AndroidMTP: Sendable {
  public let helper: URL
  public init(helper: URL) { self.helper = helper }

  public static func validName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
      !name.contains("\0") && name.utf8.count <= 255
  }

  /// Lists attached devices without opening them.
  public func devices() throws -> [AndroidDevice] {
    guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw Self.failure(code: "missingHelper") }
    let result: NativeCommandResult
    do {
      result = try NativeCommand.run(executable: helper.path, arguments: ["devices"], timeout: 25, limit: 1024 * 1024)
    } catch let error as NativeCommandError {
      let response = try? JSONSerialization.jsonObject(with: error.result.output) as? [String: String]
      throw Self.failure(code: response?["error"] ?? "")
    } catch {
      let failure = error as NSError
      if failure.domain == "NativeCommand" && failure.code == 1 { throw Self.failure(code: "timeout") }
      throw error
    }
    return try JSONDecoder().decode([AndroidDevice].self, from: result.output)
  }

  public func session(for device: AndroidDevice) -> AndroidSession { AndroidSession(helper: helper, device: device.id) }

  public enum ErrorCode: Int { case failed = 1, disconnected = 2, noThumbnail = 3 }

  static func failure(code: String) -> NSError {
    switch code {
    case "destinationUnavailable": return failure(NL("目标文件已存在或无法写入。"))
    case "invalidTree", "tooManyItems": return failure(NL("手机文件夹层级或清单无效。"))
    case "missingHelper": return failure(NL("安卓 USB 组件未包含在此构建中。"))
    case "timeout": return failure(NL("连接手机超时。请重新连接 USB 后刷新设备。"), code: .disconnected)
    case "deviceUnavailable", "disconnected": return failure(NL("手机已断开连接。"), code: .disconnected)
    case "noThumbnail": return failure(NL("无法读取手机。请解锁手机，选择 USB 文件传输，并关闭其他手机传输软件后重试。"), code: .noThumbnail)
    default: return failure(NL("无法读取手机。请解锁手机，选择 USB 文件传输，并关闭其他手机传输软件后重试。"))
    }
  }
  static func failure(_ message: String, code: ErrorCode = .failed) -> NSError {
    NSError(domain: "AndroidMTP", code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: message])
  }
  public static func isDisconnected(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == "AndroidMTP" && error.code == ErrorCode.disconnected.rawValue
  }
}

/// One USB session held by a helper process while a window uses the phone. Requests
/// are answered in order; browsing requests go one at a time so that navigation is
/// never queued behind thumbnails, while saves run beside them (the helper answers
/// browsing requests between files). The helper is relaunched on demand after an
/// idle period, a disconnection or a cancelled transfer.
public final class AndroidSession: @unchecked Sendable {
  public enum Priority: Sendable { case normal, background }

  public let device: String
  private let helper: URL
  private let queue = DispatchQueue(label: "AndroidSession", qos: .userInitiated)
  private let idleTimeout: TimeInterval
  private let responseTimeout: TimeInterval
  private let connectTimeout: TimeInterval
  private let stallTimeout: TimeInterval
  // State below is only touched on `queue`.
  private var process: Process?
  private var input: FileHandle?
  private var generation = 0
  private var ready = false
  private var startupError: String?
  private var timedOut = false
  private var stopping = false
  private var launchedAt: TimeInterval = 0
  private var lastMessage: TimeInterval = 0
  private var lastActivity: TimeInterval = 0
  private var timer: DispatchSourceTimer?
  private var nextID = 1
  private var waiting: [Request] = []
  private var sent: [Int: Request] = [:]
  private var cancelledEarly = Set<Int>()

  private final class Request {
    let id: Int
    let operation: String
    let body: [String: Any]
    let priority: Priority
    let progress: (@Sendable (AndroidSaveProgress) -> Void)?
    let continuation: CheckedContinuation<Data, Error>
    var cancelSentAt: TimeInterval?
    var attempts = 0
    var rate = TransferRateEstimator()
    init(id: Int, operation: String, body: [String: Any], priority: Priority,
      progress: (@Sendable (AndroidSaveProgress) -> Void)?, continuation: CheckedContinuation<Data, Error>) {
      self.id = id; self.operation = operation; self.body = body; self.priority = priority
      self.progress = progress; self.continuation = continuation
    }
  }
  private struct Envelope: Decodable {
    let id: Int?
    let ready: Bool?
    let error: String?
    let progress: AndroidSaveProgress?
  }
  private struct Answer<T: Decodable>: Decodable { let result: T }
  private struct Body: @unchecked Sendable { let value: [String: Any] }

  public init(helper: URL, device: String, idleTimeout: TimeInterval = 90, responseTimeout: TimeInterval = 120,
    connectTimeout: TimeInterval = 20, stallTimeout: TimeInterval = 15) {
    self.helper = helper; self.device = device; self.idleTimeout = idleTimeout
    self.responseTimeout = responseTimeout; self.connectTimeout = connectTimeout; self.stallTimeout = stallTimeout
  }
  deinit {
    if let process, process.isRunning { try? input?.close() }
  }

  // MARK: Requests

  public func info() async throws -> AndroidDeviceInfo {
    try decode(try await perform("info", [:]))
  }
  public func list(storage: UInt32, parent: UInt32) async throws -> AndroidListing {
    struct Raw: Decodable { let items: [AndroidItem]; let complete: Bool }
    let raw: Raw = try decode(try await perform("list", ["storage": storage, "parent": parent]))
    guard raw.items.count <= 100_000, raw.items.allSatisfy({ AndroidMTP.validName($0.name) }),
          Set(raw.items.map(\.id)).count == raw.items.count else {
      throw AndroidMTP.failure(NL("手机返回了无效的文件清单。"))
    }
    return AndroidListing(items: raw.items, complete: raw.complete)
  }
  /// Sizes and dates for a folder listed without them.
  public func details(storage: UInt32, parent: UInt32) async throws -> [UInt32: AndroidItemDetails] {
    let rows: [[Int64?]] = try decode(try await perform("details", ["storage": storage, "parent": parent]))
    var result: [UInt32: AndroidItemDetails] = [:]
    for row in rows where row.count == 3 {
      guard let id = row[0], let object = UInt32(exactly: id) else { continue }
      result[object] = AndroidItemDetails(size: row[1].flatMap { UInt64(exactly: $0) },
        modified: row[2].map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }
    return result
  }
  /// The phone's own preview (usually a small JPEG); runs after browsing requests.
  public func thumbnail(_ object: UInt32) async throws -> Data {
    struct Raw: Decodable { let data: String }
    let raw: Raw = try decode(try await perform("thumbnail", ["object": object], priority: .background))
    guard let data = Data(base64Encoded: raw.data), !data.isEmpty else { throw AndroidMTP.failure(code: "noThumbnail") }
    return data
  }
  /// Reads items of one folder into a private stage beside `destination`, then moves
  /// them in. Existing files are never replaced: a name in use gets a numbered name.
  /// `names` overrides the saved names (a drop target may ask for its own).
  public func save(_ items: [AndroidItem], storage: UInt32, parent: UInt32, to destination: URL, names: [String]? = nil,
    progress: (@Sendable (AndroidSaveProgress) -> Void)? = nil) async throws -> [URL] {
    let names = names ?? items.map(\.name)
    guard destination.isFileURL, !items.isEmpty, names.count == items.count, names.allSatisfy(AndroidMTP.validName),
          Set(names).count == names.count else { throw CocoaError(.fileWriteInvalidFileName) }
    try Task.checkCancellation()
    let manager = FileManager.default
    let stage = try FileActions.create(in: destination, name: ".mac-explorer-android-" + UUID().uuidString, directory: true).destination
    defer { try? manager.removeItem(at: stage) }
    let body: [String: Any] = ["storage": storage, "parent": parent, "destination": stage.path,
      "items": zip(items, names).map { ["object": $0.id, "directory": $0.directory, "name": $1] as [String: Any] }]
    _ = try await perform("save", body, progress: progress)
    try Task.checkCancellation()
    let control = FileTransferControl(onProblem: { $0.collision ? .keepBoth : .skip })
    let result = FileActions.transfer(names.map { stage.appendingPathComponent($0) }, to: destination, move: true, control: control)
    guard result.errors.isEmpty, result.succeeded.count == names.count else {
      throw AndroidMTP.failure(result.errors.joined(separator: "\n"))
    }
    return result.succeeded
  }
  /// Ends the USB session; the next request opens a new one.
  public func disconnect() {
    queue.async {
      for request in self.waiting { request.continuation.resume(throwing: CancellationError()) }
      self.waiting = []
      if self.process != nil { self.stopping = true }
      self.closeInput()
    }
  }

  private func decode<T: Decodable>(_ data: Data) throws -> T {
    do { return try JSONDecoder().decode(Answer<T>.self, from: data).result }
    catch { throw AndroidMTP.failure(NL("手机返回了无效的文件清单。")) }
  }

  private func perform(_ operation: String, _ body: [String: Any], priority: Priority = .normal,
    progress: (@Sendable (AndroidSaveProgress) -> Void)? = nil) async throws -> Data {
    let id = queue.sync { () -> Int in defer { nextID += 1 }; return nextID }
    let body = Body(value: body)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          if self.cancelledEarly.remove(id) != nil { continuation.resume(throwing: CancellationError()); return }
          self.waiting.append(Request(id: id, operation: operation, body: body.value, priority: priority,
            progress: progress, continuation: continuation))
          self.pump()
        }
      }
    } onCancel: {
      queue.async { self.cancel(id) }
    }
  }

  private func cancel(_ id: Int) {
    if let index = waiting.firstIndex(where: { $0.id == id }) {
      waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    } else if let request = sent[id] {
      guard request.cancelSentAt == nil else { return }
      request.cancelSentAt = ProcessInfo.processInfo.systemUptime
      write(["id": 0, "op": "cancel", "target": id])
    } else {
      // Cancelled before it was queued, or already answered (then the entry is never used).
      cancelledEarly.insert(id)
      if cancelledEarly.count > 256 { cancelledEarly = cancelledEarly.filter { $0 > nextID - 64 } }
    }
  }

  private func pump() {
    lastActivity = ProcessInfo.processInfo.systemUptime
    guard !waiting.isEmpty else { return }
    guard process != nil else { launch(); return }
    // While a closing helper exits, requests wait for the next one.
    guard ready, input != nil else { return }
    while let index = waiting.firstIndex(where: { $0.operation == "save" }) { send(waiting.remove(at: index)) }
    if !sent.values.contains(where: { $0.operation != "save" }),
       let index = waiting.firstIndex(where: { $0.priority == .normal }) ?? waiting.indices.first {
      send(waiting.remove(at: index))
    }
  }

  private func send(_ request: Request) {
    sent[request.id] = request
    var message = request.body
    message["id"] = request.id; message["op"] = request.operation
    write(message)
  }

  private func write(_ message: [String: Any]) {
    guard let input, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
    data.append(10)
    do { try input.write(contentsOf: data) } catch { terminate() }
  }

  // MARK: Process

  private func launch() {
    guard FileManager.default.isExecutableFile(atPath: helper.path) else {
      fail(waiting, with: AndroidMTP.failure(code: "missingHelper")); waiting = []; return
    }
    let process = Process(), stdin = Pipe(), stdout = Pipe()
    process.executableURL = helper
    process.arguments = ["serve", device]
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    // A helper that exits early must not raise SIGPIPE in the application.
    _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    do { try process.run() } catch {
      fail(waiting, with: AndroidMTP.failure(code: "")); waiting = []; return
    }
    try? stdin.fileHandleForReading.close()
    try? stdout.fileHandleForWriting.close()
    generation += 1
    self.process = process; input = stdin.fileHandleForWriting
    ready = false; startupError = nil; timedOut = false
    launchedAt = ProcessInfo.processInfo.systemUptime; lastMessage = launchedAt
    let reader = stdout.fileHandleForReading, current = generation
    let thread = Thread { [weak self] in self?.read(reader, generation: current) }
    thread.name = "AndroidSession reader"
    thread.start()
    startTimer()
  }

  private func read(_ handle: FileHandle, generation: Int) {
    var buffer = Data()
    var bytes = [UInt8](repeating: 0, count: 256 * 1024)
    // FileHandle.read(upToCount:) waits for a full buffer; read(2) returns what is available.
    while true {
      let count = bytes.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { break }
      buffer.append(contentsOf: bytes[0..<count])
      var start = buffer.startIndex
      while let newline = buffer[start...].firstIndex(of: 10) {
        let line = Data(buffer[start..<newline])
        start = buffer.index(after: newline)
        queue.async { self.receive(line, generation: generation) }
      }
      buffer.removeSubrange(buffer.startIndex..<start)
      if buffer.count > 256 * 1024 * 1024 { break }
    }
    try? handle.close()
    queue.async { self.ended(generation: generation) }
  }

  private func receive(_ line: Data, generation: Int) {
    guard generation == self.generation, let envelope = try? JSONDecoder().decode(Envelope.self, from: line) else { return }
    lastMessage = ProcessInfo.processInfo.systemUptime
    if envelope.ready == true { ready = true; pump(); return }
    guard let id = envelope.id else { startupError = envelope.error; return }
    guard let request = sent[id] else { return }
    if var progress = envelope.progress {
      progress.bytesPerSecond = request.rate.sample(source: URL(fileURLWithPath: "/android/\(id)"), mode: .system,
        completed: Int64(clamping: progress.bytes), at: lastMessage)
      request.progress?(progress)
      return
    }
    sent[id] = nil
    if let error = envelope.error {
      request.continuation.resume(throwing: error == "cancelled" || request.cancelSentAt != nil
        ? CancellationError() : AndroidMTP.failure(code: error))
    } else {
      request.continuation.resume(returning: line)
    }
    pump()
  }

  private func ended(generation: Int) {
    guard generation == self.generation else { return }
    let connected = ready
    process = nil; input = nil; ready = false
    timer?.cancel(); timer = nil
    let error = AndroidMTP.failure(code: timedOut ? "timeout" : startupError ?? "disconnected")
    let stopped = stopping
    stopping = false
    for request in sent.values.sorted(by: { $0.id > $1.id }) {
      if request.cancelSentAt != nil || stopped { request.continuation.resume(throwing: CancellationError()) }
      else if connected, !timedOut, request.operation != "save", request.attempts == 0 {
        // The helper also ends its session after a transfer that could not stop cleanly;
        // browsing requests are retried once on a new session.
        request.attempts += 1; waiting.insert(request, at: 0)
      } else { request.continuation.resume(throwing: error) }
    }
    sent = [:]
    if connected { pump() } else { fail(waiting, with: error); waiting = [] }
  }

  private func fail(_ requests: [Request], with error: Error) {
    for request in requests { request.continuation.resume(throwing: error) }
  }

  private func startTimer() {
    timer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 2, repeating: 2)
    timer.setEventHandler { [weak self] in self?.tick() }
    timer.resume()
    self.timer = timer
  }

  private func tick() {
    guard process != nil else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if !ready {
      if now - launchedAt > connectTimeout { timedOut = true; terminate() }
    } else if sent.values.contains(where: { $0.cancelSentAt.map { now - max($0, lastMessage) > stallTimeout } ?? false }) {
      // Only a helper that has gone silent: killing one mid-transfer leaves Android phones
      // unresponsive until they are reconnected, so a cancel that is still reporting progress waits.
      terminate()
    } else if !sent.isEmpty, now - lastMessage > responseTimeout {
      timedOut = true; terminate()
    } else if sent.isEmpty, waiting.isEmpty, now - lastActivity > idleTimeout {
      closeInput()  // Leave the phone to other applications while idle.
    }
  }

  private func closeInput() {
    guard let process else { return }
    try? input?.close()
    input = nil
    // The helper ends its session when stdin closes, after any transfer step in flight.
    watchClosing(process, since: ProcessInfo.processInfo.systemUptime)
  }

  /// Forces a closing helper only once it has gone quiet: at once when idle, but a
  /// transfer that is still reporting progress is never cut off mid-stream.
  private func watchClosing(_ process: Process, since closedAt: TimeInterval) {
    queue.asyncAfter(deadline: .now() + 2) { [weak self] in
      guard let self, self.process === process, process.isRunning else { return }
      let quiet = ProcessInfo.processInfo.systemUptime - max(closedAt, self.lastMessage)
      if quiet > (self.sent.isEmpty ? 5 : self.stallTimeout) { self.terminate() }
      else { self.watchClosing(process, since: closedAt) }
    }
  }

  private func terminate() {
    guard let process, process.isRunning else { return }
    kill(process.processIdentifier, SIGKILL)
  }
}
