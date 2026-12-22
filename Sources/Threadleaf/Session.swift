import SwiftUI
import CoreServices

final class FolderWatch {
    private var stream: FSEventStreamRef?
    let changed:(Bool)->Void
    init(_ root:URL, changed:@escaping (Bool)->Void) {
        self.changed = changed
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        stream = FSEventStreamCreate(nil,{ _,info,count,paths,flags,_ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
            let values = paths.assumingMemoryBound(to:UnsafePointer<CChar>.self)
            var relevant = false, structural = false
            for i in 0..<count {
                let path = String(cString:values[i])
                if path.contains("/.threadleaf-") || (path.contains("/.git/") && path.hasSuffix(".lock")) { continue }
                if path.contains("/.git/") && !path.hasSuffix("/index") && !path.hasSuffix("/HEAD") && !path.contains("/refs/") { continue }
                relevant = true
                let mask = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagMustScanSubDirs
                if flags[i] & UInt32(mask) != 0 || path.hasSuffix(".gitignore") { structural = true }
            }
            if relevant { watcher.changed(structural) }
        },&context,[root.path] as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.18,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        if let stream { FSEventStreamSetDispatchQueue(stream,.main); FSEventStreamStart(stream) }
    }
    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}
private struct TabState:Codable {
    let path:String
    let range:NSRange
    let scroll:NSPoint?
}

extension Project {
    func persist() {
        guard restored else { return }
        let tabs = docs.sorted { $0 === selected && $1 !== selected }.prefix(16).map {
            TabState(path:$0.relative,range:$0.selection,scroll:$0.view?.enclosingScrollView?.contentView.bounds.origin ?? $0.scrollPoint)
        }
        workspace?.defaults.set(try? JSONEncoder().encode(tabs),forKey:"tabs:"+id)
    }
    func deactivate() {
        persist()
        watcher = nil
        reviewJob?.cancel()
        fileRevision += 1
    }
    func activate() {
        let base = root
        Task { @MainActor in
            await startSession(base)
        }
    }
    private func startSession(_ base:URL) async {
            let available:Bool = await Task.detached { () -> Bool in
                guard base.resolvingSymlinksInPath().path == base.path,
                      let info = try? base.resourceValues(forKeys:[.isDirectoryKey,.isReadableKey]) else { return false }
                return info.isDirectory == true && info.isReadable == true
            }.value
            guard workspace?.current === self else { return }
            unavailable = !available
            guard available else { return }
            watcher = FolderWatch(base) { [weak self] structural in
                guard let self, self.workspace?.current === self else { return }
                if structural { self.filesChanged() } else { self.checkOpenFiles(); self.refresh() }
            }
            checkOpenFiles()
            refresh()
            guard !restored else { return }
            restored = true
            guard let bytes = workspace?.defaults.data(forKey:"tabs:"+id),
                  let tabs = try? JSONDecoder().decode([TabState].self,from:bytes) else { return }
            for tab in tabs.prefix(16) {
                let url = base.appendingPathComponent(tab.path,isDirectory:false)
                guard let doc = await Task.detached(operation:{ try? Document(url,root:base) }).value,
                      !docs.contains(where:{ $0.id == doc.id }) else { continue }
                let length = (doc.text as NSString).length
                if tab.range.location <= length && tab.range.length <= length-tab.range.location { doc.selection = tab.range }
                doc.scrollPoint = tab.scroll
                attach(doc)
                if selected == nil { selected = doc }
            }
    }
    func relocate() {
        guard let w = workspace, !writing, docs.isEmpty else { error = "请先处理打开的标签。"; return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let new = panel.url?.resolvingSymlinksInPath(),
              let i = w.projects.firstIndex(where:{ $0 === self }) else { return }
        guard !w.projects.contains(where:{ $0.id == new.path }) else { error = "项目已存在"; return }
        let p = Project(new)
        p.workspace = w
        w.projects[i] = p
        let group = w.groups.assignments.removeValue(forKey:id)
        w.groups.assignments[p.id] = group
        w.select(p)
    }
}

struct ConflictBar:View {
    @ObservedObject var doc:Document
    let p:Project
    @State private var compare = false
    @State private var disk = ""
    var body:some View {
        HStack {
            Text("磁盘文件已更新或不可用").foregroundStyle(.orange)
            Spacer()
            Button("比较") {
                let doc = self.doc
                Task {
                    do {
                        let data = try await Task.detached { try Document.read(doc.url,root:doc.root) }.value
                        disk = String(decoding:data,as:UTF8.self)
                        compare = true
                    } catch { p.error = error.localizedDescription }
                }
            }
            Button("另存草稿…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = doc.url.lastPathComponent + ".draft"
                if panel.runModal() == .OK, let url = panel.url {
                    do { try Data(doc.text.utf8).write(to:url,options:.withoutOverwriting) }
                    catch { p.error = error.localizedDescription }
                }
            }
            Button("重载") {
                if prompt("放弃当前草稿并重载？",doc.relative,["取消","重载"]) == 1 {
                    do { doc.reconcile(try Document.read(doc.url,root:doc.root),discard:true) }
                    catch { p.error = error.localizedDescription }
                }
            }
        }.controlSize(.small).padding(6).sheet(isPresented:$compare) {
            VStack {
                HSplitView {
                    VStack { Text("磁盘"); ScrollView { Text(disk).textSelection(.enabled) } }
                    VStack { Text("草稿"); ScrollView { Text(doc.text).textSelection(.enabled) } }
                }.font(.body.monospaced())
                Button("关闭") { compare = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(width:760,height:480)
        }
    }
}
