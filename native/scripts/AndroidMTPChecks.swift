import Foundation
import Darwin

@main
enum AndroidMTPChecks {
  static func main() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("android-mtp-check-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let helper = root.appendingPathComponent("fixture-helper")
    let script = """
    #!/usr/bin/python3
    import sys,json,os
    args=sys.argv[1:]
    with open(sys.argv[0]+'.calls','a') as log: log.write(args[0]+'\\n')
    def item(i,n,d=False): return dict(id=i,name=n,directory=d,size=0 if d else 7)
    tree={4294967295:[item(2,'中文 文件.txt'),item(1,'Folder',True)],1:[item(3,'data.bin'),item(6,'Sub',True)],
      6:[item(7,'deep.txt')],8:[item(3,'ok.bin'),item(5,'broken.bin')],99:[item(4,'../escape')],98:[item(3,'a'),item(3,'b')]}
    def children(parent): return tree.get(parent,[item(5,'broken.bin')])
    def valid(n): return n not in ('','.','..') and '/' not in n and len(n.encode())<=255
    if args[0]=='devices': print(json.dumps([dict(id='test-phone',name='Android')]))
    elif args[0]=='storages': print(json.dumps([dict(id=7,name='Internal')]))
    elif args[0]=='list': print(json.dumps(children(int(args[3]))))
    elif args[0]=='save':
      # Mirrors AndroidReader save: one session, exclusive creation, no overwrite.
      seen=set()
      def save(obj,directory,name,parent,depth):
        if depth>=128 or not valid(name) or obj in seen: raise RuntimeError('invalidTree')
        seen.add(obj); path=os.path.join(parent,name)
        if not directory:
          try: f=open(path,'xb')
          except OSError: raise RuntimeError('destinationUnavailable')
          with f: f.write(b'fixture')
          if obj==5: os.unlink(path); raise RuntimeError('readUnavailable')
          return
        try: os.mkdir(path)
        except OSError: raise RuntimeError('destinationUnavailable')
        for child in children(obj): save(child['id'],child['directory'],child['name'],path,depth+1)
      try: save(int(args[3]),args[4]=='1',args[5],args[6],0)
      except RuntimeError as error: print(json.dumps(dict(error=str(error)))); sys.exit(1)
      print(json.dumps(dict(bytes=7,files=1)))
    else: sys.exit(1)
    """
    try script.write(to: helper, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let client = AndroidMTP(helper: helper)
    var count = 0
    func check(_ value: Bool, _ title: String) throws {
      guard value else { throw NSError(domain: "AndroidMTPChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: title]) }
      count += 1; print("PASS Android: " + title)
    }
    let phone = try client.devices()[0]
    try check(try client.storages(phone)[0].id == 7, "Device and storage JSON are decoded")
    let items = try client.list(phone, storage: 7, parent: UInt32.max)
    try check(items[0].directory && items[1].name == "中文 文件.txt", "Folders-first Unicode listing")
    let out = root.appendingPathComponent("saved")
    try fm.createDirectory(at: out, withIntermediateDirectories: false)
    let file = try client.save(items[1], device: phone, storage: 7, to: out)
    try check(try Data(contentsOf: file) == Data("fixture".utf8), "File import preserves bytes")
    let calls = URL(fileURLWithPath: helper.path + ".calls")
    func launches() -> [String] { ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    let before = launches().count
    let folder = try client.save(items[0], device: phone, storage: 7, to: out)
    try check(try Data(contentsOf: folder.appendingPathComponent("data.bin")) == Data("fixture".utf8)
      && (try Data(contentsOf: folder.appendingPathComponent("Sub/deep.txt"))) == Data("fixture".utf8), "Recursive directory import")
    try check(Array(launches().dropFirst(before)) == ["save"], "A nested folder is saved with one helper launch")
    for (id, name) in [(UInt32(8), "Partly broken"), (98, "Duplicates")] {
      do {
        _ = try client.save(AndroidItem(id: id, name: name, directory: true, size: 0), device: phone, storage: 7, to: out)
        throw NSError(domain: "UnexpectedSuccess", code: 1)
      } catch {
        try check((error as NSError).domain != "UnexpectedSuccess" && !fm.fileExists(atPath: out.appendingPathComponent(name).path),
          "A folder with a failed or duplicate item is not published: " + name)
      }
    }
    do {
      _ = try client.save(items[1], device: phone, storage: 7, to: out)
      throw NSError(domain: "UnexpectedSuccess", code: 1)
    } catch {
      try check((error as NSError).domain != "UnexpectedSuccess" && (try Data(contentsOf: file)) == Data("fixture".utf8), "Existing destination is never overwritten")
    }
    for parent: UInt32 in [98,99] {
      do {
        _ = try client.list(phone, storage: 7, parent: parent)
        throw NSError(domain: "UnexpectedSuccess", code: 1)
      } catch { try check((error as NSError).domain != "UnexpectedSuccess", "Duplicate identifiers and unsafe names are rejected") }
    }
    let broken = try client.list(phone, storage: 7, parent: 97)[0]
    do {
      _ = try client.save(broken, device: phone, storage: 7, to: out)
      throw NSError(domain: "UnexpectedSuccess", code: 1)
    } catch {
      try check((error as NSError).domain != "UnexpectedSuccess" && !fm.fileExists(atPath: out.appendingPathComponent(broken.name).path), "Partial download never publishes a broken destination")
    }
    try check(try fm.contentsOfDirectory(atPath: out.path).allSatisfy { !$0.hasPrefix(".mac-explorer-android-") }, "Staging directories are cleaned after success and failure")
    let cancelled = Task.detached { try Task.checkCancellation(); return try client.save(broken, device: phone, storage: 7, to: out) }
    cancelled.cancel()
    do { _ = try await cancelled.value; throw NSError(domain:"UnexpectedSuccess",code:1) }
    catch { try check(error is CancellationError, "Cancellation propagates to the transfer") }
    try check(!AndroidMTP.validName("..") && !AndroidMTP.validName("a/b") && !AndroidMTP.validName("x\0y"), "Device filenames cannot traverse local paths")
    var cache = AndroidDirectoryCache(maximumBytes: 2048, maximumFolders: 2, freshness: 5, lifetime: 30)
    let a = AndroidDirectoryCache.Key(device: phone.id, storage: 7, parent: 1)
    let b = AndroidDirectoryCache.Key(device: phone.id, storage: 7, parent: 2)
    let c = AndroidDirectoryCache.Key(device: phone.id, storage: 8, parent: 1)
    cache.insert(items, for: a, now: 10)
    try check(cache.snapshot(for: a, now: 11)?.items == items, "Cache preserves sorted items")
    try check(cache.snapshot(for: a, now: 14)?.needsRefresh == false, "Fresh cache avoids USB")
    try check(cache.snapshot(for: a, now: 15)?.needsRefresh == true, "Stale cache requests refresh")
    try check(cache.snapshot(for: c, now: 15) == nil, "Cache separates storages")
    cache.insert(items, for: b, now: 15)
    _ = cache.snapshot(for: a, now: 16)
    cache.insert(items, for: c, now: 16)
    try check(cache.snapshot(for: b, now: 16) == nil && cache.snapshot(for: a, now: 16) != nil, "Cache evicts least recently used")
    try check(cache.snapshot(for: a, now: 40) == nil, "Expired object IDs are discarded")
    cache.removeAll()
    try check(cache.folderCount == 0 && cache.estimatedBytes == 0, "Refresh clears cache")
    for i in 0..<1000 { cache.insert(items, for: .init(device: phone.id, storage: 7, parent: UInt32(i)), now: 50) }
    try check(cache.folderCount <= 2 && cache.estimatedBytes <= 2048, "Cache stays bounded")
    var tiny = AndroidDirectoryCache(maximumBytes: 0)
    tiny.insert(items, for: a)
    try check(tiny.folderCount == 0, "Oversized listings are not retained")
    cache.insert(items, for: a, now: 100)
    try check(cache.snapshot(for: a, now: 99) == nil, "Clock rollback invalidates entries")
    print("AndroidMTPChecks: \(count) checks passed; synthetic transport only.")
  }
}
