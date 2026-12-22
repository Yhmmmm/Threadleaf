import Foundation
import Combine
import Darwin

/// One descriptor per search. Resolve every component relative to the opened root.
final class SearchReader {
    private let rootFD:Int32
    init(_ root:URL) throws {
        guard root.resolvingSymlinksInPath().path == root.path else { throw Notice("项目路径已改变。") }
        rootFD = Darwin.open(root.path,O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard rootFD >= 0 else { throw Notice("目录不可用，请检查访问权限。") }
    }
    deinit { Darwin.close(rootFD) }
    func text(_ path:String) -> String? {
        let parts = path.split(separator:"/",omittingEmptySubsequences:false)
        guard let name = parts.last, !path.utf8.contains(0),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }) else { return nil }
        var parent = rootFD
        defer { if parent != rootFD { Darwin.close(parent) } }
        for component in parts.dropLast() {
            let child = openat(parent,String(component),O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
            guard child >= 0 else { return nil }
            if parent != rootFD { Darwin.close(parent) }
            parent = child
        }
        let file = openat(parent,String(name),O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
              info.st_size <= Document.limit else { return nil }
        var data = Data(count:Int(info.st_size)+1)
        let used = data.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) -> Int in
            var offset = 0
            while offset < bytes.count {
                if Task.isCancelled { return -1 }
                let count = Darwin.read(file,bytes.baseAddress!.advanced(by:offset),min(bytes.count-offset,65536))
                if count == 0 { break }
                if count < 0 { if errno == EINTR { continue }; return -1 }
                offset += count
            }
            return offset
        }
        guard used == info.st_size else { return nil }
        data.removeLast()
        guard !data.contains(0) else { return nil }
        return String(data:data,encoding:.utf8)
    }
}

struct FileIndex: Sendable {
    private struct Item: Sendable {
        let path: String
        let folded: String
        let name: String
    }
    private let root: URL
    private var items: [Item] = []
    var count: Int { items.count }
    static let limit = 120

    var paths: [String] { items.map(\.path) }
    init(root: URL, excludingIgnored:Bool = false) {
        self.root = root
        guard root.resolvingSymlinksInPath().path == root.path else { return }
        if excludingIgnored, let list = try? Repo(root:root).readGit(["ls-files","-z","--cached","--others","--exclude-standard","--deduplicate"]) {
            for entry in list.split(separator:"\0") {
                if Task.isCancelled { break }
                let path = String(entry)
                items.append(Item(path:path,folded:path.lowercased(),name:String(path.split(separator:"/").last ?? entry).lowercased()))
            }
            return
        }
        let fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 { scan(fd, prefix:"") }
    }

    // readdir gives us the file type on APFS without a stat or URL allocation per file.
    private mutating func scan(_ fd: Int32, prefix: String) {
        guard let dir = fdopendir(fd) else { Darwin.close(fd); return }
        defer { closedir(dir) }
        while !Task.isCancelled, let entry = readdir(dir) {
            let name = withUnsafeBytes(of:entry.pointee.d_name) {
                String(bytes:$0.prefix(Int(entry.pointee.d_namlen)),encoding:.utf8)
            }
            guard let name, name != ".", name != "..", name != ".DS_Store",
                  name.lowercased() != ".git" else { continue }
            var type = Int32(entry.pointee.d_type)
            if type == DT_UNKNOWN {
                var info = stat()
                guard fstatat(fd,name,&info,AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                type = Int32(info.st_mode & S_IFMT) >> 12
            }
            if type == DT_DIR {
                let child = openat(fd,name,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child >= 0 { scan(child,prefix:prefix + name + "/") }
            } else if type == DT_REG {
                let path = prefix + name
                items.append(Item(path:path,folded:path.lowercased(),name:name.lowercased()))
            }
        }
    }

    func search(_ query: String) -> [URL] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [] }
        let exact = words.joined(separator:" ")
        var buckets = Array(repeating:[String](),count:6)
        for (offset, item) in items.enumerated() {
            if offset.isMultiple(of:256), Task.isCancelled { return [] }

            let rank: Int
            if item.folded == exact { rank = 0 }
            else if item.name == exact { rank = 1 }
            else if words.allSatisfy({ item.folded.range(of:$0,options:.literal) != nil }) {
                rank = item.name.hasPrefix(first) ? 2 : (item.name.contains(first) ? 3:4)
            } else {
                guard words.count == 1, first.count > 2 else { continue }
                guard item.name.utf8.count >= first.utf8.count, let initial = first.utf8.first, item.name.utf8.contains(initial) else { continue }
                var chars = first.utf8.makeIterator()
                var expected = chars.next()
                for c in item.name.utf8 where c == expected {
                    expected = chars.next()
                    if expected == nil { break }
                }
                guard expected == nil else { continue }
                rank = 5
            }
            if buckets[rank].count < Self.limit { buckets[rank].append(item.path) }
        }
        return buckets.map { $0.sorted() }.joined().prefix(Self.limit).map { root.appendingPathComponent($0,isDirectory:false) }
    }
}

@MainActor
final class FileIndexCache: ObservableObject {
    private var build: Task<FileIndex,Never>?
    private var version: Int?
    deinit { build?.cancel() }

    func prepare(root: URL, version: Int) -> Task<FileIndex,Never> {
        if self.version == version, let build { return build }
        build?.cancel()
        let task = Task.detached(priority:.utility) { FileIndex(root:root) }
        build = task
        self.version = version
        return task
    }
}
