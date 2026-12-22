import Foundation

struct Change {
    var rowKey: String { (staged ? "I" : "W") + code + path }
    let path: String
    let staged: Bool
    let code: String
    var conflict = false
}

struct Repo {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    func run(_ args: [String]) throws -> String {
        guard let command = args.first, !command.isEmpty, !command.hasPrefix("-") else {
            throw Failure("需要指定 Git 子命令，不能覆盖仓库位置。")
        }
        return try withRepository(writing: true) {
            try execute(args).text
        }
    }

    func readGit(_ args: [String]) throws -> String {
        try withRepository { try execute(args).text }
    }

    func overview() throws -> (String,String) {
        try withRepository {
            let head = try execute(["rev-parse","--verify","--quiet","HEAD"],accepting:[0,1]).text
            let branch = try execute(["branch","--show-current"]).text
            return (head.trimmingCharacters(in:.newlines),branch.trimmingCharacters(in:.newlines))
        }
    }

    func status() throws -> [Change] {
        try withRepository {
            let output = try execute([
                "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all"
            ]).data
            var changes: [Change] = []
            // 先按字节拆分 XY 和路径，文件名中的空格、换行均原样保留。
            let records: [Data] = output.split(separator: 0)
            for record in records {
                let xy = Array(record.prefix(3))
                guard record.count > 3, xy[2] == 32,
                      let path = String(bytes: record.dropFirst(3), encoding: .utf8) else {
                    throw Failure("Git 状态格式异常，或文件名不是有效的 UTF-8。")
                }
                let pair = String(decoding:xy.prefix(2),as:UTF8.self)
                if ["DD","AU","UD","UA","DU","AA","UU"].contains(pair) {
                    changes.append(Change(path:path,staged:false,code:"U",conflict:true))
                    continue
                }
                if xy[0] != 32 && xy[0] != 63 {
                    changes.append(Change(path: path, staged: true, code: String(UnicodeScalar(xy[0]))))
                }
                if xy[1] != 32 {
                    changes.append(Change(path: path, staged: false, code: String(UnicodeScalar(xy[1]))))
                }
            }
            return changes
        }
    }

    func ignoredPaths(_ paths: [String]) throws -> Set<String> {
        guard !paths.isEmpty else { return [] }
        var input = Data()
        let prefix = "./".utf8
        for path in paths {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.utf8.contains(0),
                  !path.split(separator: "/").contains("..") else {
                throw Failure("忽略项查询需要有效的仓库相对路径。")
            }
            // 避免以冒号开头的文件名被 Git 解释为路径规范修饰符。
            input.append(contentsOf: prefix)
            input.append(contentsOf: path.utf8)
            input.append(0)
        }

        return try withRepository {
            let output = try execute(["check-ignore", "-z", "--stdin"], accepting: [0, 1], input: input).data
            var ignored: Set<String> = []
            for record in output.split(separator: 0) {
                guard record.starts(with: prefix),
                      let path = String(bytes: record.dropFirst(prefix.count), encoding: .utf8) else {
                    throw Failure("Git 忽略项输出格式异常。")
                }
                ignored.insert(path)
            }
            return ignored
        }
    }

    func stage(_ path: String) throws {
        try withRepository(writing: true) {
            if try isObstructedDeletion(path,staged:false) {
                _ = try execute(["update-index","--force-remove","--",path])
            } else {
                try checkPath(path)
                let tracked = try execute(["ls-files","-z","--",path]).data.split(separator:0)
                guard tracked.allSatisfy({ $0.elementsEqual(path.utf8) }) else {
                    throw Failure("请先逐项暂存该目录内旧文件的删除。")
                }
                let pieces = path.split(separator:"/")
                for end in 1..<pieces.count {
                    let parent = pieces.prefix(end).joined(separator:"/")
                    if try execute(["ls-files","-z","--",parent]).data.split(separator:0).contains(where:{ $0.elementsEqual(parent.utf8) }) {
                        throw Failure("请先暂存旧文件 \(parent) 的删除。")
                    }
                }
                _ = try execute(["add", "--", path])
            }
        }
    }

    func unstage(_ path: String) throws {
        try withRepository(writing: true) {
            guard let row = try status().first(where: { $0.staged && $0.path == path }) else {
                throw Failure("暂存项已变化，请刷新后重试。")
            }
            if row.code == "A" {
                _ = try execute(["update-index","--force-remove","--",path])
                return
            }
            if ["D","M","T"].contains(row.code) {
                let tree = try execute(["ls-tree","-z","HEAD","--",path]).data
                guard let line = tree.split(separator:0).first,
                      let header = String(decoding:line.prefix(while: { $0 != 9 }),as:UTF8.self).split(separator:" ").first,
                      let oid = String(decoding:line.prefix(while: { $0 != 9 }),as:UTF8.self).split(separator:" ").last
                else { throw Failure("无法读取已删除文件。") }
                _ = try execute(["update-index","--add","--cacheinfo",String(header),String(oid),path])
                return
            }
            throw Failure("请先在 Git 中处理冲突。")
        }
    }

    func diff(_ path: String, staged: Bool) throws -> String {
        try withRepository {
            if staged {
                guard let row = try status().first(where: { $0.staged && $0.path == path }) else {
                    try checkPath(path)
                    return ""
                }
                guard ["A","D","M","T"].contains(row.code) else { throw Failure("请先处理冲突。") }
                return try execute(["diff","--cached","--no-renames","--no-ext-diff","--no-textconv",
                                    "--no-color","--diff-filter=" + row.code,"--",path]).text
            }
            if try isObstructedDeletion(path,staged:staged) {
                return try execute(["diff","--no-ext-diff","--no-textconv","--no-renames","--diff-filter=D"] +
                                   (staged ? ["--cached"]:[]) + ["--",path]).text
            }
            try checkPath(path)
            var args = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color"]
            if staged {
                args.append("--cached")
            } else {
                let others = try execute(["ls-files", "--others", "--exclude-standard", "-z", "--", path])
                if others.data.elementsEqual((path + "\0").utf8) {
                    // --no-index 在有差异时返回 1；加 ./ 避免名为 - 的文件被当作标准输入。
                    args.insert("--no-index", at: 1)
                    return try execute(
                        args + ["--", "/dev/null", "./" + path],
                        accepting: [0, 1]
                    ).text
                }
            }
            return try execute(args + ["--", path]).text
        }
    }

    struct IndexReview: Equatable {
        let branch:String, head:String
        let entries:Data
        let paths:[String]
    }
    func inspectIndex() throws -> IndexReview {
        try withRepository {
            let (head,branch) = try overview()
            let entries = try execute(["ls-files","--stage","-z"]).data
            let paths = try status().filter(\.staged).map(\.path)
            guard try execute(["ls-files","--stage","-z"]).data == entries else { throw Failure("暂存区已变化，请重新核对。") }
            return IndexReview(branch:branch,head:head,entries:entries,paths:paths)
        }
    }
    func confirmedCommit(_ message:String, review:IndexReview) throws {
        try withRepository(writing:true) {
            guard !message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !review.paths.isEmpty, try inspectIndex() == review else { throw Failure("分支或暂存区已变化，请重新核对。") }
            _ = try execute(["commit","-m",message])
        }
    }
    func indexObject(_ path:String) throws -> String? {
        try withRepository {
            let records = try execute(["ls-files","--stage","-z","--",path]).data.split(separator:0)
            for record in records {
                guard let tab = record.firstIndex(of:9), record[record.index(after:tab)...].elementsEqual(path.utf8) else { continue }
                let fields = String(decoding:record[..<tab],as:UTF8.self).split(separator:" ")
                guard fields.count == 3, fields.last == "0" else { throw Failure("索引包含冲突，请先处理。") }
                return String(fields[1])
            }
            return nil
        }
    }
    func blob(_ path:String, version:String) throws -> String {
        try withRepository {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator:"/").contains("..") else { throw Failure("路径无效") }
            let spec:String
            if version == "索引" { spec = ":" + path }
            else if version.hasPrefix("索引@") {
                let oid = String(version.dropFirst(3))
                guard [40,64].contains(oid.count), oid.allSatisfy(\.isHexDigit), try indexObject(path) == oid else { throw Failure("索引版本已变化，请重新选择差异。") }
                spec = oid
            }
            else {
                guard version.count >= 7, version.count <= 64, version.allSatisfy(\.isHexDigit) else { throw Failure("版本无效，请重新选择。") }
                let full = try execute(["rev-parse","--verify",version+"^{commit}"]).text.trimmingCharacters(in:.newlines)
                spec = full + ":" + path
            }
            let bytes = try execute(["cat-file","blob",spec]).data
            guard !bytes.contains(0), let value = String(data:bytes,encoding:.utf8) else { throw Failure("此版本为二进制或非 UTF-8 文件。") }
            return value
        }
    }

    func commit(_ message: String) throws {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure("提交信息不能为空。")
        }
        _ = try run(["commit", "-m", message])
    }

    func branch(_ name: String, create: Bool) throws {
        try withRepository(writing: true) {
            try checkBranch(name)
            _ = try execute(["switch", "--no-guess", create ? "-c" : "--", name])
        }
    }

    func fetch() throws {
        _ = try run(["fetch", "--no-recurse-submodules", "origin"])
    }

    func pull() throws {
        _ = try run(["pull", "--ff-only", "--no-rebase", "--no-autostash", "--no-recurse-submodules"])
    }

    func push(_ branch: String) throws {
        try withRepository(writing: true) {
            try checkBranch(branch)
            let ref = "refs/heads/" + branch
            _ = try execute(["push", "--set-upstream", "--no-follow-tags", "origin", ref + ":" + ref])
        }
    }

    private static let writeLock = NSLock()

    private func withRepository<T>(writing: Bool = false, _ body: () throws -> T) throws -> T {
        if writing { Self.writeLock.lock() }
        defer { if writing { Self.writeLock.unlock() } }

        guard root.isFileURL, FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) else {
            throw Failure("当前项目不是 Git 工作区根目录。")
        }
        let result = try execute(["rev-parse", "--show-toplevel"]).data
        guard result.last == 10, let path = String(bytes: result.dropLast(), encoding: .utf8),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path == root.path else {
            throw Failure("Git 工作区根目录与当前项目不一致，操作已取消。")
        }
        return try body()
    }

    private func checkBranch(_ name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("-"), name != "HEAD" else {
            throw Failure("本地分支名称无效。")
        }
        _ = try execute(["check-ref-format", "refs/heads/" + name])
    }

    private func isObstructedDeletion(_ path: String, staged: Bool) throws -> Bool {
        let file = root.appendingPathComponent(path)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator:"/").contains(".."),
              file.resolvingSymlinksInPath().path == file.path else { return false }
        var ancestor = file.deletingLastPathComponent()
        var obstructed = (try? file.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true
        while ancestor.pathComponents.count > root.pathComponents.count {
            if (try? ancestor.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true { obstructed = true; break }
            ancestor = ancestor.deletingLastPathComponent()
        }
        guard obstructed else { return false }
        return try status().contains { $0.code == "D" && $0.path == path && $0.staged == staged }
    }

    private func checkPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.utf8.contains(0),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }) else {
            throw Failure("请选择项目内的单个文件。")
        }
        let manager = FileManager.default
        var item = root
        for (index, part) in parts.enumerated() {
            item.appendPathComponent(String(part))
            // 已删除的文件或其父目录可以不存在；不沿中间符号链接进入其他工作区。
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try manager.attributesOfItem(atPath: item.path)
            } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
                // 字面路径仍可能匹配已删除目录下的所有文件。
                let result = try execute([
                    "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--", path
                ])
                let records: [Data] = result.data.split(separator: 0)
                guard records.allSatisfy({ $0.dropFirst(3).elementsEqual(path.utf8) }) else {
                    throw Failure("路径匹配了其他文件，操作已取消。")
                }
                return
            }
            let type = attributes[.type] as? FileAttributeType
            if index == parts.count - 1 {
                guard type == .typeRegular || type == .typeSymbolicLink else {
                    throw Failure("不能对目录或特殊文件执行逐文件操作。")
                }
            } else if type != .typeDirectory || manager.fileExists(atPath: item.appendingPathComponent(".git").path) {
                throw Failure("路径经过符号链接或其他仓库，操作已取消。")
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Output {
        let data: Data
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    private final class ErrorReader: Operation, @unchecked Sendable {
        let pipe = Pipe()
        private(set) var data = Data()

        override func main() {
            while true {
                let part = pipe.fileHandleForReading.availableData
                if part.isEmpty { break }
                data.append(part.prefix(65536 - data.count))
            }
        }
    }

    func attributions(path:String, contents:String) throws -> [Attribution.Span] {
        try withRepository {
            guard !contents.isEmpty, try hasBlob(path) else { return [] }
            let output = try execute(["blame","--incremental","--contents","-","--",path],input:Data(contents.utf8))
            return try Attribution.decode(output.text)
        }
    }

    private func hasBlob(_ path:String) throws -> Bool {
        try checkPath(path)
        let head = try execute(["rev-parse","--verify","--quiet","HEAD"],accepting:[0,1])
        guard !head.data.isEmpty else { return false }
        let tracked = try execute(["ls-tree","-z","HEAD","--",path])
        guard let tab = tracked.data.firstIndex(of:9),
              tracked.data.prefix(upTo:tab).split(separator:32).dropFirst().first?.elementsEqual("blob".utf8) == true,
              tracked.data.dropFirst(tab+1).elementsEqual((path + "\0").utf8) else { return false }
        return true
    }

    func blame(path: String, line: Int, contents: String) throws -> LineInfo? {
        try withRepository {
            guard line > 0, line <= LineInfo.count(contents), try hasBlob(path) else { return nil }
            let data = try execute(["blame","--line-porcelain","-L","\(line),\(line)",
                                    "--contents","-","--",path],input:Data(contents.utf8))
            return try LineInfo.parse(data.text)
        }
    }

    private func execute(_ args: [String], accepting: Set<Int32> = [0], input: Data? = nil) throws -> Output {
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw Failure("项目路径已改向，请重新添加项目。")
        }
        guard !args.contains(where: { $0.utf8.contains(0) }) else {
            throw Failure("Git 参数不能包含空字节。")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.currentDirectoryURL = root
        let literalPathspecs = args.first != "check-ignore"
        var options = ["--no-pager"]
        if literalPathspecs { options.append("--literal-pathspecs") }
        task.arguments = options + [
            "--no-optional-locks",
            "-c", "credential.interactive=false", "-c", "color.ui=false"
        ] + args
        var env = ProcessInfo.processInfo.environment
        for key in [
            "GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
            "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX", "GIT_CONFIG_PARAMETERS",
            "GIT_CONFIG_COUNT", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS"
        ] {
            env.removeValue(forKey: key)
        }
        if !literalPathspecs { env.removeValue(forKey: "GIT_LITERAL_PATHSPECS") }
        env["GIT_CEILING_DIRECTORIES"] = root.deletingLastPathComponent().path
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/false"
        env["GIT_EDITOR"] = "/usr/bin/false"
        env["GIT_SEQUENCE_EDITOR"] = "/usr/bin/false"
        env["GIT_SSH_COMMAND"] = "/usr/bin/ssh -o BatchMode=yes"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env["GCM_INTERACTIVE"] = "Never"
        task.environment = env
        let inputPipe = input.map { _ in Pipe() }
        if let inputPipe { task.standardInput = inputPipe } else { task.standardInput = FileHandle.nullDevice }
        let stdout = Pipe()
        let stderr = ErrorReader()
        task.standardOutput = stdout
        task.standardError = stderr.pipe
        let finished = DispatchSemaphore(value:0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        if let inputPipe, let input {
            DispatchQueue.global(qos:.userInitiated).async {
                let writer = inputPipe.fileHandleForWriting
                _ = fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
                try? writer.write(contentsOf:input)
                try? writer.close()
            }
        }
        // 两条管道必须同时排空，且不能让诊断信息混入 -z 的机器输出。
        DispatchQueue.global(qos: .utility).async { stderr.start() }
        let command = args.first ?? ""
        let cancellable = ["diff","log","blame","ls-files","ls-tree","status","check-ignore","rev-parse","cat-file","show","diff-tree","for-each-ref"].contains(command)
        let patch = command == "diff" || (command == "diff-tree" && args.contains("-p")) || (command == "show" && !args.contains("-s"))
        let limit = patch ? 512 * 1024 : (command == "cat-file" ? Document.limit : 64 * 1024 * 1024)
        let handle = stdout.fileHandleForReading
        var buffer = Data(), overflow = false, stopped = false
        var fd = pollfd(fd:handle.fileDescriptor,events:Int16(POLLIN),revents:0)
        while true {
            if cancellable && Task.isCancelled && !stopped {
                stopped = true
                if task.isRunning { task.terminate() }
            }
            let result = poll(&fd,1,80)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0 else { try? handle.close(); break }
            let part = handle.availableData
            if part.isEmpty { break }
            let room = limit - buffer.count
            if part.count > room { overflow = true }
            buffer.append(part.prefix(room))
        }
        if overflow && patch { buffer.append(contentsOf:"\n… 已截断至 512 KiB".utf8) }
        let output = Output(data:buffer)
        finished.wait()
        stderr.waitUntilFinished()
        if stopped { throw CancellationError() }
        if overflow && !patch { throw Failure("Git 输出超过安全上限，结果不可用。") }
        guard task.terminationReason == .exit, accepting.contains(task.terminationStatus) else {
            let detail = stderr.data.isEmpty ? output.text : String(decoding: stderr.data, as: UTF8.self)
            let reason = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure("Git \(args[0]) 失败（\(task.terminationStatus)）：\(reason)")
        }
        return output
    }
}
