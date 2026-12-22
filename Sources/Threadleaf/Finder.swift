import SwiftUI

enum FinderMode:String { case files = "快速打开", text = "搜索内容", projects = "切换项目" }
struct SearchRoot: Sendable {
    let url: URL
    let label:String
    let revision:Int
    let drafts:[String:String]
    let group:String
    let included:Bool
}
struct Match: Sendable {
    let base:URL
    let place:Place
    var detail = ""
}
struct FindRequest: Equatable {
    var text = ""
    var scope = 0
    var ignored = false
    var sensitive = false
    var words = false
    var filter = ""
    var mode = FinderMode.files

    func direct(_ roots:[SearchRoot], current:String?) throws -> (Place,[Match]) {
        func resolve(_ value:String,_ version:String? = nil) -> [Match] {
            let named = roots.filter { value.hasPrefix($0.label+"/") || value.hasPrefix($0.url.lastPathComponent+"/") }
            return roots.compactMap { project in
                let root = project.url, path:String
                if value.isEmpty, let current, current.hasPrefix(root.path+"/") { path = String(current.dropFirst(root.path.count+1)) }
                else if value.hasPrefix("/") {
                    guard value.hasPrefix(root.path+"/") else { return nil }
                    path = String(value.dropFirst(root.path.count+1))
                } else if !named.isEmpty {
                    if value.hasPrefix(project.label+"/") { path = String(value.dropFirst(project.label.count+1)) }
                    else if value.hasPrefix(root.lastPathComponent+"/") { path = String(value.dropFirst(root.lastPathComponent.count+1)) }
                    else { return nil }
                } else {
                    guard project.included else { return nil }
                    path = value
                }
                guard !path.isEmpty, path.split(separator:"/",omittingEmptySubsequences:false).allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." && $0.lowercased() != ".git" }) else { return nil }
                let file = root.appendingPathComponent(path,isDirectory:false)
                if version == nil || version == "磁盘" || version == "未保存" {
                    guard file.resolvingSymlinksInPath().path == file.path,
                          (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { return nil }
                }
                return Match(base:root,place:Place(path:path))
            }
        }
        let place = try Place.parse(text) { !resolve($0).isEmpty }
        return (place,resolve(place.path,place.version).map { hit in
            var result = place
            result.path = hit.place.path
            return Match(base:hit.base,place:result)
        })
    }

    func run(_ roots:[SearchRoot], current:String?, recent:[Match],
             publish:@escaping @Sendable ([Match],String) async -> Void) async throws {
        if mode == .projects {
            let hits = roots.filter { text.isEmpty || ($0.url.path+" "+$0.group).localizedCaseInsensitiveContains(text) }
            await publish(hits.map { Match(base:$0.url,place:Place(path:""),detail:$0.url.path) },"")
            return
        }
        if text.isEmpty { await publish(mode == .files ? recent:[],""); return }
        var place = Place(path:text)
        if mode == .files {
            let direct = try direct(roots,current:current)
            if !direct.1.isEmpty { await publish(direct.1,""); return }
            place = direct.0
            if place.path.hasPrefix("/") || place.path.isEmpty || place.version != nil { throw Notice("找不到此位置或版本。") }
        }
        try await Task.sleep(for:.milliseconds(mode == .files ? 24:110))
        let pattern = NSRegularExpression.escapedPattern(for:text)
        let regex = try NSRegularExpression(pattern:words ? "\\b"+pattern+"\\b":pattern,options:sensitive ? []:.caseInsensitive)
        var hits = [Match](), skipped = 0
        for project in roots where project.included {
            try Task.checkCancellation()
            let root = project.url
            let index = await RecentIndexes.shared.get(root,project.revision,ignored)
            try Task.checkCancellation()
            if mode == .files {
                for url in index.search(place.path) {
                    var target = place
                    target.path = String(url.path.dropFirst(root.path.count+1))
                    hits.append(Match(base:root,place:target))
                }
            } else {
                let reader = try SearchReader(root)
                let paths = Array(project.drafts.keys.sorted()) + index.paths.filter { project.drafts[$0] == nil }
                for path in paths {
                    try Task.checkCancellation()
                    if !filter.isEmpty && !path.localizedCaseInsensitiveContains(filter) { continue }
                    let value:String?
                    if let draft = project.drafts[path] { value = draft }
                    else {
                        value = reader.text(path)
                    }
                    guard let value else { skipped += 1; continue }
                    let ns = value as NSString
                    var offset = 0, line = 1
                    while offset < ns.length {
                        try Task.checkCancellation()
                        let range = ns.lineRange(for:NSRange(location:offset,length:0))
                        if let m = regex.firstMatch(in:value,range:range) {
                            let col = ns.substring(with:NSRange(location:offset,length:m.range.location-offset)).count+1
                            let start = max(offset,m.range.location-42)
                            let snippet = ns.substring(with:NSRange(location:start,length:min(160,NSMaxRange(range)-start)))
                            hits.append(Match(base:root,place:Place(path:path,line:line,column:col),detail:snippet))
                            if hits.count == 1 || hits.count % 12 == 0 { await publish(hits,"搜索中…") }
                        }
                        if hits.count >= 120 { break }
                        offset = NSMaxRange(range)
                        line += 1
                    }
                    if hits.count >= 120 { break }
                }
            }
            if hits.count >= 120 { break }
        }
        await publish(Array(hits.prefix(120)),(hits.count >= 120 ? "仅显示前 120 项  ":"")+(skipped > 0 ? "跳过 \(skipped) 个非文本、超限或不可读文件":""))
    }
}

actor RecentIndexes {
    static let shared = RecentIndexes()
    private var entries = [(URL,Int,Bool,FileIndex)]()
    func get(_ root:URL,_ revision:Int,_ ignored:Bool) -> FileIndex {
        if let hit = entries.first(where:{ $0.0 == root && $0.1 == revision && $0.2 == ignored }) { return hit.3 }
        let index = FileIndex(root:root,excludingIgnored:!ignored)
        if !Task.isCancelled {
            entries.removeAll { $0.0 == root && $0.2 == ignored }
            entries.insert((root,revision,ignored,index),at:0)
            entries = Array(entries.prefix(3))
        }
        return index
    }
}

struct FinderPanel:View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var w: Workspace
    @FocusState private var focus:Bool
    @State private var results = [Match]()
    @State private var message = ""
    @State private var selected = 0
    @State private var ready:FindRequest?
    @State private var pending:FindRequest?
    @State private var token = UUID()
    var body:some View {
        VStack(spacing:10) {
            HStack {
                Image(systemName:"magnifyingglass")
                TextField(w.request.mode.rawValue,text:$w.request.text)
                    .textFieldStyle(.plain).font(.title3).focused($focus)
                    .onSubmit { if ready == w.request { choose() } else { pending = w.request } }
                    .onKeyPress(.downArrow) { selected = min(max(0,results.count-1),selected+1); return .handled }
                    .onKeyPress(.upArrow) { selected = max(0,selected-1); return .handled }
                Tool("xmark","关闭搜索") { w.dismissFinder() }
            }
            if w.request.mode != .projects {
                HStack {
                    Picker("范围",selection:$w.request.scope) {
                        Text("当前项目").tag(0); Text("同组").tag(1); Text("全部项目").tag(2)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:250)
                    Toggle("包含忽略项",isOn:$w.request.ignored)
                    Spacer()
                    if w.request.mode == .text {
                        Toggle("区分大小写",isOn:$w.request.sensitive)
                        Toggle("整词",isOn:$w.request.words)
                    }
                }.controlSize(.small)
                if w.request.mode == .text { TextField("路径包含",text:$w.request.filter).textFieldStyle(.roundedBorder) }
            }
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(results.indices,id:\.self) { i in
                            let hit = results[i]
                            let project = w.projects.first { $0.root == hit.base }
                            Button { selected = i; choose() } label: {
                                VStack(alignment:.leading,spacing:2) {
                                    Text((project.map(w.label) ?? "") + (hit.place.path.isEmpty ? "":"/"+hit.place.path) + (hit.place.line == 1 ? "":" · \(hit.place.line):\(hit.place.column)"))
                                        .lineLimit(1).truncationMode(.middle)
                                    if !hit.detail.isEmpty { Text(hit.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1) }
                                }.padding(6).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                    .background(i == selected ? accent.opacity(0.18):Color.clear,in:RoundedRectangle(cornerRadius:5))
                            }.buttonStyle(.plain).id(i)
                        }
                    }
                }.onChange(of:selected) { reader.scrollTo(selected) }
            }.frame(height:230)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }.padding(14).frame(width:620).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8))
        .shadow(radius:12).onAppear { focus = true }.onExitCommand { w.dismissFinder() }
        .task(id:w.request) { await search() }
    }

    func choose() {
        guard ready == w.request, results.indices.contains(selected),
              let p = w.projects.first(where:{$0.root == results[selected].base}) else { return }
        let place = results[selected].place
        if w.request.mode == .projects { w.select(p); w.finder = nil }
        else if let version = place.version, version != "磁盘", version != "未保存" {
            w.record(); w.restoring = true
            if w.current !== p { w.select(p) }
            w.restoring = false; w.finder = nil
            p.show(.snapshot(place.path,version,place.line),remember:false)
        } else { p.navigate(p.root.appendingPathComponent(place.path),to:place) }
    }

    @MainActor func search() async {
        let key = w.request, ticket = UUID()
        if pending != key { pending = nil }
        token = ticket; selected = 0; results = []; ready = nil; message = "搜索中…"
        guard let current = w.current else { return }
        let group = w.groups.assignments[current.id]
        var ordered = w.projects.sorted { a,b in
            (w.recent.firstIndex(of:a.id) ?? Int.max) < (w.recent.firstIndex(of:b.id) ?? Int.max)
        }
        if key.mode == .projects, key.text.isEmpty, let i = ordered.firstIndex(where:{ $0 === current }) { ordered.append(ordered.remove(at:i)) }
        let roots = ordered.map { p in
            SearchRoot(url:p.root,label:w.label(p),revision:p.fileRevision,
                drafts:Dictionary(uniqueKeysWithValues:p.docs.filter(\.dirty).map { ($0.relative,$0.text) }),
                group:w.groups.assignments[p.id] ?? "未分组",
                included:key.scope == 2 || p === current || (key.scope == 1 && w.groups.assignments[p.id] == group))
        }
        let recent = ordered.filter { p in roots.contains(where:{ $0.included && $0.url == p.root }) }.flatMap { p in
            p.docs.reversed().map { Match(base:p.root,place:Place(path:$0.relative)) }
        }
        let file = current.selected?.id
        let job = Task.detached(priority:.userInitiated) {
            try await key.run(roots,current:file,recent:recent) { items,note in
                await MainActor.run {
                    guard token == ticket, key == w.request, w.finder != nil else { return }
                    results = items; ready = key
                    message = items.isEmpty && note.isEmpty ? "无匹配结果":note
                    if pending == key {
                        pending = nil
                        if items.count == 1 || key.mode != .files || Set(items.map { $0.base }).count == 1 { choose() }
                        else if items.count > 1 { message = "请选择目标路径" }
                    }
                }
            }
        }
        do { try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() } }
        catch { if !Task.isCancelled && key == w.request { message = error.localizedDescription } }
    }
}

extension Workspace {
    func present(_ mode:FinderMode) {
        guard current != nil else { return }
        if request.mode != mode { request = FindRequest(mode:mode) }
        if mode != .text { request.text = "" }
        finder = mode
    }
    func dismissFinder() {
        finder = nil
        if let view = current?.selected?.view { view.window?.makeFirstResponder(view) }
    }
}
