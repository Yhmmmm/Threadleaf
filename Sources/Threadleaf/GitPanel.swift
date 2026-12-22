import SwiftUI

struct GitPanel: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var p: Project
    @FocusState private var listFocused:Bool
    @State private var rowKey:String?
    private var history: Bool { p.historyVisible }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Git").font(.headline)
                Spacer()
                if p.busy { ProgressView().controlSize(.small) }
                Tool("arrow.clockwise","刷新状态") { p.refresh() }
            }
            if p.checking { Text("正在检查仓库…").foregroundStyle(.secondary); Spacer() }
            else if !p.state.error.isEmpty {
                Text(p.state.error).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
            } else {
                controls
                Picker("视图",selection:$p.historyVisible) {
                    Text("变更").tag(false)
                    Text("历史").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                if history {
                    Picker("范围",selection:$p.historyScope) {
                        ForEach(HistoryScope.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.onChange(of:p.historyScope) { p.loadHistory() }
                     .onChange(of:p.selected?.id) { if p.historyScope == .file { p.loadHistory() } }
                }
                TextField(history ? "筛选已加载的历史":"按路径筛选",text:$p.filter).textFieldStyle(.roundedBorder)
                ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:7) {
                        if history {
                            if !p.state.historyError.isEmpty { Text(p.state.historyError).foregroundStyle(.orange).textSelection(.enabled) }
                            else if p.state.history.isEmpty { Text("暂无提交").foregroundStyle(.secondary) }
                            GraphHistory(p:p)
                            if p.state.history.count >= p.historyLimit { Button("加载更多") { p.loadHistory(more:true) } }
                        } else {
                            // Keep each file a direct lazy child, even for very large working trees.
                            group(false,conflict:true)
                            group(false)
                            Divider()
                            group(true)
                        }
                    }
                }.focusable().focused($listFocused)
                .onKeyPress(.downArrow) { step(1,reader) }
                .onKeyPress(.upArrow) { step(-1,reader) }
                }
                if !history {
                    Divider()
                    TextField("提交说明",text:$p.message,axis:.vertical)
                        .lineLimit(2...6).textFieldStyle(.roundedBorder).disabled(p.writing)
                    Button {
                        p.confirmIndex()
                    } label: {
                        Label("提交已暂存更改",systemImage:"checkmark.circle").frame(maxWidth:.infinity)
                    }.buttonStyle(.borderedProminent)
                        .disabled(p.busy || !p.state.changes.contains(where:\.staged) ||
                                  p.message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }.onChange(of:history) { p.loadHistory() }.padding(13).frame(minWidth:240,idealWidth:285,maxWidth:.infinity)
    }

    func step(_ delta:Int,_ reader:ScrollViewProxy) -> KeyPress.Result {
        guard !history else { return .ignored }
        let rows = [0,1,2].flatMap { section in
            p.state.changes.filter { item in
                (item.conflict ? 0:item.staged ? 2:1) == section && (p.filter.isEmpty || item.path.localizedCaseInsensitiveContains(p.filter))
            }
        }
        guard !rows.isEmpty else { return .ignored }
        let next = (rows.firstIndex { $0.rowKey == rowKey } ?? -1) + delta
        let item = rows[max(0,min(next,rows.count-1))]
        rowKey = item.rowKey
        reader.scrollTo(item.rowKey)
        p.show(.diff(item.path,item.staged),remember:false)
        return .handled
    }
    var controls: some View {
        VStack(spacing:10) {
            Menu {
                Button("切换本地分支…") {
                    let repo = Repo(root:p.root)
                    Task {
                        do {
                            let names = try await Task.detached {
                                try repo.readGit(["for-each-ref","--format=%(refname:strip=2)","refs/heads/"]).split(separator:"\n").map(String.init)
                            }.value
                            guard !names.isEmpty else { p.error = "暂无本地分支"; return }
                            let picker = NSPopUpButton(frame:NSRect(x:0,y:0,width:300,height:28))
                            picker.addItems(withTitles:names)
                            let alert = NSAlert()
                            alert.messageText = "切换本地分支"
                            alert.accessoryView = picker
                            alert.addButton(withTitle:"切换")
                            alert.addButton(withTitle:"取消")
                            if alert.runModal() == .alertFirstButtonReturn, let name = picker.titleOfSelectedItem {
                                p.perform(changing:true) { try $0.branch(name,create:false) }
                            }
                        } catch { p.error = error.localizedDescription }
                    }
                }
                Button("新建并切换分支…") {
                    if let name = askName("新建本地分支","创建") { p.perform(changing:true) { try $0.branch(name,create:true) } }
                }

            } label: { Label(p.state.branch.isEmpty ? "游离 HEAD":p.state.branch,systemImage:"arrow.triangle.branch") }
            HStack(spacing:6) {
                RemoteAction(title:"抓取",symbol:"arrow.down.to.line",hint:"从 origin 获取远端更新") {
                    p.perform { try $0.fetch() }
                }
                RemoteAction(title:"拉取",symbol:"arrow.down.circle",hint:"从上游快进当前分支") {
                    p.perform(changing:true) { try $0.pull() }
                }
                RemoteAction(title:"推送",symbol:"arrow.up.circle",hint:"推送当前分支到 origin") {
                    let branch = p.state.branch
                    if prompt("推送到 origin/\(branch)？",p.id,["取消","推送"]) == 1 {
                        p.perform { try $0.push(branch) }
                    }
                }.disabled(p.state.branch.isEmpty)
            }
        }.disabled(p.busy)
    }

    @ViewBuilder func group(_ staged:Bool, conflict:Bool = false) -> some View {
        let files = p.state.changes.filter { $0.staged == staged && $0.conflict == conflict && (p.filter.isEmpty || $0.path.localizedCaseInsensitiveContains(p.filter)) }
        HStack {
            Text(conflict ? "冲突":staged ? "已暂存":"工作区").fontWeight(.medium)
            Text("\(files.count)").foregroundStyle(.secondary)
        }.padding(.vertical,3)
        if files.isEmpty && !conflict { Text(!p.filter.isEmpty ? "没有匹配项":staged ? "暂无暂存文件":"工作区干净").font(.caption).foregroundStyle(.secondary) }
        ForEach(files,id:\.rowKey) { item in
            HStack(spacing:4) {
                Button {
                    rowKey = item.rowKey; listFocused = true
                    p.show(.diff(item.path,staged))
                } label: {
                    HStack {
                        Text(item.code).monospaced().foregroundStyle(item.code == "D" ? Color.red:Color.teal)
                        Text(item.path.replacingOccurrences(of:"\n",with:"↵")).lineLimit(1).truncationMode(.middle)
                        if p.docs.contains(where:{ $0.relative == item.path && $0.dirty }) { Text("草稿").foregroundStyle(.orange) }
                        Spacer(minLength:0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.path)
                Tool(staged ? "minus.circle":"plus.circle",staged ? "取消暂存":"暂存") {
                    p.perform { repo in
                        if staged { try repo.unstage(item.path) } else { try repo.stage(item.path) }
                    }
                }
            }.background(rowKey == item.rowKey ? accent.opacity(0.12):.clear)
            .disabled(p.writing).id(item.rowKey)
        }
    }
}
