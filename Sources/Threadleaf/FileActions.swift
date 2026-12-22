import AppKit

extension Project {
    func destination(in directory:URL,name:String) throws -> URL {
        guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0),
              ![".", "..", ".git"].contains(name.lowercased()),
              directory.pathComponents.starts(with:root.pathComponents),
              directory.standardizedFileURL.path == directory.path,
              directory.resolvingSymlinksInPath().path == directory.path,
              !directory.pathComponents.dropFirst(root.pathComponents.count).contains(where:{ $0.lowercased() == ".git" }),
              !related.contains(where:{ $0.writing || $0.changingFiles })
        else { throw Notice("目录不可用、文件名无效或 Git 正在写入。") }
        return directory.appendingPathComponent(name,isDirectory:false)
    }
    func create(in directory:URL,folder:Bool) {
        guard let name = askName(folder ? "新建文件夹":"新建文件","创建") else { return }
        do {
            let file = try destination(in:directory,name:name)
            if folder { try FileManager.default.createDirectory(at:file,withIntermediateDirectories:false) }
            else { try Data().write(to:file,options:.withoutOverwriting); navigate(file) }
            expanded.insert(directory.path)
            related.forEach { $0.filesChanged() }
        } catch { self.error = error.localizedDescription }
    }
    func rename(_ url:URL,to name:String) throws {
        let target = try destination(in:url.deletingLastPathComponent(),name:name)
        let parts = url.pathComponents
        guard url.resolvingSymlinksInPath().path == url.path, url.lastPathComponent.lowercased() != ".git",
              !related.contains(where:{ $0.root.pathComponents.starts(with:parts) }) else {
            throw Notice("不能重命名项目根目录、链接或已打开项目的上级目录。")
        }
        let affected = related.flatMap { p in p.docs.filter { $0.url.pathComponents.starts(with:parts) }.map { (p,$0) } }
        guard affected.allSatisfy({ !$0.1.saving && !$0.1.dirty && !$0.1.external }) else {
            throw Notice("请先处理关联项目中的草稿或外部修改。")
        }
        guard renamex_np(url.path,target.path,UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        for (p,doc) in affected {
            let path = doc.url.pathComponents.dropFirst(parts.count).reduce(target) { $0.appendingPathComponent($1) }
            p.retarget(doc,to:path)
        }
        related.forEach { $0.filesChanged() }
    }
    func reveal(_ doc:Document) {
        query = ""
        var dir = doc.url.deletingLastPathComponent()
        while dir.pathComponents.count > root.pathComponents.count {
            expanded.insert(dir.path); dir.deleteLastPathComponent()
        }
        revealID = doc.id
    }
}
