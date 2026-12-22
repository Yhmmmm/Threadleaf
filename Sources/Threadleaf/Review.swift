import SwiftUI

enum ReviewTarget:Hashable {
    case diff(String,Bool)
    case commit(String)
    case historical(String,String?)
    case snapshot(String,String,Int)
    var title:String {
        switch self {
        case let .diff(path,index): return (index ? "已暂存 · HEAD → 索引 · ":"工作区 · 索引 → 磁盘 · ")+path
        case let .commit(id): return "提交 "+id.prefix(12)
        case let .historical(id,path): return id.prefix(12)+" · "+(path ?? "全部变更")
        case let .snapshot(path,version,line): return "只读 · \(version.prefix(12)) · \(path):\(line)"
        }
    }
}
struct DiffLine {
    let text:String
    var old:Int?
    var new:Int?
    var header = false
    static func parse(_ patch:String) -> [DiffLine] {
        var a = 0, b = 0, active = false
        return patch.components(separatedBy:"\n").map { text in
            var row = DiffLine(text:text)
            if text.hasPrefix("@@ ") {
                let parts = text.split(separator:" ")
                if parts.count >= 4, let x = Int(parts[1].dropFirst().prefix(while:\.isNumber)),
                   let y = Int(parts[2].dropFirst().prefix(while:\.isNumber)) {
                    a = x; b = y; active = true; row.header = true
                }
            } else if text.hasPrefix("diff --") { active = false }
            else if active {
                if text.first == " " || text.first == "-" { row.old = a; a += 1 }
                if text.first == " " || text.first == "+" { row.new = b; b += 1 }
            }
            return row
        }
    }
}
struct ReviewData {
    var body = ""
    var files = [String]()
    var rows = [DiffLine]()
    var parent = ""
    var version = ""
    var disk:Data?
    var failure = false
    static func read(_ target:ReviewTarget,repo:Repo) throws -> ReviewData {
        var data = ReviewData()
        switch target {
        case let .snapshot(path,version,_):
            data.body = try repo.blob(path,version:version)
            return data
        case let .diff(path,staged):
            let url = repo.root.appendingPathComponent(path)
            if !staged { data.disk = try? Document.read(url,root:repo.root) }
            let oid = try repo.indexObject(path)
            let indexVersion = oid.map { "索引@" + $0 } ?? "索引"
            data.parent = staged ? ((try? repo.readGit(["rev-parse","--verify","HEAD"]).trimmingCharacters(in:.newlines)) ?? "") : indexVersion
            data.version = staged ? indexVersion:"磁盘"
            data.body = try repo.diff(path,staged:staged)
            guard try repo.indexObject(path) == oid else { throw Notice("索引已更新，请重新查看差异。") }
            if !staged, data.disk != (try? Document.read(url,root:repo.root)) { throw Notice("磁盘已更新，请重选差异。") }
        case .commit(let id),.historical(let id,_):
            guard id.count >= 7, id.allSatisfy(\.isHexDigit) else { throw Notice("提交号无效。") }
            let info = try repo.readGit(["show","-s","--no-show-signature","--format=%H%x00%P%x00%an · %ai%n%s",id,"--"]).components(separatedBy:"\0")
            guard info.count == 3 else { throw Notice("提交信息不可用。") }
            data.version = info[0]
            data.parent = info[1].split(separator:" ").first.map(String.init) ?? ""
            let refs = data.parent.isEmpty ? [data.version]:[data.parent,data.version]
            if case .commit = target {
                data.body = info[2] + (data.parent.isEmpty ? "首次提交 · 与空树比较":"与第一父提交 \(data.parent.prefix(12)) 比较")
                data.files = try repo.readGit(["diff-tree","--root","--no-commit-id","-r","--no-renames","--name-only","-z"]+refs+["--"]).split(separator:"\0").map(String.init)
                return data
            }
            if case let .historical(_,path) = target {
                let args = ["diff-tree","--root","--no-commit-id","-p","--no-color","--no-ext-diff","--no-textconv","--no-renames"] + refs
                data.body = try repo.readGit(args + ["--"] + (path.map { [$0] } ?? []))
            }
        }
        if data.body.isEmpty { data.body = "空文件或无文本差异" }
        data.rows = DiffLine.parse(data.body)
        return data
    }
}
extension Project {
    func show(_ target:ReviewTarget,remember:Bool = true,row:Int? = nil) {
        if remember { workspace?.record() }
        cancelOpening()
        reviewJob?.cancel()
        review = target
        patchRow = row
        reviewData = ReviewData()
        preview = (target.title,"正在读取…")
        let repo = Repo(root:root)
        let job = Task.detached(priority:.userInitiated) { try ReviewData.read(target,repo:repo) }
        reviewJob = job
        Task {
            let result = await job.result
            guard review == target, !job.isCancelled else { return }
            do { reviewData = try result.get() }
            catch { reviewData = ReviewData(body:error.localizedDescription,failure:true) }
            if patchRow == nil { patchRow = reviewData.rows.firstIndex(where:\.header) }
            preview = (target.title,reviewData.body)
        }
    }
    func jump(_ i:Int) {
        guard reviewData.rows.indices.contains(i) else { return }
        let row = reviewData.rows[i]
        guard let n = row.new ?? row.old else { return }
        patchRow = i
        switch review {
        case let .diff(path,staged):
            if !staged && row.new != nil {
                guard let disk = reviewData.disk, !docs.contains(where:{ $0.relative == path && !$0.text.utf8.elementsEqual(disk) }) else {
                    error = "草稿与磁盘不同，无法直接套用行号。"; return
                }
                let file = root.appendingPathComponent(path), base = root, old = reviewJob
                Task {
                    let now = await Task.detached { try? Document.read(file,root:base) }.value
                    guard reviewJob == old, review != nil else { return }
                    guard now == disk else { error = "磁盘已变化，请重新查看差异。"; return }
                    navigate(file,to:Place(path:path,line:n))
                }
            } else { show(.snapshot(path,row.new == nil ? reviewData.parent:reviewData.version,n)) }
        case let .historical(_,path?):
            show(.snapshot(path,row.new == nil ? reviewData.parent:reviewData.version,n))
        default: break
        }
    }

    func confirmIndex() {
        let repo = Repo(root:root), message = message
        Task {
            do {
                let review = try await Task.detached { try repo.inspectIndex() }.value
                guard workspace?.current === self, !writing, !review.paths.isEmpty else { return }
                let paths = review.paths.map { $0.debugDescription }.joined(separator:"\n")
                let alert = NSAlert()
                alert.messageText = "提交 \(review.paths.count) 个已暂存文件？"
                alert.informativeText = id + "\n" + (review.branch.isEmpty ? "游离 HEAD":review.branch) + "\n" + message
                let scroll = NSTextView.scrollableTextView()
                scroll.frame = NSRect(x:0,y:0,width:400,height:150)
                let text = scroll.documentView as! NSTextView
                text.string = paths
                text.isEditable = false
                alert.accessoryView = scroll
                alert.addButton(withTitle:"取消")
                alert.addButton(withTitle:"提交")
                if alert.runModal() == .alertSecondButtonReturn && message == self.message {
                    perform(clearMessage:true) { try $0.confirmedCommit(message,review:review) }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
struct ReviewPane:View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var p:Project
    let target:ReviewTarget
    var data:ReviewData { p.reviewData }
    var body:some View {
        Group {
            if data.failure || p.preview?.1 == "正在读取…" { Text(p.preview?.1 ?? "").textSelection(.enabled).padding() }
            else {
                switch target {
                case .commit(let id):
                    VStack(alignment:.leading) {
                        Text(data.body).textSelection(.enabled)
                        HStack {
                            Button("复制哈希") { copyText(id) }
                            Button("全部变更") { p.show(.historical(id,nil)) }
                            Text("\(data.files.count) 个文件").foregroundStyle(.secondary)
                        }
                        ScrollView {
                            LazyVStack(alignment:.leading) {
                                ForEach(data.files,id:\.self) { file in
                                    HStack {
                                        Button(file) { p.show(.historical(id,file)) }.buttonStyle(.plain).lineLimit(1).truncationMode(.middle).help(file)
                                        Spacer()
                                        Tool("doc.text","读取当时版本") { p.show(.snapshot(file,id,1)) }
                                    }
                                }
                            }
                        }
                    }.padding()
                case let .snapshot(path,version,line):
                    VStack {
                        Button("复制位置") { copyText("\(p.workspace?.label(p) ?? p.name)/\(path)#L\(line)\n版本：\(version)") }
                        ReadOnlySource(text:data.body,line:line)
                    }
                default: patch
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
    var patch:some View {
        VStack {
            HStack {
                Tool("chevron.up","上一变更块") { move(-1) }
                Tool("chevron.down","下一变更块") { move(1) }
                Text("旧行    新行").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Tool("doc.on.doc","复制当前变更块") { copyHunk() }
            }.padding(.horizontal,12)
            ScrollViewReader { reader in
                ScrollView([.horizontal,.vertical]) {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(data.rows.indices,id:\.self) { i in
                            let row = data.rows[i]
                            let color:Color = row.header ? .blue : row.text.hasPrefix("+") ? .green : row.text.hasPrefix("-") ? .red:.primary
                            HStack(spacing:8) {
                                Text(row.old.map(String.init) ?? "").frame(width:48,alignment:.trailing)
                                Text(row.new.map(String.init) ?? "").frame(width:48,alignment:.trailing)
                                Text(row.text.isEmpty ? " ":row.text).fixedSize().foregroundStyle(color).textSelection(.enabled)
                            }.frame(minHeight:20).contentShape(Rectangle())
                            .background(p.patchRow == i ? accent.opacity(0.2):color.opacity(color == .primary ? 0:0.06))
                            .onTapGesture(count:2) { p.jump(i) }.onTapGesture { p.patchRow = i }.id(i)
                        }
                    }.font(Font(Preferences.shared.options.font))
                }.focusable().onKeyPress(.return) { if let i = p.patchRow { p.jump(i) }; return .handled }
                .defaultScrollAnchor(.topLeading)
                .onChange(of:p.patchRow,initial:true) { if let i = p.patchRow { reader.scrollTo(i,anchor:.center) } }
            }
        }
    }
    func move(_ delta:Int) {
        let indices = data.rows.indices.filter { data.rows[$0].header }
        let row = p.patchRow ?? -1
        p.patchRow = delta > 0 ? indices.first(where:{ $0 > row }) ?? indices.first : indices.last(where:{ $0 < row }) ?? indices.last
    }
    func copyHunk() {
        let rows = data.rows
        guard let start = rows.indices.last(where:{ $0 <= (p.patchRow ?? -1) && rows[$0].header }) ?? rows.firstIndex(where:\.header) else { return }
        let end = rows.indices.first { $0 > start && (rows[$0].header || rows[$0].text.hasPrefix("diff --")) } ?? rows.count
        copyText(target.title+"\n"+rows[start..<end].map(\.text).joined(separator:"\n"))
    }
}
struct ReadOnlySource:NSViewRepresentable {
    let text:String
    let line:Int
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isRichText = false
        view.font = Preferences.shared.options.font
        view.string = text
        let range = Place(path:"",line:line,end:line).range(in:text).0
        view.setSelectedRange(range)
        DispatchQueue.main.async { view.scrollRangeToVisible(range) }
        return scroll
    }
    func updateNSView(_ view:NSScrollView,context:Context) {}
}
