import Foundation

public struct FileEntry: Identifiable, Hashable, Sendable {
  public let url: URL
  public let name: String
  public let isDirectory: Bool
  public let isSymbolicLink: Bool
  public let isPackage: Bool
  public let size: Int64
  public let modified: Date?
  public internal(set) var created: Date?
  public let resourceIdentifier: Data?
  public let added: Date?
  public var vcsMark: String? = nil
  /// Set only for items inside cloud storage; see `CloudItems`.
  public var cloud: CloudItemState? = nil
  public let isHidden: Bool

  /// The path, computed once: sorting, grouping and selection look it up per row.
  public let id: String

  public var kind: String {
    if isSymbolicLink {
      return isDirectory ? NL("文件夹链接") : NL("符号链接")
    }
    if isDirectory { return isPackage ? NL("应用程序") : NL("文件夹") }
    let fileExtension = url.pathExtension
    // Translate only the matching name; the Kind column and sort ask for every row.
    switch fileExtension.lowercased() {
    case "pdf": return NL("PDF 文档")
    case "txt": return NL("文本文档")
    case "md": return NL("Markdown 文档")
    case "png": return NL("PNG 图像")
    case "jpg", "jpeg": return NL("JPEG 图像")
    case "heic": return NL("HEIC 图像")
    case "zip": return NL("ZIP 压缩文件")
    case "dmg": return NL("磁盘映像")
    case "mp4": return NL("MP4 视频")
    case "mov": return NL("QuickTime 视频")
    case "mp3": return NL("MP3 音频")
    case "docx": return NL("Word 文档")
    case "xlsx": return NL("Excel 工作簿")
    case "pptx": return NL("PowerPoint 演示文稿")
    case "": return NL("文件")
    default: return NL("{0} 文件", fileExtension.uppercased())
    }
  }

  public init(
    url: URL,
    name: String,
    isDirectory: Bool,
    isSymbolicLink: Bool,
    isPackage: Bool,
    size: Int64,
    modified: Date?,
    isHidden: Bool,
    created: Date? = nil,
    resourceIdentifier: Data? = nil,
    added: Date? = nil
  ) {
    self.url = url
    self.id = url.path
    self.name = name
    self.isDirectory = isDirectory
    self.isSymbolicLink = isSymbolicLink
    self.isPackage = isPackage
    self.size = size
    self.modified = modified
    self.created = created
    self.resourceIdentifier = resourceIdentifier
    self.added = added
    self.isHidden = isHidden
  }
}

public struct DirectorySnapshot: Sendable {
  public let directory: URL
  public let entries: [FileEntry]
  public let skippedCount: Int
  public let elapsedMilliseconds: Double

  public init(
    directory: URL,
    entries: [FileEntry],
    skippedCount: Int,
    elapsedMilliseconds: Double
  ) {
    self.directory = directory
    self.entries = entries
    self.skippedCount = skippedCount
    self.elapsedMilliseconds = elapsedMilliseconds
  }
}
