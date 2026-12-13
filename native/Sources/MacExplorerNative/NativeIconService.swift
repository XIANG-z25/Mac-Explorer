import AppKit
import ExplorerCore

final class NativeIconService {
  private var process: Process?
  private var input: FileHandle?
  private var output: FileHandle?
  private var buffer = Data()
  private var requests: [Int: (NSImage?) -> Void] = [:]
  private var nextID = 0
  /// Identifies the running worker, so late output or exit of a replaced one is ignored.
  private var generation = 0

  func request(path: String, pixels: Int, completion: @escaping (NSImage?) -> Void) {
    var requestID: Int?
    do {
      if process == nil { try start() }
      nextID += 1; let id = nextID, worker = generation; requestID = id; requests[id] = completion
      var data = try JSONSerialization.data(withJSONObject: ["id": id, "path": path, "pixels": pixels]); data.append(10)
      try input?.write(contentsOf: data)
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
        guard let self, let callback = self.requests.removeValue(forKey: id) else { return }
        callback(nil)
        // The worker answers in order, so an unanswered request means it is stuck, for
        // example on an unresponsive share. Replace it; otherwise every later icon of
        // the session would wait behind it.
        if self.generation == worker, let stuck = self.process { self.stop(); stuck.terminate() }
      }
    } catch {
      if let requestID { requests.removeValue(forKey: requestID) }
      completion(nil)
    }
  }
  private func start() throws {
    guard let executable = Bundle.main.url(forResource: "file-icon", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
    let worker = Process(), stdin = Pipe(), stdout = Pipe()
    worker.executableURL = executable; worker.standardInput = stdin; worker.standardOutput = stdout; worker.standardError = FileHandle.nullDevice
    // A worker that crashes (for example in a thumbnail decoder) closes its end before
    // the termination handler runs; a write then must fail, not raise SIGPIPE in the app.
    _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading
    generation += 1; let current = generation
    stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      DispatchQueue.main.async { [weak self] in guard let self, self.generation == current else { return }; self.receive(data) }
    }
    worker.terminationHandler = { [weak self] _ in DispatchQueue.main.async { guard let self, self.generation == current else { return }; self.stop() } }
    try worker.run(); process = worker
  }
  private func receive(_ data: Data) {
    guard !data.isEmpty else { return }; buffer.append(data)
    while let end = buffer.firstIndex(of: 10) {
      let line = buffer[..<end]; buffer.removeSubrange(...end)
      guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = object["id"] as? Int else { continue }
      var image: NSImage?
      if let text = object["data"] as? String, let comma = text.firstIndex(of: ","), let png = Data(base64Encoded: String(text[text.index(after: comma)...])) { image = NSImage(data: png) }
      requests.removeValue(forKey: id)?(image)
    }
  }
  private func stop() {
    generation += 1
    output?.readabilityHandler = nil; output = nil; input = nil; process = nil; buffer.removeAll()
    let callbacks = requests.values; requests.removeAll(); callbacks.forEach { $0(nil) }
  }
  deinit { output?.readabilityHandler = nil; try? input?.close(); process?.terminate() }
}
