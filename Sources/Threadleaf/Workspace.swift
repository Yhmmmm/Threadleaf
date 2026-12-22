import SwiftUI
import AppKit
import Combine

@MainActor
func prompt(_ title: String, _ details: String, _ buttons: [String]) -> Int {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = details
    for label in buttons { alert.addButton(withTitle:label) }
    return alert.runModal().rawValue - 1000
}

@MainActor
func askName(_ title: String, _ button: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 310, height: 26))
    alert.accessoryView = field
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
    return field.stringValue
}

@MainActor
final class Workspace: ObservableObject {
    @Published var projects = [Project]()
    @Published var current: Project?
    @Published var finder: FinderMode?
    @Published var request = FindRequest()
    var recent = [String]()
    var back = [Reading](), forward = [Reading]()
    var restoring = false
    let defaults: UserDefaults
    @Published var groups = ProjectGroups() {
        didSet { if let data = try? JSONEncoder().encode(groups) { defaults.set(data,forKey:"groups") } }
    }

    func moveProject(_ project: Project, to name: String?) {
        guard projects.contains(where: { $0 === project }),
              groups.assignments[project.id] != name else { return }
        if let name, !groups.names.contains(name) { return }

        var updatedGroups = groups
        updatedGroups.move(project.id, to: name)
        if let name { updatedGroups.collapsed.remove(name) }
        groups = updatedGroups
    }

    @discardableResult
    func dropProject(_ project: Project, to group: String?, relativeTo anchor: Project?, after: Bool) -> Bool {
        guard let source = projects.firstIndex(where: { $0 === project }) else { return false }
        if let group, !groups.names.contains(group) { return false }

        let insertion: Int
        if let anchor {
            guard anchor !== project, groups.assignments[anchor.id] == group,
                  let index = projects.firstIndex(where: { $0 === anchor }) else { return false }
            insertion = after ? index + 1 : index
        } else if let last = projects.lastIndex(where: { groups.assignments[$0.id] == group }) {
            guard last != source else { return false }
            insertion = last + 1
        } else {
            insertion = projects.endIndex
        }

        let destination = insertion > source ? insertion - 1 : insertion
        guard destination != source || groups.assignments[project.id] != group else { return false }
        if destination != source {
            var reordered = projects
            reordered.remove(at: source)
            reordered.insert(project, at: destination)
            projects = reordered
        }
        defaults.set(projects.map(\.id), forKey:"roots")
        moveProject(project, to: group)
        return true
    }

    func editGroup(_ old:String? = nil, moving project:Project? = nil) {
        guard let name = askName(old.map { "重命名“\($0)”" } ?? "新建分组",old == nil ? "创建":"保存") else { return }
        do {
            var updatedGroups = groups
            if let old {
                try updatedGroups.rename(old, to: name)
            } else {
                if let project, !projects.contains(where: { $0 === project }) { return }
                try updatedGroups.create(name)
                if let project, let target = updatedGroups.names.last {
                    updatedGroups.move(project.id, to: target)
                    updatedGroups.collapsed.remove(target)
                }
            }
            groups = updatedGroups
        } catch { _ = prompt("分组名称无效",error.localizedDescription,["好"]) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey:"groups"), let saved = try? JSONDecoder().decode(ProjectGroups.self,from:data) {
            groups = saved
        }
        for path in defaults.stringArray(forKey: "roots") ?? [] {
            let url = URL(fileURLWithPath:path)
            if path.hasPrefix("/"), url.resolvingSymlinksInPath().path == path, !projects.contains(where:{ $0.id == path }) {
                let p = Project(url)
                p.workspace = self
                projects.append(p)
            }
        }
        current = projects.first { $0.id == defaults.string(forKey:"active") } ?? projects.first
        if let current { recent = [current.id]; current.activate() }
    }

    func select(_ p: Project?) {
        if current !== p {
            record()
            current?.cancelOpening()
            current?.deactivate()
        }
        current = p
        if let p { recent.removeAll { $0 == p.id }; recent.insert(p.id,at:0) }
        defaults.set(projects.map(\.id), forKey:"roots")
        defaults.set(p?.id, forKey:"active")
        p?.activate()
    }

    func add(_ urls: [URL]) {
        var last: Project?
        for url in urls {
            let root = url.standardizedFileURL.resolvingSymlinksInPath()
            guard (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if let p = projects.first(where: { $0.id == root.path }) { last = p }
            else {
                let p = Project(root)
                p.workspace = self
                if p.related.contains(where:\.changingFiles) {
                    _ = prompt("项目正在更新","请等待分支切换或拉取结束后再添加此目录。",["好"])
                    continue
                }
                projects.append(p)
                last = p
            }
        }
        if let last { select(last) }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func remove(_ p: Project) {
        guard canClose([p]) else { return }
        projects.removeAll { $0 === p }
        groups.move(p.id,to:nil)
        select(p === current ? projects.first : current)
    }

    func canClose(_ items: [Project]) -> Bool {
        if items.contains(where: { $0.writing }) {
            _ = prompt("Git 操作正在进行","请等操作完成后再关闭。",["好"])
            return false
        }
        return items.allSatisfy { p in p.docs.allSatisfy { p.mayClose($0) } }
    }
}

struct Snapshot {
    var head = ""
    var historyError = ""
    var changes = [Change]()
    private(set) var treeStatus = TreeStatusIndex([])
    var history = [GraphRow]()
    var branch = ""
    var branches = [String]()
    var error = ""
    init() {}
    init(repo: Repo, complete: Bool = true) throws {
        changes = try repo.status()
        treeStatus = TreeStatusIndex(changes)
        (head,branch) = try repo.overview()
        guard complete else { return }
        branches = try repo.readGit(["for-each-ref","--format=%(refname:strip=2)","refs/heads/"])
            .split(separator:"\n").map(String.init)
        do { history = try repo.historyGraph() }
        catch { historyError = error.localizedDescription }
    }
}

@MainActor
final class Project: ObservableObject, Identifiable {
    weak var workspace: Workspace?
    var related: [Project] {
        (workspace?.projects ?? [self]).filter {
            root.pathComponents.starts(with:$0.root.pathComponents) || $0.root.pathComponents.starts(with:root.pathComponents)
        }
    }
    let root: URL
    nonisolated let id: String
    var name: String { root.lastPathComponent }
    @Published var docs = [Document]()
    var diskCheck = 0
    @Published var selected: Document?
    @Published var preview: (String,String)? { didSet { if preview == nil { reviewJob?.cancel(); review = nil; reviewData = ReviewData() } } }
    @Published var state = Snapshot()
    @Published var historyScope = HistoryScope.branch
    @Published var historySelection:String?
    @Published var historyLimit = 100
    @Published var checking = true
    private var historyAnchors = [String]()
    @Published var historyVisible = false
    @Published var expanded = Set<String>()
    private var historyTask: Task<Void,Never>?
    @Published var busy = false
    @Published var writing = false
    @Published var changingFiles = false
    @Published var message = ""
    @Published var error: String?
    @Published var notice = ""
    @Published var filter = ""
    @Published var unavailable = false
    @Published var review: ReviewTarget?
    @Published var patchRow: Int?
    @Published var reviewData = ReviewData()
    var reviewJob:Task<ReviewData,Error>?
    var opening:Task<Void,Never>?
    weak var transient:Document?
    var watcher:FolderWatch?
    var restored = false
    @Published var query = ""
    @Published var fileRevision = 0
    @Published var generation = 0
    private var subscriptions = [String:AnyCancellable]()
    private var requestedRefresh = false

    init(_ root: URL) { self.root = root; id = root.path }

    func fileStatus(_ url: URL, folder: Bool = false) -> TreeStatus? {
        let prefix = id == "/" ? "/" : id + "/"
        let path = url.path
        guard path.hasPrefix(prefix) else { return nil }
        return state.treeStatus[String(path.dropFirst(prefix.count)), folder:folder]
    }

    @Published var revealID:String?
    func retarget(_ doc:Document,to url:URL) {
        let subscription = subscriptions.removeValue(forKey:doc.id)
        doc.url = url
        subscriptions[doc.id] = subscription
        objectWillChange.send()
        persist()
    }

    func attach(_ doc:Document) {
        docs.append(doc)
        doc.owner = self
        subscriptions[doc.id] = doc.$dirty.combineLatest(doc.$external,doc.$displayMode,doc.$showAuthors).sink { [weak self,weak doc] dirty,_,_,_ in
            if dirty && self?.transient === doc { self?.transient = nil }
            self?.objectWillChange.send()
        }
    }

    func open(_ url: URL) {
        guard !changingFiles else { return }
        do {
            let key = url.standardizedFileURL.resolvingSymlinksInPath().path
            if let doc = docs.first(where: { $0.id == key }) { selected = doc }
            else {
                let doc = try Document(url,root:root)
                attach(doc)
                selected = doc
            }
            preview = nil
        } catch { self.error = error.localizedDescription }
    }

    func create() {
        guard !changingFiles, let name = askName("在 \(self.name) 新建文件","创建") else { return }
        guard !name.contains("/"), ![".", "..", ".git"].contains(name),
              root.resolvingSymlinksInPath().path == id else { error = "文件名或目录无效。"; return }
        let url = root.appendingPathComponent(name)
        do {
            try Data().write(to:url,options:.withoutOverwriting)
            open(url)
            for project in related { project.filesChanged() }
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult func save(_ doc: Document) -> Bool {
        do { try doc.save(); refresh(); return true }
        catch { _ = prompt("保存失败",error.localizedDescription,["好"]); return false }
    }

    func saveInBackground(_ doc: Document) {
        guard !changingFiles, !doc.saving, doc.dirty else { return }
        Task {
            do { try await doc.saveAsync(); refresh() }
            catch { self.error = error.localizedDescription }
        }
    }

    func mayClose(_ doc: Document) -> Bool {
        if doc.saving { error = "正在保存，请稍候。"; return false }
        guard doc.dirty else { return true }
        switch prompt("保存对 \(doc.url.lastPathComponent) 的更改？",doc.id,["保存","取消","放弃更改"]) {
        case 0: return save(doc)
        case 2: return true
        default: return false
        }
    }

    func close(_ doc: Document) {
        guard mayClose(doc) else { return }
        docs.removeAll { $0 === doc }
        subscriptions[doc.id] = nil
        if selected === doc { selected = docs.last }
    }

    func checkOpenFiles() {
        diskCheck += 1
        let ticket = diskCheck, base = root
        for doc in docs where !doc.saving {
            let file = doc.url
            Task {
                let disk = await Task.detached { try? Document.read(file,root:base) }.value
                if ticket == diskCheck, file == doc.url, docs.contains(where:{ $0 === doc }) { doc.reconcile(disk) }
            }
        }
    }

    func filesChanged() {
        checkOpenFiles()
        fileRevision += 1
        refresh()
    }

    func loadHistory(more:Bool = false) {
        historyTask?.cancel()
        guard historyVisible, workspace?.current === self else { return }
        if !more { historyAnchors = []; historyLimit = 100 } else { historyLimit += 100 }
        let scope = historyScope, file = selected?.relative, anchors = historyAnchors, limit = historyLimit
        let repo = Repo(root:root)
        historyTask = Task {
            let job = Task.detached { try repo.historyPage(scope:scope,file:file,anchors:anchors,limit:limit) }
            let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            do { (historyAnchors,state.history) = try result.get(); state.historyError = "" }
            catch { state.historyError = error.localizedDescription }
        }
    }

    func refresh() {
        guard !busy else { requestedRefresh = true; return }
        busy = true
        generation += 1
        let repo = Repo(root:root)
        Task {
            state = await Task.detached {
                do { return try Snapshot(repo:repo,complete:false) }
                catch { var empty = Snapshot(); empty.error = error.localizedDescription; return empty }
            }.value
            busy = false
            checking = false
            loadHistory()
            if requestedRefresh { requestedRefresh = false; refresh() }
        }
    }

    func perform(changing: Bool = false, clearMessage: Bool = false, _ operation: @escaping (Repo) throws -> Void) {
        guard !busy, !changingFiles else { error = "正在刷新或写入，请稍后重试。"; return }
        let affected = changing ? related : []
        if affected.contains(where: { $0.writing || $0.docs.contains(where:{ $0.dirty || $0.saving || $0.external }) }) {
            error = "请先保存关联项目的草稿并等待 Git 操作完成。"; return
        }
        busy = true
        writing = true
        for project in affected { project.changingFiles = true }
        preview = nil
        let repo = Repo(root:root)
        Task {
            let result = await Task.detached { () -> String? in
                do { try operation(repo); return nil } catch { return error.localizedDescription }
            }.value
            if let result { error = result }
            else if clearMessage { message = "" }
            for project in affected {
                project.changingFiles = false
                project.fileRevision += 1
                if result == nil {
                    let paths = project.docs.map(\.url)
                    let old = project.selected?.id
                    for doc in project.docs where !doc.dirty { project.close(doc) }
                    for url in paths where FileManager.default.fileExists(atPath:url.path) { project.open(url) }
                    project.selected = project.docs.first { $0.id == old } ?? project.docs.last
                    if project !== self { project.refresh() }
                }
            }
            busy = false
            writing = false
            requestedRefresh = false
            refresh()
        }
    }
}
