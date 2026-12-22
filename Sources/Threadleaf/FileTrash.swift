import Foundation

extension Project {
    func trashFile(_ url: URL, folder: Bool = false, confirm: () -> Bool, move: (URL) throws -> Void) throws {
        let target = URL(fileURLWithPath:url.path,isDirectory:folder)
        let parts = target.pathComponents
        func includes(_ doc: Document) -> Bool {
            folder ? doc.url.pathComponents.starts(with:parts) : doc.id == target.path
        }
        func validate() throws -> [Project] {
            guard url.isFileURL, parts.starts(with:root.pathComponents),
                  parts.count > root.pathComponents.count,
                  !parts.dropFirst(root.pathComponents.count).contains(where:{ $0.lowercased() == ".git" || $0 == ".." }),
                  target.standardizedFileURL.path == target.path,
                  target.resolvingSymlinksInPath().path == target.path
            else { throw Notice("只能删除项目内的普通文件或文件夹。") }
            if folder, related.contains(where:{ $0.root.pathComponents.starts(with:parts) }) {
                throw Notice("此文件夹包含已打开的项目，请先将对应项目移出项目列表。")
            }
            let projects = related.filter { parts.starts(with:$0.root.pathComponents) }
            guard projects.contains(where:{ $0 === self }) else { throw Notice("项目已关闭。") }
            for project in projects {
                guard !project.writing, !project.changingFiles else { throw Notice("请等待 Git 操作完成后再删除。") }
                if let draft = project.docs.first(where:{ includes($0) && ($0.dirty || $0.saving || $0.external) }) {
                    throw Notice("“\(draft.url.lastPathComponent)”有未保存的更改，请先保存或关闭对应标签。")
                }
            }
            return projects
        }
        // Deletion needs permission on the directory, not read access to the file.
        func identity() throws -> stat {
            var info = stat()
            guard lstat(target.path,&info) == 0, info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG) else {
                throw Notice("文件已变更，请刷新后重试。")
            }
            return info
        }
        _ = try validate()
        let first = try identity()
        guard confirm() else { return }
        let affected = try validate()
        let current = try identity()
        guard first.st_dev == current.st_dev, first.st_ino == current.st_ino,
              first.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
              first.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else {
            throw Notice("文件已被修改或替换，请刷新后重试。")
        }
        try move(target)
        for project in affected {
            for doc in project.docs where includes(doc) { project.close(doc) }
            project.filesChanged()
        }
    }
}
