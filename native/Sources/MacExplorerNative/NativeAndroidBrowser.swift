import AppKit
import ExplorerCore
import IOKit
import UniformTypeIdentifiers

/// The Explorer window that shows the phone browser. It owns history, the address bar and
/// search; the browser reports its moves so they become ordinary history entries.
@MainActor
protocol AndroidBrowserOwner: AnyObject {
  /// The browser moved to `url`; `replace` updates the current history entry instead of adding one.
  func androidBrowser(navigatedTo url: URL, replace: Bool)
  func androidBrowserGoBack()
}

/// An Explorer-style browser for an Android phone over MTP, shown inside an Explorer window
/// at explorer://android locations. Object-based phone access stays out of filesystem
/// operations, and the phone is only read: items are saved or opened as copies on this Mac.
/// One browser holds the phone's single MTP session; Explorer windows take turns hosting it.
@MainActor
final class NativeAndroidBrowser: NSObject, NSTableViewDataSource, NSTableViewDelegate,
  NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
  static let shared = NativeAndroidBrowser()

  fileprivate struct Crumb: Equatable { let id: UInt32; let name: String }
  /// A location as written in an explorer://android URL, with the names the address bar shows.
  fileprivate struct Address: Equatable {
    let device: String
    let deviceName: String?
    let storage: UInt32
    let storageName: String?
    let path: [Crumb]
  }
  fileprivate struct Location: Equatable {
    let device: String
    let storage: UInt32
    let path: [Crumb]
    var parent: UInt32 { path.last?.id ?? UInt32.max }
  }
  fileprivate enum SortKey: String, CaseIterable { case name, modified, kind, size }
  fileprivate struct Row: Sendable {
    var item: AndroidItem
    let kind: String
    let type: UTType?
    var thumbnailable: Bool { !item.directory && (type?.conforms(to: .image) == true || type?.conforms(to: .movie) == true) }
  }

  private let client: AndroidMTP
  private let defaults = UserDefaults.standard
  private var session: AndroidSession?
  private var phones: [AndroidDevice] = []
  private var phoneNames: [String: String] = [:]
  private var storages: [AndroidStorage] = []
  private var location: Location?
  let root = ExplorerRootView()
  var window: NSWindow? { root.window }
  private(set) weak var owner: AndroidBrowserOwner?
  /// The location an Explorer window asked for, applied once the phone's storage is known.
  private var pending: Address?
  private var pendingSet = false
  private var idleDisconnect: DispatchWorkItem?
  private var allRows: [Row] = []
  private var sortedRows: [Row] = []
  private var rows: [Row] = []
  private var listingComplete = true
  private var cache = AndroidDirectoryCache()
  private var sortKey: SortKey
  private var ascending: Bool
  private var gridMode: Bool
  private var filter = ""
  private var generation = 0
  private var sortGeneration = 0
  private var deviceTask: Task<Void, Never>?
  private var infoTask: Task<Void, Never>?
  private var listTask: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?
  private var sortTask: Task<Void, Never>?
  private var thumbnailTask: Task<Void, Never>?
  private var deviceRefresh: DispatchWorkItem?
  private var thumbnailWork: DispatchWorkItem?
  private let thumbnails = NSCache<NSNumber, NSImage>()
  private var noThumbnail = Set<UInt32>()
  private var transfers: [UUID: Transfer] = [:]
  private var usbMonitor: USBDeviceMonitor?
  private var kinds: [String: (String, UTType?)] = [:]
  private var icons: [String: NSImage] = [:]
  private var loading = false
  /// Phones (by USB vendor and product) whose session could not be opened. A phone that
  /// refuses a session often re-enumerates, so it is not retried until a manual refresh,
  /// a device choice, or a replug that leaves no phone attached for a moment.
  private var failedDevices = Set<String>()
  private static func identity(_ device: String) -> String { device.split(separator: "-").suffix(2).joined(separator: "-") }

  private struct Transfer {
    let task: Task<Void, Never>
    var progress: AndroidSaveProgress?
  }

  private let devicePopup = NSPopUpButton()
  private let storagePopup = NSPopUpButton()
  private let saveButton = ExplorerButton(title: NL("保存到"), icon: "download", dropdown: true)
  private let sortButton = ExplorerButton(title: NL("排序方式"), icon: "sort", dropdown: true)
  private let detailsButton = ExplorerButton(icon: "list")
  private let gridButton = ExplorerButton(icon: "grid")
  private let table = AndroidTableView()
  private let collection = AndroidCollectionView()
  private let scroll = ExplorerScrollView()
  private let message = label("", color: ExplorerPalette.secondary)
  private let status = label("", color: ExplorerPalette.secondary)
  private let transferStatus = label("", color: ExplorerPalette.secondary)
  private let progressBar = NSProgressIndicator()
  private let cancelTransfers = ExplorerButton(icon: "close")
  private let dateFormatter = DateFormatter()

  /// Phone items dragged from the phone browser onto an Explorer window.
  static func drag(of info: NSDraggingInfo) -> AndroidDrag? {
    (info.draggingSource as? AndroidDragSource)?.activeAndroidDrag
  }

  private override init() {
    client = AndroidMTP(helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/android-reader"))
    sortKey = SortKey(rawValue: UserDefaults.standard.string(forKey: "AndroidSortKey") ?? "") ?? .name
    ascending = UserDefaults.standard.object(forKey: "AndroidSortAscending") as? Bool ?? true
    gridMode = UserDefaults.standard.bool(forKey: "AndroidGridView")
    super.init()
    thumbnails.countLimit = 800
    dateFormatter.dateFormat = "yyyy/M/d HH:mm"; dateFormatter.locale = NativeLanguage.formatLocale
    buildViews()
  }
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Layout

  private func buildViews() {
    let root = root
    for view in [devicePopup, storagePopup, saveButton, sortButton,
      detailsButton, gridButton, scroll, message, status, transferStatus, progressBar, cancelTransfers] { root.addSubview(view) }
    detailsButton.toolTip = NL("详细信息"); gridButton.toolTip = NL("大图标"); cancelTransfers.toolTip = NL("取消")
    saveButton.onPress = { [weak self] in self?.showSaveMenu() }
    sortButton.onPress = { [weak self] in self?.showSortMenu() }
    detailsButton.onPress = { [weak self] in self?.setGridMode(false) }
    gridButton.onPress = { [weak self] in self?.setGridMode(true) }
    cancelTransfers.onPress = { [weak self] in self?.cancelAllTransfers() }
    devicePopup.target = self; devicePopup.action = #selector(changeDevice)
    storagePopup.target = self; storagePopup.action = #selector(changeStorage)
    progressBar.style = .bar; progressBar.isIndeterminate = false; progressBar.minValue = 0; progressBar.maxValue = 1
    message.alignment = .center; message.maximumNumberOfLines = 3; message.lineBreakMode = .byWordWrapping
    configureTable(); configureCollection()
    scroll.hasVerticalScroller = true; scroll.drawsBackground = false
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    root.onLayout = { [weak self, weak root] in
      guard let self, let root else { return }
      // The Explorer window supplies navigation, the address bar and search; this row holds
      // the phone's own choices.
      let w = root.bounds.width, h = root.bounds.height, top: CGFloat = 46
      self.devicePopup.frame = NSRect(x: 12, y: 8, width: 180, height: 30)
      self.storagePopup.frame = NSRect(x: 198, y: 8, width: 190, height: 30)
      var right = w - 12
      for button in [self.gridButton, self.detailsButton] { button.frame = NSRect(x: right - 34, y: 6, width: 34, height: 34); right -= 36 }
      let sortWidth = self.sortButton.intrinsicContentSize.width, saveWidth = self.saveButton.intrinsicContentSize.width
      self.sortButton.frame = NSRect(x: right - sortWidth - 8, y: 6, width: sortWidth, height: 34); right -= sortWidth + 12
      self.saveButton.frame = NSRect(x: max(396, right - saveWidth), y: 6, width: saveWidth, height: 34)
      self.scroll.frame = NSRect(x: 0, y: top, width: w, height: max(100, h - top - 30))
      self.message.frame = NSRect(x: 40, y: top + max(40, (h - top - 30) / 3), width: max(100, w - 80), height: 60)
      self.status.frame = NSRect(x: 12, y: h - 26, width: max(100, w * 0.45), height: 20)
      let transferWidth = min(420, w * 0.5)
      self.cancelTransfers.frame = NSRect(x: w - 36, y: h - 30, width: 28, height: 28)
      self.progressBar.frame = NSRect(x: w - 36 - 110, y: h - 22, width: 100, height: 12)
      self.transferStatus.frame = NSRect(x: w - 36 - 118 - transferWidth, y: h - 26, width: transferWidth, height: 20)
      self.transferStatus.alignment = .right
    }
    updateViewMode(); updateNavigation(); updateTransferStatus()
  }

  private func configureTable() {
    let columns: [(SortKey, String, CGFloat)] = [(.name, NL("名称"), 380), (.modified, NL("修改日期"), 160), (.kind, NL("类型"), 150), (.size, NL("大小"), 110)]
    for (key, title, width) in columns {
      let column = NSTableColumn(identifier: .init(key.rawValue))
      column.title = title; column.width = width; column.minWidth = 60
      let header = ExplorerHeaderCell(textCell: title)
      header.alignment = key == .size ? .right : .left
      if key == .name { header.textLeading = 40 }
      column.headerCell = header
      column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key != .modified && key != .size)
      table.addTableColumn(column)
    }
    table.headerView = ExplorerTableHeaderView()
    table.delegate = self; table.dataSource = self; table.allowsMultipleSelection = true
    table.rowHeight = max(30, ExplorerTypography.rowHeight); table.intercellSpacing = .zero
    table.backgroundColor = ExplorerPalette.surface; table.style = .plain; table.focusRingType = .none
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.target = self; table.doubleAction = #selector(tableDoubleClicked)
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    table.setDraggingSourceOperationMask(.copy, forLocal: true)
    table.onOpen = { [weak self] in self?.openSelection() }
    table.onBack = { [weak self] in self?.owner?.androidBrowserGoBack() }
    table.menu = itemMenu()
    updateSortIndicators()
  }

  private func configureCollection() {
    let layout = NSCollectionViewFlowLayout()
    layout.itemSize = NSSize(width: 116, height: 132)
    layout.minimumInteritemSpacing = 4; layout.minimumLineSpacing = 6
    layout.sectionInset = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    collection.collectionViewLayout = layout
    collection.register(AndroidGridItem.self, forItemWithIdentifier: AndroidGridItem.identifier)
    collection.dataSource = self; collection.delegate = self
    collection.isSelectable = true; collection.allowsMultipleSelection = true
    collection.backgroundColors = [ExplorerPalette.surface]
    collection.setDraggingSourceOperationMask(.copy, forLocal: false)
    collection.setDraggingSourceOperationMask(.copy, forLocal: true)
    collection.onOpen = { [weak self] in self?.openSelection() }
    collection.onBack = { [weak self] in self?.owner?.androidBrowserGoBack() }
    collection.menu = itemMenu()
  }

  private func setGridMode(_ grid: Bool) {
    guard grid != gridMode else { return }
    let selected = selectedIDs()
    gridMode = grid; defaults.set(grid, forKey: "AndroidGridView")
    updateViewMode()
    reloadContent(selecting: selected)
  }

  private func updateViewMode() {
    detailsButton.active = !gridMode; gridButton.active = gridMode
    scroll.documentView = gridMode ? collection : table
    scrollToTop()
    window?.makeFirstResponder(gridMode ? collection : table)
  }

  /// The table's pinned header occupies the negative part of the clip coordinates, so the
  /// list's top is above zero; scrolling to zero would hide the first row under the header.
  private func scrollToTop() {
    if !gridMode { scroll.layoutSubtreeIfNeeded() }
    let top = gridMode ? 0 : -(table.headerView?.frame.height ?? 0)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: top)); scroll.reflectScrolledClipView(scroll.contentView)
  }

  // MARK: Devices

  private func startMonitoring() {
    if usbMonitor == nil { usbMonitor = USBDeviceMonitor { [weak self] in self?.scheduleDeviceRefresh() } }
  }

  private func stopMonitoring() {
    usbMonitor?.stop(); usbMonitor = nil
  }

  /// USB plug and unplug events arrive in bursts; list devices once they settle.
  private func scheduleDeviceRefresh() {
    deviceRefresh?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.refreshDevices(automatic: true) }
    deviceRefresh = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
  }

  private func refreshDevices(automatic: Bool) {
    let client = client
    if !automatic { failedDevices = [] }
    if phones.isEmpty { showMessage(NL("正在查找手机…")) }
    deviceTask?.cancel()
    deviceTask = Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) { Result { try client.devices() } }.value
      guard let self, !Task.isCancelled else { return }
      switch result {
      case .success(let found): self.applyDevices(found)
      case .failure(let error):
        if !automatic || self.session == nil { self.showMessage(error.localizedDescription) }
      }
    }
  }

  private func applyDevices(_ found: [AndroidDevice]) {
    phones = found.map { AndroidDevice(id: $0.id, name: phoneNames[$0.id] ?? $0.name) }
    rebuildDevicePopup()
    if let session, !phones.contains(where: { $0.id == session.device }) {
      disconnect()
      showMessage(phones.isEmpty ? NL("手机已断开连接。") : "")
    }
    if phones.isEmpty { failedDevices = [] }
    if session == nil, let first = phones.first(where: { !failedDevices.contains(Self.identity($0.id)) }) { connect(first) }
    else if phones.isEmpty { showMessage(NL("未发现手机。请解锁并选择 USB 文件传输。")) }
  }

  private func rebuildDevicePopup() {
    devicePopup.removeAllItems()
    devicePopup.addItems(withTitles: phones.map(\.name))
    if let session, let index = phones.firstIndex(where: { $0.id == session.device }) { devicePopup.selectItem(at: index) }
    devicePopup.isEnabled = !phones.isEmpty
  }

  @objc private func changeDevice() {
    guard phones.indices.contains(devicePopup.indexOfSelectedItem) else { return }
    let device = phones[devicePopup.indexOfSelectedItem]
    guard device.id != session?.device else { return }
    failedDevices.remove(Self.identity(device.id))
    connect(device)
  }

  private func connect(_ device: AndroidDevice) {
    disconnect()
    session = client.session(for: device)
    rebuildDevicePopup()
    showMessage(NL("正在读取手机存储…"))
    loadInfo()
  }

  private func disconnect() {
    cancelAllTransfers()
    for task in [infoTask, listTask, detailTask, sortTask, thumbnailTask] { task?.cancel() }
    generation += 1
    session?.disconnect(); session = nil
    storages = []; storagePopup.removeAllItems(); location = nil
    allRows = []; sortedRows = []; rows = []; cache.removeAll(); thumbnails.removeAllObjects(); noThumbnail = []
    table.reloadData(); collection.reloadData()
    updateNavigation(); updateStatus()
  }

  private func loadInfo() {
    guard let session else { return }
    infoTask?.cancel()
    infoTask = Task { [weak self] in
      do {
        let info = try await session.info()
        guard let self, self.session === session else { return }
        if let name = info.displayName {
          self.phoneNames[session.device] = name
          self.phones = self.phones.map { $0.id == session.device ? AndroidDevice(id: $0.id, name: name) : $0 }
          self.rebuildDevicePopup()
        }
        self.applyStorages(info.storages)
      } catch is CancellationError {
      } catch {
        guard let self, self.session === session else { return }
        self.failed(error)
      }
    }
  }

  private func applyStorages(_ found: [AndroidStorage]) {
    storages = found
    storagePopup.removeAllItems()
    storagePopup.addItems(withTitles: found.map(\.name))
    storagePopup.isEnabled = !found.isEmpty
    guard !found.isEmpty else {
      // Android reports storage only while the phone is unlocked.
      showMessage(NL("手机未提供可访问的存储。") + "\n" + NL("请解锁手机并选择 USB 文件传输。"))
      let current = session
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
        guard let self, self.session === current, self.storages.isEmpty, self.window?.isVisible == true else { return }
        self.loadInfo()
      }
      return
    }
    let storage = found.first(where: { $0.id == location?.storage }) ?? found[0]
    storagePopup.selectItem(at: found.firstIndex(where: { $0.id == storage.id }) ?? 0)
    if pendingSet { applyPending() }
    else if location?.storage != storage.id, let session {
      let target = Location(device: session.device, storage: storage.id, path: [])
      navigate(to: target, notify: false)
      owner?.androidBrowser(navigatedTo: url(for: target), replace: true)
    }
  }

  @objc private func changeStorage() {
    guard let session, storages.indices.contains(storagePopup.indexOfSelectedItem) else { return }
    let storage = storages[storagePopup.indexOfSelectedItem]
    guard storage.id != location?.storage else { return }
    navigate(to: Location(device: session.device, storage: storage.id, path: []))
  }

  // MARK: Navigation

  /// Shows `target`. Moves made here are reported to the hosting window as history entries;
  /// moves the window asked for (`notify: false`) are not.
  private func navigate(to target: Location, reveal: UInt32? = nil, notify: Bool = true) {
    location = target
    if let index = storages.firstIndex(where: { $0.id == target.storage }) { storagePopup.selectItem(at: index) }
    filter = ""
    updateNavigation()
    load(reveal: reveal, resetScroll: true)
    if notify { owner?.androidBrowser(navigatedTo: url(for: target), replace: false) }
  }

  /// The child of `target` that leads back to `previous`, to select it after going back or up.
  private func revealID(from previous: Location, in target: Location) -> UInt32? {
    guard previous.storage == target.storage, previous.path.count > target.path.count,
          Array(previous.path.prefix(target.path.count)) == target.path else { return nil }
    return previous.path[target.path.count].id
  }

  private func updateNavigation() {
    saveButton.isEnabled = session != nil && !selectedRows().isEmpty
  }

  private func reload() {
    guard session != nil else { refreshDevices(automatic: false); return }
    if let location { cache.remove(key(for: location)) }
    if storages.isEmpty { loadInfo() } else { load(reveal: nil, resetScroll: false) }
  }

  private func key(for location: Location) -> AndroidDirectoryCache.Key {
    AndroidDirectoryCache.Key(device: location.device, storage: location.storage, parent: location.parent)
  }

  // MARK: Listing

  private func load(reveal: UInt32?, resetScroll: Bool) {
    guard let session, let location else { return }
    generation += 1
    let current = generation, key = key(for: location)
    for task in [listTask, detailTask, thumbnailTask] { task?.cancel() }
    let snapshot = cache.snapshot(for: key)
    loading = snapshot == nil
    if let snapshot {
      setRows(snapshot.items, complete: true, reveal: reveal, preserveSelection: !resetScroll, resetScroll: resetScroll)
      if !snapshot.needsRefresh { return }
    } else {
      setRows([], complete: true, reveal: nil, preserveSelection: false, resetScroll: resetScroll)
      showMessage(NL("正在读取…"))
    }
    listTask = Task { [weak self] in
      do {
        let listing = try await session.list(storage: location.storage, parent: location.parent)
        guard let self, self.generation == current else { return }
        self.loading = false
        self.setRows(listing.items, complete: listing.complete, reveal: snapshot == nil ? reveal : nil, preserveSelection: true, resetScroll: false)
        if listing.complete { self.cache.insert(listing.items, for: key) }
        else { self.loadDetails(location, generation: current) }
      } catch is CancellationError {
      } catch {
        guard let self, self.generation == current else { return }
        self.failed(error)
      }
    }
  }

  private func loadDetails(_ location: Location, generation current: Int) {
    guard let session else { return }
    detailTask = Task { [weak self] in
      do {
        let details = try await session.details(storage: location.storage, parent: location.parent)
        guard let self, self.generation == current else { return }
        var items = self.allRows.map(\.item)
        for index in items.indices {
          guard let found = details[items[index].id] else { continue }
          items[index].size = found.size; items[index].modified = found.modified
        }
        self.setRows(items, complete: true, reveal: nil, preserveSelection: true, resetScroll: false)
        self.cache.insert(items, for: self.key(for: location))
      } catch is CancellationError {
      } catch {
        guard let self, self.generation == current else { return }
        self.status.stringValue = error.localizedDescription
      }
    }
  }

  private func failed(_ error: Error) {
    // A failed read may follow an unplug or replug; object IDs must not be reused.
    cache.removeAll(); loading = false
    if AndroidMTP.isDisconnected(error) {
      if let session { failedDevices.insert(Self.identity(session.device)) }
      disconnect()
      showMessage(error.localizedDescription)
      refreshDevices(automatic: true)
    } else {
      setRows([], complete: true, reveal: nil, preserveSelection: false, resetScroll: true)
      showMessage(error.localizedDescription)
    }
  }

  private func setRows(_ items: [AndroidItem], complete: Bool, reveal: UInt32?, preserveSelection: Bool, resetScroll: Bool) {
    let selected = preserveSelection ? selectedIDs() : []
    allRows = items.map(makeRow)
    listingComplete = complete
    applySort(selecting: reveal.map { [$0] } ?? selected, reveal: reveal, resetScroll: resetScroll)
  }

  private func makeRow(_ item: AndroidItem) -> Row {
    if item.directory { return Row(item: item, kind: NL("文件夹"), type: .folder) }
    let ext = (item.name as NSString).pathExtension.lowercased()
    if let known = kinds[ext] { return Row(item: item, kind: known.0, type: known.1) }
    let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
    let kind = type?.localizedDescription ?? (ext.isEmpty ? NL("文件") : NL("{0} 文件", ext.uppercased()))
    kinds[ext] = (kind, type)
    return Row(item: item, kind: kind, type: type)
  }

  private func applySort(selecting selected: Set<UInt32>, reveal: UInt32? = nil, resetScroll: Bool = false) {
    sortGeneration += 1
    let source = allRows, key = sortKey, ascending = ascending, current = sortGeneration
    sortTask?.cancel()
    if source.count < 1500 {
      sortedRows = Self.sorted(source, key: key, ascending: ascending)
      applyFilter(selecting: selected, reveal: reveal, resetScroll: resetScroll)
      return
    }
    if resetScroll {
      // A new large folder: do not leave the previous folder's rows clickable while sorting.
      sortedRows = []; rows = []
      if gridMode { collection.reloadData() } else { table.reloadData() }
    }
    sortTask = Task { [weak self] in
      let sorted = await Task.detached(priority: .userInitiated) { Self.sorted(source, key: key, ascending: ascending) }.value
      guard let self, self.sortGeneration == current else { return }
      self.sortedRows = sorted
      self.applyFilter(selecting: selected, reveal: reveal, resetScroll: resetScroll)
    }
  }

  private func applyFilter(selecting selected: Set<UInt32>, reveal: UInt32? = nil, resetScroll: Bool = false) {
    let filter = filter
    rows = filter.isEmpty ? sortedRows : sortedRows.filter {
      $0.item.name.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }
    reloadContent(selecting: selected, reveal: reveal, resetScroll: resetScroll)
  }

  /// Folders stay first in either direction, as in the file views.
  private nonisolated static func sorted(_ rows: [Row], key: SortKey, ascending: Bool) -> [Row] {
    rows.sorted { a, b in
      if a.item.directory != b.item.directory { return a.item.directory }
      var order: ComparisonResult
      switch key {
      case .name: order = .orderedSame
      case .modified: order = compare(a.item.modified ?? .distantPast, b.item.modified ?? .distantPast)
      case .kind: order = a.kind.localizedStandardCompare(b.kind)
      case .size: order = compare(a.item.size ?? 0, b.item.size ?? 0)
      }
      if order == .orderedSame { order = a.item.name.localizedStandardCompare(b.item.name) }
      if order == .orderedSame { return ascending ? a.item.id < b.item.id : a.item.id > b.item.id }
      return ascending ? order == .orderedAscending : order == .orderedDescending
    }
  }
  private nonisolated static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
    a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
  }

  private func reloadContent(selecting selected: Set<UInt32>, reveal: UInt32? = nil, resetScroll: Bool = false) {
    let indexes = IndexSet(rows.indices.filter { selected.contains(rows[$0].item.id) })
    if gridMode {
      collection.reloadData()
      collection.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
    } else {
      table.reloadData()
      table.selectRowIndexes(indexes, byExtendingSelection: false)
    }
    if let reveal, let row = rows.firstIndex(where: { $0.item.id == reveal }) {
      if gridMode { collection.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .centeredVertically) }
      else { table.scrollRowToVisible(row) }
    } else if resetScroll {
      scrollToTop()
    }
    if !rows.isEmpty { showMessage("") }
    else if loading { showMessage(NL("正在读取…")) }
    else if location != nil { showMessage(filter.isEmpty ? NL("此文件夹为空") : NL("没有匹配的项目")) }
    updateStatus(); updateNavigation(); scheduleThumbnails()
  }

  private func showMessage(_ text: String) {
    message.stringValue = text
    message.isHidden = text.isEmpty
  }

  private func selectedIDs() -> Set<UInt32> { Set(selectedRows().map(\.item.id)) }

  private func selectedRows() -> [Row] {
    let indexes = gridMode ? IndexSet(collection.selectionIndexPaths.map(\.item)) : table.selectedRowIndexes
    return indexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
  }

  private func updateStatus() {
    var text = NL("{0} 个项目", rows.count)
    let selected = selectedRows()
    if !selected.isEmpty {
      text += "    " + NL("已选择 {0} 个项目", selected.count)
      let files = selected.filter { !$0.item.directory }
      if !files.isEmpty, files.allSatisfy({ $0.item.size != nil }) {
        text += " " + ExplorerFormat.size(Int64(clamping: files.reduce(UInt64(0)) { $0 &+ ($1.item.size ?? 0) }))
      }
    }
    status.stringValue = text
    saveButton.isEnabled = session != nil && !selected.isEmpty
  }

  // MARK: Sorting and filtering

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key.flatMap(SortKey.init),
          key != sortKey || descriptor.ascending != ascending else { return }
    setSort(key, ascending: descriptor.ascending)
  }

  private func setSort(_ key: SortKey, ascending: Bool) {
    sortKey = key; self.ascending = ascending
    defaults.set(key.rawValue, forKey: "AndroidSortKey"); defaults.set(ascending, forKey: "AndroidSortAscending")
    updateSortIndicators()
    applySort(selecting: selectedIDs())
  }

  private func updateSortIndicators() {
    if table.sortDescriptors.first?.key != sortKey.rawValue || table.sortDescriptors.first?.ascending != ascending {
      table.sortDescriptors = [NSSortDescriptor(key: sortKey.rawValue, ascending: ascending)]
    }
    for column in table.tableColumns {
      (column.headerCell as? ExplorerHeaderCell)?.ascending = column.identifier.rawValue == sortKey.rawValue ? ascending : nil
    }
    table.headerView?.needsDisplay = true
  }

  private func showSortMenu() {
    let menu = NSMenu()
    let titles: [(SortKey, String)] = [(.name, NL("名称")), (.modified, NL("修改日期")), (.kind, NL("类型")), (.size, NL("大小"))]
    for (key, title) in titles {
      let item = menu.addItem(withTitle: title, action: #selector(sortMenuChosen(_:)), keyEquivalent: "")
      item.target = self; item.representedObject = key.rawValue; item.state = key == sortKey ? .on : .off
    }
    menu.addItem(.separator())
    for (value, title) in [(true, NL("递增")), (false, NL("递减"))] {
      let item = menu.addItem(withTitle: title, action: #selector(sortDirectionChosen(_:)), keyEquivalent: "")
      item.target = self; item.tag = value ? 1 : 0; item.state = value == ascending ? .on : .off
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sortButton.bounds.maxY + 2), in: sortButton)
  }
  @objc private func sortMenuChosen(_ item: NSMenuItem) {
    guard let key = (item.representedObject as? String).flatMap(SortKey.init) else { return }
    setSort(key, ascending: key == sortKey ? ascending : key != .modified && key != .size)
  }
  @objc private func sortDirectionChosen(_ item: NSMenuItem) { setSort(sortKey, ascending: item.tag == 1) }

  /// Filters the current folder with the hosting window's search text.
  func setFilter(_ text: String) {
    let value = text.trimmingCharacters(in: .whitespaces)
    guard value != filter else { return }
    filter = value
    applyFilter(selecting: selectedIDs(), resetScroll: true)
  }

  // MARK: Opening and saving

  @objc private func tableDoubleClicked() {
    guard table.clickedRow >= 0 else { return }
    openSelection()
  }

  private func openSelection() {
    let selected = selectedRows()
    guard !selected.isEmpty, let location else { return }
    if selected.count == 1, selected[0].item.directory {
      let folder = selected[0].item
      navigate(to: Location(device: location.device, storage: location.storage, path: location.path + [Crumb(id: folder.id, name: folder.name)]))
      return
    }
    let files = selected.filter { !$0.item.directory }.prefix(20).map(\.item)
    guard !files.isEmpty else { return }
    // Opened files are copies: changes stay on this Mac.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacExplorer-Android", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    catch { status.stringValue = error.localizedDescription; return }
    save(Array(files), storage: location.storage, parent: location.parent, to: folder, opening: true)
  }

  private func saveDestinations() -> [URL] {
    let manager = FileManager.default
    let remembered = (defaults.stringArray(forKey: "AndroidSaveFolders") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    let standard = [FileManager.SearchPathDirectory.downloadsDirectory, .desktopDirectory, .picturesDirectory]
      .compactMap { manager.urls(for: $0, in: .userDomainMask).first }
    var seen = Set<String>()
    return (remembered + standard).filter { url in
      var directory: ObjCBool = false
      return manager.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue && seen.insert(url.standardizedFileURL.path).inserted
    }
  }

  private func remember(_ folder: URL) {
    var paths = (defaults.stringArray(forKey: "AndroidSaveFolders") ?? []).filter { $0 != folder.path }
    paths.insert(folder.path, at: 0)
    defaults.set(Array(paths.prefix(3)), forKey: "AndroidSaveFolders")
  }

  private func showSaveMenu() {
    guard !selectedRows().isEmpty else { return }
    let menu = saveMenu()
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: saveButton.bounds.maxY + 2), in: saveButton)
  }

  private func saveMenu() -> NSMenu {
    let menu = NSMenu()
    for folder in saveDestinations() {
      let item = menu.addItem(withTitle: FileManager.default.displayName(atPath: folder.path), action: #selector(saveMenuChosen(_:)), keyEquivalent: "")
      item.target = self; item.representedObject = folder; item.toolTip = folder.path
      let icon = NSWorkspace.shared.icon(forFile: folder.path); icon.size = NSSize(width: 16, height: 16); item.image = icon
    }
    menu.addItem(.separator())
    let choose = menu.addItem(withTitle: NL("选择文件夹…"), action: #selector(chooseSaveFolder), keyEquivalent: "")
    choose.target = self
    return menu
  }

  @objc private func saveMenuChosen(_ item: NSMenuItem) {
    guard let folder = item.representedObject as? URL else { return }
    saveSelection(to: folder)
  }

  @objc private func chooseSaveFolder() {
    guard let window, !selectedRows().isEmpty else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
    panel.prompt = NL("保存"); panel.directoryURL = saveDestinations().first
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK, let folder = panel.url else { return }
      self?.saveSelection(to: folder)
    }
  }

  private func saveSelection(to folder: URL) {
    guard let location else { return }
    let items = selectedRows().map(\.item)
    guard !items.isEmpty else { return }
    remember(folder)
    save(items, storage: location.storage, parent: location.parent, to: folder)
  }

  /// Saves on the window's session. Browsing continues while files are copied.
  fileprivate func save(_ items: [AndroidItem], storage: UInt32, parent: UInt32, to folder: URL, names: [String]? = nil,
    opening: Bool = false, completion: ((Error?) -> Void)? = nil) {
    guard let session else { completion?(CancellationError()); return }
    let id = UUID()
    let task = Task { [weak self] in
      var failure: Error?
      do {
        let saved = try await session.save(items, storage: storage, parent: parent, to: folder, names: names) { progress in
          Task { @MainActor in self?.updateTransfer(id, progress) }
        }
        if opening { saved.forEach { NSWorkspace.shared.open($0) } }
        self?.finishTransfer(id, message: opening ? "" : NL("已保存 {0} 项到“{1}”", saved.count, FileManager.default.displayName(atPath: folder.path)))
      } catch {
        failure = error
        self?.finishTransfer(id, message: error is CancellationError ? NL("已取消") : error.localizedDescription)
      }
      completion?(failure)
    }
    transfers[id] = Transfer(task: task)
    transferStatus.stringValue = opening ? NL("正在打开…") : NL("正在保存…")
    updateTransferStatus()
  }

  private func updateTransfer(_ id: UUID, _ progress: AndroidSaveProgress) {
    guard transfers[id] != nil else { return }
    transfers[id]?.progress = progress
    updateTransferStatus()
  }

  private func finishTransfer(_ id: UUID, message: String) {
    transfers[id] = nil
    if transfers.isEmpty { transferStatus.stringValue = message }
    updateTransferStatus()
  }

  private func cancelAllTransfers() {
    for transfer in transfers.values { transfer.task.cancel() }
  }

  private func updateTransferStatus() {
    let active = !transfers.isEmpty
    progressBar.isHidden = !active; cancelTransfers.isHidden = !active
    guard active else { return }
    let progress = transfers.values.compactMap(\.progress)
    guard !progress.isEmpty else { progressBar.isIndeterminate = true; progressBar.startAnimation(nil); return }
    let bytes = progress.reduce(UInt64(0)) { $0 &+ $1.bytes }, total = progress.reduce(UInt64(0)) { $0 &+ $1.total }
    let files = progress.reduce(0) { $0 + $1.files }, totalFiles = progress.reduce(0) { $0 + $1.totalFiles }
    let rate = progress.compactMap(\.bytesPerSecond).reduce(0, +)
    progressBar.stopAnimation(nil); progressBar.isIndeterminate = total == 0
    progressBar.doubleValue = total == 0 ? 0 : Double(bytes) / Double(total)
    var text = NL("正在保存 {0}/{1} 个文件", files, totalFiles) + " · " + ExplorerFormat.size(Int64(clamping: bytes)) + " / " + ExplorerFormat.size(Int64(clamping: total))
    if rate > 0 { text += " · " + NL("{0}/秒", ExplorerFormat.size(Int64(rate))) }
    transferStatus.stringValue = text
  }

  // MARK: Thumbnails

  @objc private func scrolled() { scheduleThumbnails() }

  private func scheduleThumbnails() {
    guard gridMode, session != nil else { return }
    thumbnailWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.loadVisibleThumbnails() }
    thumbnailWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  /// Only items on screen are requested, one at a time behind browsing requests.
  private func loadVisibleThumbnails() {
    guard gridMode, let session else { return }
    let visible = collection.indexPathsForVisibleItems().map(\.item).sorted()
    let wanted = visible.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
      .filter { $0.thumbnailable && thumbnails.object(forKey: NSNumber(value: $0.item.id)) == nil && !noThumbnail.contains($0.item.id) }
      .map(\.item.id)
    thumbnailTask?.cancel()
    guard !wanted.isEmpty else { return }
    let current = generation
    thumbnailTask = Task { [weak self] in
      for id in wanted {
        guard !Task.isCancelled else { return }
        do {
          let data = try await session.thumbnail(id)
          let image = await Task.detached(priority: .utility) { Self.decodeThumbnail(data) }.value
          guard let self, self.generation == current else { return }
          if let image { self.thumbnails.setObject(NSImage(cgImage: image, size: .zero), forKey: NSNumber(value: id)) }
          else { self.noThumbnail.insert(id) }
          self.refreshItem(id)
        } catch is CancellationError {
          return
        } catch {
          guard let self, self.generation == current else { return }
          if AndroidMTP.isDisconnected(error) { return }
          self.noThumbnail.insert(id)
        }
      }
    }
  }

  private nonisolated static func decodeThumbnail(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 256]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private func refreshItem(_ id: UInt32) {
    guard gridMode, let index = rows.firstIndex(where: { $0.item.id == id }) else { return }
    let path = IndexPath(item: index, section: 0)
    guard let item = collection.item(at: path) as? AndroidGridItem else { return }
    configure(item, row: rows[index])
  }

  // MARK: Icons and cells

  private func icon(for row: Row, size: CGFloat) -> NSImage {
    let key = (row.item.directory ? "/" : (row.type?.identifier ?? "")) + "@\(Int(size))"
    if let cached = icons[key] { return cached }
    let image: NSImage
    if row.item.directory { image = ExplorerIcons.folder(size: size) }
    else {
      let source = NSWorkspace.shared.icon(for: row.type ?? .data)
      image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in source.draw(in: rect); return true }
    }
    icons[key] = image
    return image
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FileRowView() }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard rows.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
    let entry = rows[row]
    if identifier.rawValue == SortKey.name.rawValue {
      let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? AndroidNameCell ?? AndroidNameCell()
      cell.identifier = identifier
      cell.icon.image = icon(for: entry, size: 20)
      cell.name.stringValue = entry.item.name; cell.toolTip = entry.item.name
      return cell
    }
    let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? MetadataCell ?? MetadataCell()
    cell.identifier = identifier
    switch identifier.rawValue {
    case SortKey.modified.rawValue: cell.value.stringValue = entry.item.modified.map(dateFormatter.string) ?? ""
    case SortKey.kind.rawValue: cell.value.stringValue = entry.kind
    default: cell.value.stringValue = entry.item.directory ? "" : entry.item.size.map { ExplorerFormat.size(Int64(clamping: $0)) } ?? ""
    }
    cell.value.alignment = identifier.rawValue == SortKey.size.rawValue ? .right : .left
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) { updateStatus() }

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
    rows.indices.contains(row) ? promise(for: rows[row].item) : nil
  }

  func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
    table.activeAndroidDrag = beginDrag(rowIndexes)
  }

  func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    table.activeAndroidDrag = nil
  }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: AndroidGridItem.identifier, for: indexPath)
    if let grid = item as? AndroidGridItem, rows.indices.contains(indexPath.item) { configure(grid, row: rows[indexPath.item]) }
    return item
  }

  private func configure(_ item: AndroidGridItem, row: Row) {
    item.imageView?.image = thumbnails.object(forKey: NSNumber(value: row.item.id)) ?? icon(for: row, size: 72)
    item.textField?.stringValue = row.item.name
    item.view.toolTip = row.item.name
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { updateStatus() }
  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { updateStatus() }
  func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

  func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
    rows.indices.contains(indexPath.item) ? promise(for: rows[indexPath.item].item) : nil
  }

  func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
    collection.activeAndroidDrag = beginDrag(IndexSet(indexPaths.map(\.item)))
  }

  func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
    collection.activeAndroidDrag = nil
  }

  // MARK: Dragging out

  private var pendingPromises: AndroidPromises?

  private func promise(for item: AndroidItem) -> NSPasteboardWriting? {
    guard let location else { return nil }
    let promises: AndroidPromises
    if let pending = pendingPromises, pending.location == location { promises = pending }
    else { promises = AndroidPromises(window: self, location: location); pendingPromises = promises }
    return promises.provider(for: item, type: item.directory ? .folder : makeRow(item).type)
  }

  private func beginDrag(_ indexes: IndexSet) -> AndroidDrag? {
    pendingPromises = nil
    guard let location else { return nil }
    let items = indexes.compactMap { rows.indices.contains($0) ? rows[$0].item : nil }
    return items.isEmpty ? nil : AndroidDrag(window: self, storage: location.storage, parent: location.parent, items: items)
  }

  // MARK: Menus and keys

  private func itemMenu() -> NSMenu {
    let menu = NSMenu(); menu.delegate = self
    return menu
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let clicked = gridMode ? collection.clickedIndex : table.clickedRow
    if clicked >= 0, !selectedRows().contains(where: { rows.indices.contains(clicked) && $0.item.id == rows[clicked].item.id }) {
      if gridMode { collection.selectionIndexPaths = [IndexPath(item: clicked, section: 0)] }
      else { table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false) }
      updateStatus()
    }
    guard !selectedRows().isEmpty else { return }
    let open = menu.addItem(withTitle: NL("打开"), action: #selector(openFromMenu), keyEquivalent: "")
    open.target = self
    let save = menu.addItem(withTitle: NL("保存到"), action: nil, keyEquivalent: "")
    save.submenu = saveMenu()
  }
  @objc private func openFromMenu() { openSelection() }

  // MARK: Hosting

  /// Moves the browser into `container`, which belongs to the Explorer window now showing
  /// the phone. A window that loses it shows its own placeholder until it takes it back.
  func attach(to container: NSView, owner: AndroidBrowserOwner) {
    idleDisconnect?.cancel(); idleDisconnect = nil
    self.owner = owner
    if root.superview !== container {
      let returning = root.superview == nil
      root.removeFromSuperview()
      root.frame = container.bounds; root.autoresizingMask = [.width, .height]
      container.addSubview(root)
      // Storage retries pause while no window shows the phone; resume them on return.
      if returning, session != nil, storages.isEmpty { loadInfo() }
    }
    startMonitoring()
  }

  func owns(_ owner: AndroidBrowserOwner) -> Bool { self.owner === owner }

  /// The window left the phone. The session stays open for a minute so going back is
  /// instant, and while files are still being saved.
  func release(_ owner: AndroidBrowserOwner) {
    guard self.owner === owner else { return }
    self.owner = nil
    root.removeFromSuperview()
    scheduleIdleDisconnect()
  }

  private func scheduleIdleDisconnect() {
    idleDisconnect?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.owner == nil else { return }
      guard self.transfers.isEmpty else { self.scheduleIdleDisconnect(); return }
      self.deviceRefresh?.cancel(); self.deviceTask?.cancel()
      self.disconnect(); self.stopMonitoring()
      self.phones = []; self.devicePopup.removeAllItems(); self.transferStatus.stringValue = ""
    }
    idleDisconnect = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
  }

  /// Shows the location in `url`. `force` reads the folder again (Refresh).
  func show(_ url: URL, force: Bool = false) {
    pending = Self.address(url); pendingSet = true
    guard session != nil else { refreshDevices(automatic: false); return }
    guard !storages.isEmpty else { if force { reload() }; return }
    applyPending(force: force)
  }

  private func applyPending(force: Bool = false) {
    guard pendingSet, let session, !storages.isEmpty else { return }
    let address = pending
    pending = nil; pendingSet = false
    if let address, address.device == session.device, storages.contains(where: { $0.id == address.storage }) {
      let target = Location(device: session.device, storage: address.storage, path: address.path)
      if target == location { if force { reload() }; return }
      navigate(to: target, reveal: location.flatMap { revealID(from: $0, in: target) }, notify: false)
      return
    }
    // The phone itself, or a location from an earlier connection whose object IDs may be
    // stale: open the current storage's top level.
    let storage = storages.first(where: { $0.id == location?.storage }) ?? storages[0]
    let target = Location(device: session.device, storage: storage.id, path: [])
    if target != location { navigate(to: target, notify: false) } else if force { reload() }
    owner?.androidBrowser(navigatedTo: url(for: target), replace: true)
  }

  // MARK: Locations as URLs

  private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  private static func url(device: String, deviceName: String?, storage: UInt32, storageName: String?, path: [Crumb]) -> URL {
    func item(_ name: String, _ value: String) -> URLQueryItem {
      URLQueryItem(name: name, value: value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
    }
    var items = [item("d", device), item("s", String(storage))]
    if let deviceName { items.append(item("dn", deviceName)) }
    if let storageName { items.append(item("sn", storageName)) }
    for crumb in path { items += [item("p", String(crumb.id)), item("n", crumb.name)] }
    var components = URLComponents()
    components.scheme = "explorer"; components.host = "android"; components.percentEncodedQueryItems = items
    return components.url ?? URL(string: "explorer://android")!
  }

  private func url(for location: Location) -> URL {
    Self.url(device: location.device, deviceName: phoneNames[location.device], storage: location.storage,
      storageName: storages.first(where: { $0.id == location.storage })?.name, path: location.path)
  }

  fileprivate static func address(_ url: URL) -> Address? {
    guard url.scheme == "explorer", url.host == "android",
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
          let device = items.first(where: { $0.name == "d" })?.value, !device.isEmpty,
          let storage = items.first(where: { $0.name == "s" })?.value.flatMap({ UInt32($0) }) else { return nil }
    var path: [Crumb] = [], id: UInt32?
    for item in items {
      if item.name == "p" { id = item.value.flatMap { UInt32($0) } }
      else if item.name == "n", let value = id { path.append(Crumb(id: value, name: item.value ?? "")); id = nil }
    }
    return Address(device: device, deviceName: items.first(where: { $0.name == "dn" })?.value,
      storage: storage, storageName: items.first(where: { $0.name == "sn" })?.value, path: path)
  }

  static func isLocation(_ url: URL) -> Bool { url.scheme == "explorer" && url.host == "android" }

  /// Phone › storage › folders. The phone and the storage both open the storage's top level.
  static func crumbs(for url: URL) -> [AddressCrumb] {
    guard let address = address(url) else { return [AddressCrumb(url: url, title: NL("安卓手机（USB）"))] }
    func at(_ depth: Int) -> URL {
      Self.url(device: address.device, deviceName: address.deviceName, storage: address.storage, storageName: address.storageName, path: Array(address.path.prefix(depth)))
    }
    var phone = URLComponents()
    phone.scheme = "explorer"; phone.host = "android"
    phone.percentEncodedQueryItems = [URLQueryItem(name: "d", value: address.device.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")]
    var crumbs = [AddressCrumb(url: at(0), title: address.deviceName ?? NL("安卓手机（USB）"), menu: phone.url)]
    if let name = address.storageName { crumbs.append(AddressCrumb(url: at(0), title: name, menu: at(0))) }
    for (index, crumb) in address.path.enumerated() { crumbs.append(AddressCrumb(url: at(index + 1), title: crumb.name, menu: at(index + 1))) }
    return crumbs
  }

  /// What a phone breadcrumb's chevron lists: the phone's storages, or a folder's subfolders.
  func crumbMenu(_ menu: URL) async throws -> [AddressCrumbChoice] {
    guard let session, URLComponents(url: menu, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value == session.device else { return [] }
    guard let address = Self.address(menu) else {
      return storages.map {
        AddressCrumbChoice(title: $0.name, url: Self.url(device: session.device, deviceName: phoneNames[session.device], storage: $0.id, storageName: $0.name, path: []), icon: "drive")
      }
    }
    guard storages.contains(where: { $0.id == address.storage }) else { return [] }
    let location = Location(device: session.device, storage: address.storage, path: address.path), key = key(for: location)
    var items = cache.snapshot(for: key)?.items
    if items == nil {
      let listing = try await session.list(storage: location.storage, parent: location.parent)
      if listing.complete, self.session === session { cache.insert(listing.items, for: key) }
      items = listing.items
    }
    return (items ?? []).filter(\.directory).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map {
      AddressCrumbChoice(title: $0.name, url: url(for: Location(device: location.device, storage: location.storage, path: location.path + [Crumb(id: $0.id, name: $0.name)])), icon: "folder")
    }
  }

  static func parent(of url: URL) -> URL? {
    guard let address = address(url), !address.path.isEmpty else { return nil }
    return Self.url(device: address.device, deviceName: address.deviceName, storage: address.storage, storageName: address.storageName, path: Array(address.path.dropLast()))
  }

  static func title(of url: URL) -> String {
    guard let address = address(url) else { return NL("安卓手机（USB）") }
    return address.path.last?.name ?? address.storageName ?? address.deviceName ?? NL("安卓手机（USB）")
  }
}

// MARK: - Drag support

@MainActor protocol AndroidDragSource: AnyObject { var activeAndroidDrag: AndroidDrag? { get } }

/// Items dragged from the phone window. An Explorer window that accepts the drop saves
/// them itself instead of waiting for file promises.
@MainActor final class AndroidDrag {
  private weak var window: NativeAndroidBrowser?
  let storage: UInt32
  let parent: UInt32
  let items: [AndroidItem]
  fileprivate init(window: NativeAndroidBrowser, storage: UInt32, parent: UInt32, items: [AndroidItem]) {
    self.window = window; self.storage = storage; self.parent = parent; self.items = items
  }
  func save(to folder: URL) {
    window?.save(items, storage: storage, parent: parent, to: folder)
  }
}

/// File promises for Finder, the desktop and other applications. Each promise saves
/// one item through the window's session, so its progress appears in the window.
private final class AndroidPromises: NSObject, NSFilePromiseProviderDelegate {
  weak var window: NativeAndroidBrowser?
  let location: NativeAndroidBrowser.Location
  private let queue = OperationQueue()

  init(window: NativeAndroidBrowser, location: NativeAndroidBrowser.Location) {
    self.window = window; self.location = location
    super.init()
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
  }

  func provider(for item: AndroidItem, type: UTType?) -> NSFilePromiseProvider {
    let type = type.flatMap { $0.conforms(to: .data) || $0.conforms(to: .directory) ? $0 : nil } ?? .data
    let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
    provider.userInfo = Promise(owner: self, item: item)
    return provider
  }

  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
    (provider.userInfo as? Promise)?.item.name ?? "Android"
  }

  func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

  func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
    guard let item = (provider.userInfo as? Promise)?.item else { completionHandler(CocoaError(.fileWriteUnknown)); return }
    let done = DispatchSemaphore(value: 0)
    let result = PromiseResult()
    let location = location
    Task { @MainActor [weak self] in
      guard let window = self?.window else { result.error = CocoaError(.fileWriteUnknown); done.signal(); return }
      window.save([item], storage: location.storage, parent: location.parent, to: url.deletingLastPathComponent(),
        names: [url.lastPathComponent]) { error in result.error = error; done.signal() }
    }
    done.wait()
    completionHandler(result.error)
  }

  private struct Promise {
    let owner: AndroidPromises
    let item: AndroidItem
  }
  private final class PromiseResult: @unchecked Sendable { var error: Error? }
}

// MARK: - Views

final class AndroidTableView: NSTableView, AndroidDragSource {
  var onOpen: (() -> Void)?
  var onBack: (() -> Void)?
  var activeAndroidDrag: AndroidDrag?
  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty { onOpen?() }
    else if event.keyCode == 125 && flags == [.command] { onOpen?() }
    else if event.keyCode == 51 && flags.isEmpty { onBack?() }
    else { super.keyDown(with: event) }
  }
}

final class AndroidCollectionView: NSCollectionView, AndroidDragSource {
  var onOpen: (() -> Void)?
  var onBack: (() -> Void)?
  var activeAndroidDrag: AndroidDrag?
  private(set) var clickedIndex = -1
  override func mouseDown(with event: NSEvent) {
    super.mouseDown(with: event)
    if event.clickCount == 2, indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil { onOpen?() }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    clickedIndex = indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item ?? -1
    return super.menu(for: event)
  }
  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty { onOpen?() }
    else if event.keyCode == 51 && flags.isEmpty { onBack?() }
    else { super.keyDown(with: event) }
  }
}

final class AndroidNameCell: NSTableCellView {
  let icon = NSImageView()
  let name = label("")
  override var isFlipped: Bool { true }
  override init(frame: NSRect) {
    super.init(frame: frame)
    icon.imageScaling = .scaleProportionallyUpOrDown
    name.lineBreakMode = .byTruncatingMiddle
    addSubview(icon); addSubview(name); textField = name; imageView = icon
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    icon.frame = NSRect(x: 12, y: (bounds.height - 20) / 2, width: 20, height: 20)
    let height = max(17, ceil(name.font?.ascender ?? 13) - floor(name.font?.descender ?? -3) + 2)
    name.frame = NSRect(x: 40, y: (bounds.height - height) / 2, width: max(0, bounds.width - 40 - MetadataCell.textInset), height: height)
  }
}

final class AndroidGridItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("AndroidGridItem")
  override func loadView() {
    let surface = AndroidGridSurface(frame: NSRect(x: 0, y: 0, width: 116, height: 132))
    let image = NSImageView(), text = label("")
    image.imageScaling = .scaleProportionallyUpOrDown
    text.alignment = .center; text.maximumNumberOfLines = 2; text.lineBreakMode = .byTruncatingMiddle
    text.cell?.truncatesLastVisibleLine = true
    surface.addSubview(image); surface.addSubview(text)
    image.frame = NSRect(x: 10, y: 6, width: 96, height: 84)
    text.frame = NSRect(x: 4, y: 94, width: 108, height: 34)
    view = surface; imageView = image; textField = text
  }
  override var isSelected: Bool { didSet { (view as? AndroidGridSurface)?.selected = isSelected } }
  override var highlightState: NSCollectionViewItem.HighlightState {
    didSet { (view as? AndroidGridSurface)?.highlighted = highlightState == .forSelection }
  }
}

final class AndroidGridSurface: NSView {
  var selected = false { didSet { needsDisplay = true } }
  var highlighted = false { didSet { needsDisplay = true } }
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard selected || highlighted else { return }
    ExplorerPalette.selection.setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
  }
}

/// Plug and unplug notifications for USB devices, delivered on the main run loop.
final class USBDeviceMonitor {
  private var port: IONotificationPortRef?
  private var iterators: [io_iterator_t] = []
  private let onChange: () -> Void

  init(onChange: @escaping () -> Void) {
    self.onChange = onChange
    guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
    self.port = port
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
    let context = Unmanaged.passUnretained(self).toOpaque()
    for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
      var iterator: io_iterator_t = 0
      let result = IOServiceAddMatchingNotification(port, type, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
        USBDeviceMonitor.drain(iterator)
        guard let context else { return }
        Unmanaged<USBDeviceMonitor>.fromOpaque(context).takeUnretainedValue().onChange()
      }, context, &iterator)
      guard result == KERN_SUCCESS else { continue }
      Self.drain(iterator)  // Arms the notification; existing devices are not changes.
      iterators.append(iterator)
    }
  }

  private static func drain(_ iterator: io_iterator_t) {
    var service = IOIteratorNext(iterator)
    while service != 0 { IOObjectRelease(service); service = IOIteratorNext(iterator) }
  }

  func stop() {
    iterators.forEach { IOObjectRelease($0) }
    iterators = []
    if let port { IONotificationPortDestroy(port) }
    port = nil
  }

  deinit { stop() }
}
