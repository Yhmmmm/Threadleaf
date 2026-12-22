import AppKit
import SwiftUI

struct Notice: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class Document: ObservableObject, Identifiable {
    static let limit = 4 * 1024 * 1024
    let root: URL
    var url: URL
    var id: String { url.path }
    private var original: Data
    @Published var text: String {
        didSet {
            let changed = original.count != text.utf8.count || !original.elementsEqual(text.utf8)
            if changed != dirty { dirty = changed }
        }
    }
    @Published private(set) var dirty = false
    @Published var saving = false
    @Published var external = false
    var scrollPoint: NSPoint?
    weak var view: NSTextView?
    weak var owner: Project?
    @Published var line = 1
    @Published var column = 1
    @Published var showAuthors = false
    @Published var displayMode = DisplayMode.source
    var previewFormat: PreviewFormat? { PreviewFormat(url) }
    var selection = NSRange(location: 0, length: 0)

    init(_ file: URL, root: URL) throws {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        let parent = file.deletingLastPathComponent().standardizedFileURL
        url = parent.appendingPathComponent(file.lastPathComponent)
        let bytes = try Self.read(url, root: self.root)
        guard !bytes.contains(0), let string = String(data: bytes, encoding: .utf8) else {
            throw Notice("仅支持 UTF-8 文本文件。")
        }
        original = bytes
        text = string
    }

    static func read(_ url: URL, root: URL) throws -> Data {
        let path = url.resolvingSymlinksInPath().path
        guard path == url.path, path.hasPrefix(root.path == "/" ? "/" : root.path + "/"),
              !url.pathComponents.dropFirst(root.pathComponents.count).contains(where:{ $0.lowercased() == ".git" }) else {
            throw Notice("路径超出项目范围或包含链接。")
        }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= limit
        else { throw Notice("仅可编辑不超过 4 MiB 的普通文本文件。") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Notice("文件超过 4 MiB。") }
        return data
    }

    func save(beforeExchange: (() throws -> Void)? = nil) throws {
        guard dirty else { return }
        guard !saving else { throw Notice("正在保存，请稍候。") }
        let data = Data(text.utf8)
        try Self.write(data,original:original,url:url,root:root,beforeExchange:beforeExchange)
        finish(data)
    }

    @MainActor func saveAsync() async throws {
        guard dirty, !saving else { return }
        saving = true
        defer { saving = false }
        let bytes = Data(text.utf8), old = original, file = url, base = root
        try await Task.detached(priority:.userInitiated) {
            try Self.write(bytes,original:old,url:file,root:base)
        }.value
        finish(bytes)
    }

    private func finish(_ data: Data) {
        original = data
        dirty = !data.elementsEqual(text.utf8)
        external = false
    }

    func reconcile(_ disk: Data?, discard: Bool = false) {
        guard !saving else { return }
        if disk == original && !discard { if external { external = false }; return }
        guard !dirty || discard, let disk, !disk.contains(0), let value = String(data:disk,encoding:.utf8)
        else { external = true; return }
        original = disk
        let length = (value as NSString).length
        let position = min(selection.location,length)
        selection = NSRange(location:position,length:min(selection.length,length-position))
        text = value
        external = false
    }

    private static func write(_ data: Data, original: Data, url:URL, root:URL, beforeExchange:(() throws -> Void)? = nil) throws {
        guard data.count <= Self.limit, !data.contains(0) else { throw Notice("文本超出大小或编码限制。") }
        guard try Self.read(url, root: root) == original else {
            throw Notice("\(url.lastPathComponent) 已在外部修改。草稿已保留，请先复制草稿，再重新打开文件。")
        }
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".threadleaf-\(UUID().uuidString)")
        try fm.copyItem(at:url,to:temp)
        var removeTemp = true
        defer { if removeTemp { try? fm.removeItem(at:temp) } }
        guard (try temp.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).isRegularFile == true,
              temp.resolvingSymlinksInPath().path == temp.path else { throw Notice("无法准备保存副本。") }
        try data.write(to:temp)
        try beforeExchange?()
        // The displaced file stays available until its bytes have been verified.
        guard renamex_np(temp.path,url.path,UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        removeTemp = false
        guard (try? Self.read(temp,root:root)) == original else {
            if (try? Self.read(url,root:root)) == data,
               renamex_np(temp.path,url.path,UInt32(RENAME_SWAP)) == 0 {
                removeTemp = (try? Self.read(temp,root:root)) == data
            }
            throw Notice("保存期间检测到外部变更，草稿已保留。" + (removeTemp ? "" : "冲突副本位于 \(temp.path)"))
        }
        removeTemp = true
        guard try Self.read(url,root:root) == data else { throw Notice("保存后磁盘再次更新，已保留草稿。") }
    }
}

struct Entry: Identifiable {
    let url: URL
    let folder: Bool
    var id: String { url.path }
    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
    static func children(_ url: URL) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { item -> Entry? in
            guard ![".git", ".DS_Store"].contains(item.lastPathComponent),
                  let v = try? item.resourceValues(forKeys: keys), v.isSymbolicLink != true,
                  v.isDirectory == true || v.isRegularFile == true else { return nil }
            return Entry(url: item, folder: v.isDirectory == true)
        }.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }

    static func search(_ root: URL, key: String) -> [URL] {
        FileIndex(root:root).search(key)
    }
}
