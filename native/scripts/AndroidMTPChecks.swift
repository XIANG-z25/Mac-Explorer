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
    // Mirrors AndroidReader: `devices`, and `serve <device>` speaking JSON lines.
    let script = #"""
    #!/usr/bin/python3
    import sys,json,os,time,base64
    args=sys.argv[1:]
    base=sys.argv[0]
    def log(name,text):
      with open(base+name,'a') as f: f.write(text+'\n')
    def out(obj):
      sys.stdout.write(json.dumps(obj)+'\n'); sys.stdout.flush()
    def item(i,n,d=False,size=7): return dict(id=i,name=n,directory=d,**({} if d else dict(size=size)),modified=1700000000+i)
    tree={4294967295:[item(2,'中文 文件.txt'),item(1,'Folder',True),item(1000,'Large',True),item(50,'slow.bin',size=4096)],
      1:[item(3,'data.bin'),item(6,'Sub',True)],6:[item(7,'deep.txt')],8:[item(3,'ok.bin'),item(5,'broken.bin')],
      99:[item(4,'../escape')],98:[item(3,'a'),item(3,'b')],60:[item(3,'after-crash.bin')]}
    def children(parent): return tree.get(parent,[item(5,'broken.bin')])
    def valid(n): return n not in ('','.','..') and '/' not in n and len(n.encode())<=255
    if args[0]=='devices':
      print(json.dumps([dict(id='test-phone',name='Android USB 1')])); sys.exit(0)
    if args[0]!='serve' or args[1]!='test-phone':
      out(dict(error='deviceUnavailable')); sys.exit(1)
    log('.launches','serve')
    out(dict(ready=True))
    while True:
      line=sys.stdin.readline()
      if not line: break
      r=json.loads(line); op=r['op']; i=r['id']
      if op=='cancel': continue
      log('.calls',op)
      if op=='info':
        out(dict(id=i,result=dict(name='Pixel Test',model='P1',manufacturer='Google',storages=[dict(id=7,name='Internal',capacity=100,free=50)])))
      elif op=='list':
        p=r['parent']
        if p==60 and not os.path.exists(base+'.crashed'):
          open(base+'.crashed','w').close(); os._exit(3)
        if p==1000:
          out(dict(id=i,result=dict(complete=False,items=[dict(id=k,name='IMG_%04d.jpg'%k,directory=False) for k in range(2000,2010)])))
        else:
          out(dict(id=i,result=dict(complete=True,items=children(p))))
      elif op=='details':
        out(dict(id=i,result=[[k,k*10,1700000000+k] for k in range(2000,2010)]))
      elif op=='thumbnail':
        time.sleep(0.05)
        if r['object']==2: out(dict(id=i,result=dict(data=base64.b64encode(b'thumb').decode())))
        else: out(dict(id=i,error='noThumbnail'))
      elif op=='save':
        seen=set(); total=[0]
        def save(obj,directory,name,parent,depth):
          if depth>=128 or not valid(name) or obj in seen: raise RuntimeError('invalidTree')
          seen.add(obj); path=os.path.join(parent,name)
          if not directory:
            try: f=open(path,'xb')
            except OSError: raise RuntimeError('destinationUnavailable')
            with f: f.write(b'fixture')
            if obj==5: os.unlink(path); raise RuntimeError('readUnavailable')
            if obj==50:
              out(dict(id=i,progress=dict(bytes=7,total=4096,files=0,totalFiles=1)))
              cancel=json.loads(sys.stdin.readline())
              os.unlink(path)
              if cancel.get('op')=='cancel': raise RuntimeError('cancelled')
              raise RuntimeError('readUnavailable')
            if obj in (51,52):
              # 51 finishes its current step after a cancel while reporting; 52 goes silent.
              out(dict(id=i,progress=dict(bytes=7,total=4096,files=0,totalFiles=1)))
              sys.stdin.readline()
              if obj==52: time.sleep(30)
              for k in range(15):
                time.sleep(0.3); out(dict(id=i,progress=dict(bytes=8+k,total=4096,files=0,totalFiles=1)))
              os.unlink(path); raise RuntimeError('cancelled')
            total[0]+=7
            out(dict(id=i,progress=dict(bytes=total[0],total=total[0],files=1,totalFiles=1)))
            return
          try: os.mkdir(path)
          except OSError: raise RuntimeError('destinationUnavailable')
          for child in children(obj): save(child['id'],child['directory'],child['name'],path,depth+1)
        try:
          for entry in r['items']: save(entry['object'],entry['directory'],entry['name'],r['destination'],0)
          out(dict(id=i,result=dict(bytes=total[0],files=1)))
        except RuntimeError as error: out(dict(id=i,error=str(error)))
      else: out(dict(id=i,error='invalidRequest'))
    """#
    try script.write(to: helper, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let client = AndroidMTP(helper: helper)
    var count = 0
    func check(_ value: Bool, _ title: String) throws {
      guard value else { throw NSError(domain: "AndroidMTPChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: title]) }
      count += 1; print("PASS Android: " + title)
    }
    func lines(_ suffix: String) -> [String] {
      ((try? String(contentsOfFile: helper.path + suffix, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func expectFailure(_ title: String, where condition: (Error) -> Bool = { _ in true }, _ body: () async throws -> Void) async throws {
      do { try await body(); throw NSError(domain: "UnexpectedSuccess", code: 1) }
      catch { try check((error as NSError).domain != "UnexpectedSuccess" && condition(error), title) }
    }

    let phone = try client.devices()[0]
    try check(phone.id == "test-phone", "Devices are listed without opening a session")
    let session = client.session(for: phone)
    let info = try await session.info()
    try check(info.displayName == "Pixel Test" && info.storages.first?.id == 7 && info.storages.first?.free == 50, "Phone name and storage are decoded")
    let top = try await session.list(storage: 7, parent: UInt32.max)
    let items = top.items
    try check(top.complete && items.count == 4 && items[0].name == "中文 文件.txt" && items[0].size == 7
      && items[0].modified == Date(timeIntervalSince1970: 1_700_000_002), "Unicode listing with sizes and dates")
    let large = try await session.list(storage: 7, parent: 1000)
    try check(!large.complete && large.items.allSatisfy { $0.size == nil }, "Large folders list names before details")
    let details = try await session.details(storage: 7, parent: 1000)
    try check(details[2003]?.size == 20030 && details[2003]?.modified == Date(timeIntervalSince1970: 1_700_002_003), "Details fill in sizes and dates")
    try check(lines(".launches").count == 1, "Requests share one USB session")

    for parent: UInt32 in [98, 99] {
      try await expectFailure("Duplicate identifiers and unsafe names are rejected") { _ = try await session.list(storage: 7, parent: parent) }
    }

    let out = root.appendingPathComponent("saved")
    try fm.createDirectory(at: out, withIntermediateDirectories: false)
    let file = items.first { $0.name == "中文 文件.txt" }!, folder = items.first { $0.name == "Folder" }!
    let progress = ProgressLog()
    let saved = try await session.save([file], storage: 7, parent: UInt32.max, to: out) { progress.add($0) }
    try check(saved.count == 1 && (try Data(contentsOf: saved[0])) == Data("fixture".utf8), "File import preserves bytes")
    try check(progress.last?.totalFiles == 1 && progress.last?.bytes == 7, "Save reports progress")
    let callsBefore = lines(".calls").count
    let savedFolder = try await session.save([folder], storage: 7, parent: UInt32.max, to: out)
    try check(try Data(contentsOf: savedFolder[0].appendingPathComponent("data.bin")) == Data("fixture".utf8)
      && (try Data(contentsOf: savedFolder[0].appendingPathComponent("Sub/deep.txt"))) == Data("fixture".utf8), "Recursive directory import")
    try check(Array(lines(".calls").dropFirst(callsBefore)) == ["save"], "A nested folder is saved with one request")
    let again = try await session.save([file], storage: 7, parent: UInt32.max, to: out)
    try check(again[0].lastPathComponent != file.name && (try Data(contentsOf: saved[0])) == Data("fixture".utf8)
      && (try Data(contentsOf: again[0])) == Data("fixture".utf8), "Existing files are kept; the copy gets a new name")
    let renamed = try await session.save([file], storage: 7, parent: UInt32.max, to: out, names: ["Dropped.txt"])
    try check(renamed[0].lastPathComponent == "Dropped.txt", "A drop target can choose the saved name")
    for (id, name) in [(UInt32(8), "Partly broken"), (98, "Duplicates")] {
      try await expectFailure("A folder with a failed or duplicate item is not published: " + name,
        where: { _ in !fm.fileExists(atPath: out.appendingPathComponent(name).path) }) {
        _ = try await session.save([AndroidItem(id: id, name: name, directory: true)], storage: 7, parent: UInt32.max, to: out)
      }
    }
    try await expectFailure("Unsafe local names are refused before reading") {
      _ = try await session.save([file], storage: 7, parent: UInt32.max, to: out, names: ["../x"])
    }

    let slow = items.first { $0.name == "slow.bin" }!
    let started = DispatchSemaphore(value: 0)
    let transfer = Task { try await session.save([slow], storage: 7, parent: UInt32.max, to: out) { _ in started.signal() } }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { started.wait(); done.resume() } }
    transfer.cancel()
    try await expectFailure("Cancelling stops the transfer and publishes nothing",
      where: { $0 is CancellationError && !fm.fileExists(atPath: out.appendingPathComponent("slow.bin").path) }) { _ = try await transfer.value }
    try check(try fm.contentsOfDirectory(atPath: out.path).allSatisfy { !$0.hasPrefix(".mac-explorer-android-") },
      "Staging folders are removed after success, failure and cancellation")
    let afterCancel = try await session.list(storage: 7, parent: 1)
    try check(afterCancel.items.count == 2, "The session keeps working after a cancelled transfer")

    let queued = Task { try await session.thumbnail(2) }
    queued.cancel()
    try await expectFailure("A cancelled request is not left waiting", where: { $0 is CancellationError }) { _ = try await queued.value }

    let callsBeforeThumbs = lines(".calls").count
    let thumbs = (0..<4).map { index in Task { try? await session.thumbnail(index == 0 ? 2 : 9) } }
    try await Task.sleep(nanoseconds: 10_000_000)
    let browse = try await session.list(storage: 7, parent: 6)
    for task in thumbs { _ = await task.value }
    let order = Array(lines(".calls").dropFirst(callsBeforeThumbs))
    try check(browse.items.first?.name == "deep.txt" && (order.firstIndex(of: "list") ?? 9) <= 1, "Browsing is answered before queued thumbnails")
    try check(try await session.thumbnail(2) == Data("thumb".utf8), "Thumbnails are returned as image data")
    try await expectFailure("Items without a phone preview report it",
      where: { ($0 as NSError).code == AndroidMTP.ErrorCode.noThumbnail.rawValue }) { _ = try await session.thumbnail(9) }

    let launchesBefore = lines(".launches").count
    let recovered = try await session.list(storage: 7, parent: 60)
    try check(recovered.items.first?.name == "after-crash.bin" && lines(".launches").count == launchesBefore + 1,
      "A browsing request is retried once on a new session after the helper exits")

    let patient = AndroidSession(helper: helper, device: phone.id, stallTimeout: 2)
    _ = try await patient.info()
    let patientLaunches = lines(".launches").count
    for (id, name) in [(UInt32(51), "draining.bin"), (52, "stuck.bin")] {
      let begun = DispatchSemaphore(value: 0)
      let task = Task {
        try await patient.save([AndroidItem(id: id, name: name, directory: false)], storage: 7, parent: 70, to: out) { _ in begun.signal() }
      }
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { begun.wait(); done.resume() } }
      task.cancel()
      try await expectFailure("A cancelled transfer publishes nothing: " + name,
        where: { $0 is CancellationError && !fm.fileExists(atPath: out.appendingPathComponent(name).path) }) { _ = try await task.value }
      if id == 51 {
        try check(lines(".launches").count == patientLaunches, "A cancelled transfer that still reports progress is not cut off")
      }
    }
    _ = try await patient.info()
    try check(lines(".launches").count == patientLaunches + 1, "A helper that goes silent after a cancel is ended")
    patient.disconnect()

    let idle = AndroidSession(helper: helper, device: phone.id, idleTimeout: 1)
    _ = try await idle.info()
    let idleLaunches = lines(".launches").count
    try await Task.sleep(nanoseconds: 4_000_000_000)
    _ = try await idle.info()
    try check(lines(".launches").count == idleLaunches + 1, "An idle session is released and reopened on demand")
    idle.disconnect(); session.disconnect()

    let missing = AndroidSession(helper: helper, device: "missing-phone")
    try await expectFailure("An unplugged phone reports a disconnection", where: { AndroidMTP.isDisconnected($0) }) { _ = try await missing.info() }
    try check(!AndroidMTP.validName("..") && !AndroidMTP.validName("a/b") && !AndroidMTP.validName("x\0y"), "Device filenames cannot traverse local paths")

    var cache = AndroidDirectoryCache(maximumBytes: 2048, maximumFolders: 2, freshness: 5, lifetime: 30)
    let a = AndroidDirectoryCache.Key(device: phone.id, storage: 7, parent: 1)
    let b = AndroidDirectoryCache.Key(device: phone.id, storage: 7, parent: 2)
    let c = AndroidDirectoryCache.Key(device: phone.id, storage: 8, parent: 1)
    cache.insert(items, for: a, now: 10)
    try check(cache.snapshot(for: a, now: 11)?.items == items, "Cache preserves items")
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

final class ProgressLog: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [AndroidSaveProgress] = []
  func add(_ value: AndroidSaveProgress) { lock.lock(); values.append(value); lock.unlock() }
  var last: AndroidSaveProgress? { lock.lock(); defer { lock.unlock() }; return values.last }
}
