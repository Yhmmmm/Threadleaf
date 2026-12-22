import SwiftUI
import AppKit

struct Editor: NSViewRepresentable {
    @ObservedObject private var preferences = Preferences.shared
    @ObservedObject var doc: Document
    var locked: Bool
    var head: String

    final class Coordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
        let doc: Document
        weak var editor: NSTextView?
        func textView(_ textView: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            let text = textView.string as NSString
            guard charIndex != NSNotFound, charIndex <= text.length else { return menu }
            editor = textView
            let line = LineInfo.lineNumber(text,at:charIndex)
            let result = menu.copy() as? NSMenu ?? menu
            let item = NSMenuItem(title:"查看第 \(line) 行提交信息",action:#selector(showBlame(_:)),keyEquivalent:"")
            item.target = self
            item.tag = line
            result.insertItem(.separator(),at:0)
            result.insertItem(item,at:0)
            let toggle = NSMenuItem(title:doc.showAuthors ? "隐藏逐行提交信息" : "显示逐行提交信息",
                                    action:#selector(toggleAuthors),keyEquivalent:"")
            toggle.target = self
            result.insertItem(toggle,at:0)
            return result
        }

        @objc private func toggleAuthors() { doc.showAuthors.toggle() }

        @objc private func showBlame(_ item: NSMenuItem) {
            guard let editor else { return }
            let text = editor.string, line = item.tag, root = doc.root
            let relative = String(doc.url.path.dropFirst(root.path == "/" ? 1 : root.path.count+1))
            Task { @MainActor [weak self, weak editor] in
                let result = await Task.detached(priority:.userInitiated) { () -> (String,String?) in
                    do {
                        guard let info = try Repo(root:root).blame(path:relative,line:line,contents:text)
                        else { return ("该行尚未提交。",nil) }
                        return (info.description,info.hash)
                    } catch { return (error.localizedDescription,nil) }
                }.value
                guard let self, let editor, let window = editor.window,
                      editor.string == text, editor === self.editor, window.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = "\(self.doc.url.lastPathComponent) · 第 \(line) 行"
                alert.informativeText = result.0
                if result.1 != nil { alert.addButton(withTitle:"查看提交") }
                alert.addButton(withTitle:"好")
                if await alert.beginSheetModal(for:window) == .alertFirstButtonReturn, let hash = result.1 {
                    self.doc.owner?.show(.commit(hash))
                }
            }
        }
        init(_ doc: Document) { self.doc = doc }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            doc.text = view.string
            (view.enclosingScrollView?.verticalRulerView as? AttributionRuler)?.load(doc,edited:true)
            if !view.hasMarkedText() { paint(view,edited:true) }
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            doc.selection = range
            view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            let text = view.string as NSString
            guard text.length < 200000, range.location <= text.length else { return }
            let prefix = text.substring(to: range.location) as NSString
            let start = prefix.range(of:"\n", options:.backwards).location
            let col = prefix.substring(from:start == NSNotFound ? 0:start+1).count+1
            let line = LineInfo.lineNumber(text,at:range.location)
            DispatchQueue.main.async { [weak self] in
                self?.doc.line = line
                self?.doc.column = col
            }
        }
        private var palette: WorkspaceTheme?
        private var colors = WorkspaceTheme.vscode.colors

        func apply(_ palette: WorkspaceTheme, to view: NSTextView) {
            guard self.palette != palette else { return }
            self.palette = palette
            colors = palette.colors
            view.insertionPointColor = colors.accent
            view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            view.backgroundColor = colors.background
            view.enclosingScrollView?.backgroundColor = colors.background
            view.textColor = colors.text
            view.needsDisplay = true
        }

        // Store token kinds once. Resolve colors only for runs AppKit is drawing.
        private static let syntax = NSAttributedString.Key("ThreadleafSyntax")
        func layoutManager(_ layoutManager: NSLayoutManager,
                           shouldUseTemporaryAttributes attrs: [NSAttributedString.Key:Any],
                           forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                           effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key:Any]? {
            guard let index = attrs[Self.syntax] as? Int else { return attrs }
            var result = attrs
            result.removeValue(forKey:Self.syntax)
            result[.foregroundColor] = colors[keyPath:Self.tokens[index].1]
            return result
        }

        static let tokens: [(NSRegularExpression,KeyPath<EditorColors,NSColor>)] = [
            (#"\b(class|struct|protocol|enum|extension|import|from|public|private|let|var|func|def|return|if|else|for|while|in|try|true|false|null|nil|const|function|async|await|throw|throws|switch|case|guard|self)\b"#, \EditorColors.keyword),
            (#"\b[0-9]+(\.[0-9]+)?\b"#, \EditorColors.number),
            (#""(?:\\.|[^"\\\n])*"|'[^'\n]*'"#, \EditorColors.string),
            (#"(?m)//.*$|^\s*#.*$"#, \EditorColors.comment)
        ].map { (try! NSRegularExpression(pattern:$0.0),$0.1) }
        func paint(_ view:NSTextView,edited:Bool = false) {
            guard let layout = view.layoutManager else { return }
            let string = view.string
            let ns = string as NSString
            guard ns.length < 200000 else { return }
            let range = edited ? ns.lineRange(for:view.selectedRange()):NSRange(location:0,length:ns.length)
            layout.removeTemporaryAttribute(Self.syntax, forCharacterRange:range)
            guard range.length < 100000 else { return }
            for (index,token) in Self.tokens.enumerated() {
                token.0.enumerateMatches(in:string,range:range) { match,_,_ in
                    if let match { layout.addTemporaryAttribute(Self.syntax,value:index,forCharacterRange:match.range) }
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(doc) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let v = scroll.documentView as! NSTextView
        v.isRichText = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.isAutomaticLinkDetectionEnabled = false
        v.usesFindBar = true
        v.allowsUndo = true
        v.isEditable = !locked
        v.textContainerInset = NSSize(width:16,height:15)
        v.font = preferences.options.font
        v.string = doc.text
        v.setSelectedRange(doc.selection)
        v.scrollRangeToVisible(doc.selection)
        doc.view = v
        v.delegate = context.coordinator
        v.layoutManager?.delegate = context.coordinator
        context.coordinator.apply(preferences.options.palette,to:v)
        context.coordinator.paint(v)
        let ruler = AttributionRuler(scroll:scroll,view:v)
        scroll.hasHorizontalRuler = false
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = ruler
        scroll.rulersVisible = true
        ruler.load(doc,head:head)
        v.setAccessibilityLabel("代码编辑区")
        DispatchQueue.main.async {
            if let point = doc.scrollPoint { scroll.contentView.scroll(to:point) }
            if doc.displayMode != .preview && doc.owner?.workspace?.finder == nil { v.window?.makeFirstResponder(v) }
        }
        return scroll
    }
    static func dismantleNSView(_ scroll:NSScrollView,coordinator:Coordinator) {
        if coordinator.doc.view === scroll.documentView { coordinator.doc.scrollPoint = scroll.contentView.bounds.origin }
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        if let view = scroll.documentView as? NSTextView {
            if !view.hasMarkedText(), view.string != doc.text {
                let position = scroll.contentView.bounds.origin
                view.string = doc.text
                view.undoManager?.removeAllActions(withTarget:view)
                view.setSelectedRange(doc.selection)
                scroll.contentView.scroll(to:position)
                context.coordinator.paint(view)
            }
            if !view.hasMarkedText() {
                context.coordinator.apply(preferences.options.palette,to:view)
            }
            view.isEditable = !locked
            let font = preferences.options.font
            if view.font != font {
                view.font = font
                scroll.verticalRulerView?.needsDisplay = true
            }
        }
        if doc.displayMode == .preview, let view = scroll.documentView,
           scroll.window?.firstResponder === view { scroll.window?.makeFirstResponder(nil) }
        (scroll.verticalRulerView as? AttributionRuler)?.load(doc,head:head)
    }
}

struct Tool: View {
    let symbol: String
    let label: String
    let action: () -> Void
    init(_ symbol:String,_ label:String,action:@escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.action = action
    }
    var body: some View {
        Button(action:action) { Image(systemName:symbol).frame(width:21,height:22).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private extension TreeStatus {
    func description(folder: Bool) -> String {
        if kind == .ignored { return "Git 已忽略" }
        if folder { return "包含" + kind.style.title + "的文件" }
        return kind.style.title + (staged ? " · 有暂存内容" : "")
    }
}

private func ignoredURLs(_ urls: [URL], root: URL) -> Set<URL> {
    let prefix = root.path == "/" ? 1 : root.path.count + 1
    let paths = urls.map { String($0.path.dropFirst(prefix)) }
    guard let ignored = try? Repo(root:root).ignoredPaths(paths) else { return [] }
    return Set(zip(paths, urls).compactMap { ignored.contains($0.0) ? $0.1 : nil })
}

private struct StatusMark: View {
    let status: TreeStatus
    let color: Color
    var body: some View {
        HStack(spacing:3) {
            if status.staged { Image(systemName:"checkmark.circle.fill") }
            Text(status.kind.style.code).monospaced()
        }
        .font(.caption.weight(.semibold)).foregroundStyle(color)
        .fixedSize().accessibilityHidden(true)
    }
}

private extension View {
    func fileMenu(_ url: URL, project: Project, folder: Bool = false) -> some View {
        contextMenu {
            if folder {
                Button("新建文件…") { project.create(in:url,folder:false) }
                Button("新建文件夹…") { project.create(in:url,folder:true) }
            }
            Button("重命名…") {
                if let name = askName("重命名“\(url.lastPathComponent)”","重命名") {
                    do { try project.rename(url,to:name) } catch { project.error = error.localizedDescription }
                }
            }
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button(role:.destructive) {
                DispatchQueue.main.async {
                    do {
                        try project.trashFile(url, folder:folder, confirm: {
                            let alert = NSAlert()
                            alert.messageText = folder
                                ? "将文件夹“\(url.lastPathComponent)”及其全部内容移到废纸篓？"
                                : "将“\(url.lastPathComponent)”移到废纸篓？"
                            alert.informativeText = url.path
                            alert.addButton(withTitle:"取消").keyEquivalent = "\r"
                            alert.addButton(withTitle:"移到废纸篓").hasDestructiveAction = true
                            return alert.runModal() == .alertSecondButtonReturn
                        }, move: { try FileManager.default.trashItem(at:$0,resultingItemURL:nil) })
                    } catch { project.error = error.localizedDescription }
                }
            } label: { Label(folder ? "删除文件夹…" : "删除文件…",systemImage:"trash") }
        }
    }
}

struct Tree: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject private var preferences = Preferences.shared
    @State private var ignored = Set<URL>()
    let url: URL
    @ObservedObject var project: Project
    @State private var children = [Entry]()

    var body: some View {
        LazyVStack(alignment:.leading,spacing:1) {
            ForEach(children) { entry in
                let active = project.selected?.id == entry.id && project.preview == nil
                let status = project.fileStatus(entry.url, folder:entry.folder)
                    ?? (ignored.contains(entry.url) ? TreeStatus(kind:.ignored,staged:false) : nil)
                let color = status.map { preferences.options.color($0.kind) }
                let detail = status?.description(folder:entry.folder) ?? ""
                Button {
                    if entry.folder {
                        if !project.expanded.insert(entry.id).inserted { project.expanded.remove(entry.id) }
                    } else { project.navigate(entry.url,temporary:true) }
                } label: {
                    HStack(spacing:5) {
                        Image(systemName:project.expanded.contains(entry.id) ? "chevron.down" : "chevron.right")
                            .font(.system(size:9,weight:.semibold)).opacity(entry.folder ? 1:0).frame(width:9)
                        Image(systemName:entry.folder ? "folder.fill":"doc.text")
                            .foregroundStyle(color ?? (entry.folder ? accent:Color.secondary)).frame(width:16)
                        Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(color ?? Color.primary)
                        Spacer(minLength:0)
                        if let status, let color { StatusMark(status:status,color:color) }
                    }.padding(.horizontal,5).frame(height:25).contentShape(Rectangle())
                     .background(active ? accent.opacity(0.14):Color.clear,in:RoundedRectangle(cornerRadius:5))
                }.buttonStyle(.plain).accessibilityValue(detail)
                 .help(status == nil ? entry.id : entry.id + "\n" + detail)
                 .id(entry.id)
                 .fileMenu(entry.url,project:project,folder:entry.folder)
                if entry.folder && project.expanded.contains(entry.id) {
                    Tree(url:entry.url,project:project).padding(.leading,13)
                }
            }
        }.task(id:project.generation) {
            let folder = url, root = project.root
            let entries = await Task.detached { Entry.children(folder) }.value
            guard !Task.isCancelled else { return }
            children = entries
            let set = await Task.detached { ignoredURLs(entries.map(\.url),root:root) }.value
            if !Task.isCancelled { ignored = set }
        }
    }
}

struct Files: View {
    @ObservedObject private var preferences = Preferences.shared
    @State private var ignored = Set<URL>()
    private struct SearchKey: Equatable { let query: String; let generation: Int }
    @StateObject private var cache = FileIndexCache()
    @State private var displayed: SearchKey?
    private var searchKey: SearchKey { SearchKey(query:p.query,generation:p.fileRevision) }
    @ObservedObject var p: Project
    @State private var matches = [URL]()
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing:7) {
            HStack {
                Text("文件").font(.headline)
                Spacer()
                Tool("folder.badge.plus","新建文件夹") { p.create(in:p.root,folder:true) }
                Tool("doc.badge.plus","新建文件") { p.create() }
                Tool("arrow.clockwise","刷新文件和 Git") { p.filesChanged() }
            }
            TextField("搜索文件名或路径",text:$p.query).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if displayed == searchKey, let file = matches.first { p.navigate(file); p.query = "" } }
                .onExitCommand { p.query = "" }
                .overlay(alignment:.trailing) {
                    if !p.query.isEmpty {
                        Button { p.query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).padding(.trailing,5).accessibilityLabel("清空搜索")
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for:.quickOpen)) { _ in focused = true }
            ScrollViewReader { reader in
            ScrollView {
                if p.query.isEmpty { Tree(url:p.root,project:p) }
                else if displayed != searchKey { ProgressView().controlSize(.small).padding(.top,8) }
                else if matches.isEmpty { Text("未找到文件").foregroundStyle(.secondary).padding(.top,8) }
                else {
                    LazyVStack(alignment:.leading,spacing:6) {
                        ForEach(matches,id:\.self) { url in
                            let status = p.fileStatus(url)
                                ?? (ignored.contains(url) ? TreeStatus(kind:.ignored,staged:false) : nil)
                            let color = status.map { preferences.options.color($0.kind) } ?? Color.primary
                            let detail = status?.description(folder:false) ?? ""
                            Button { p.navigate(url); p.query = "" } label: {
                                VStack(alignment:.leading) {
                                    HStack(spacing:5) {
                                        Text(url.lastPathComponent).foregroundStyle(color)
                                        Spacer(minLength:0)
                                        if let status { StatusMark(status:status,color:color) }
                                    }
                                    Text(String(url.path.dropFirst(p.id.count+1))).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.plain).accessibilityValue(detail)
                             .help(status == nil ? url.path : url.path + "\n" + detail)
                             .fileMenu(url,project:p)
                        }
                    }
                }
            }
            .task(id:p.revealID) {
                guard let id = p.revealID else { return }
                for _ in 0..<4 {
                    do { try await Task.sleep(for:.milliseconds(90)) } catch { return }
                    reader.scrollTo(id,anchor:.center)
                }
                p.revealID = nil
            }
            }
        }.task(id:searchKey) {
            let key = searchKey, root = p.root
            guard !key.query.isEmpty else { displayed = nil; matches = []; return }
            let index = await cache.prepare(root:root,version:key.generation).value
            guard !Task.isCancelled, key == searchKey else { return }
            let worker = Task.detached(priority:.userInitiated) { index.search(key.query) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, key == searchKey else { return }
            ignored = []
            matches = result
            displayed = key
        }.task(id:ColorKey(displayed:displayed,generation:p.generation)) {
            guard let key = displayed, key == searchKey, !matches.isEmpty else { return }
            let result = matches, root = p.root
            do { try await Task.sleep(for:.milliseconds(90)) } catch { return }
            let set = await Task.detached(priority:.utility) { ignoredURLs(result,root:root) }.value
            if !Task.isCancelled, key == searchKey { ignored = set }
        }
    }
    private struct ColorKey: Equatable { let displayed: SearchKey?; let generation: Int }
}
extension Notification.Name { static let quickOpen = Notification.Name("ThreadleafQuickOpen") }

struct CanvasView: View {
    @ObservedObject private var prefs = Preferences.shared
    private var canvasColor: Color { Color(nsColor:prefs.options.palette.colors.background) }
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var p: Project
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                tabs
                if p.preview == nil, let doc = p.selected, doc.previewFormat != nil {
                    Divider().frame(height:18)
                    Picker("显示模式",selection:Binding(get:{ doc.displayMode },set:{ doc.displayMode = $0 })) {
                        Text("源码").tag(DisplayMode.source)
                        Text("分栏").tag(DisplayMode.split)
                        Text("预览").tag(DisplayMode.preview)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
                        .fixedSize().padding(.horizontal,8)
                }
            }.frame(height:36)
            Divider()
            content
        }.background(canvasColor)
    }

    private var tabs: some View {
            ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:0) {
                        ForEach(p.docs) { doc in
                            let active = p.selected === doc && p.preview == nil
                            HStack(spacing:4) {
                                Button { p.navigate(doc.url) } label: {
                                    HStack(spacing:6) {
                                        Image(systemName:doc.dirty ? "circle.fill":"doc.plaintext").font(.caption)
                                            .foregroundStyle(doc.dirty ? Color.orange:Color.secondary)
                                        Text(doc.url.lastPathComponent).lineLimit(1)
                                    }
                                }.buttonStyle(.plain).help(doc.id)
                                Tool("xmark","关闭标签") { p.close(doc) }.font(.caption)
                            }.padding(.leading,11).padding(.trailing,4).frame(height:36)
                             .background(active ? canvasColor:Color.clear)
                             .overlay(alignment:.bottom) { if active { accent.frame(height:2) } }.id(doc.id)
                            Divider()
                        }
                    }
                }.onChange(of:p.selected?.id) { _,id in if let id { reader.scrollTo(id) } }
            }
    }

    @ViewBuilder private var content: some View {
            if let (name,patch) = p.preview {
                HStack {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Tool("xmark","关闭差异") { p.preview = nil }
                }.padding(.horizontal,12).frame(height:32)
                if let target = p.review { ReviewPane(p:p,target:target).id(target) } else { PatchView(patch:patch).id(patch) }
            } else if let doc = p.selected {
                if doc.external { ConflictBar(doc:doc,p:p) }
                if !p.notice.isEmpty { Text(p.notice).font(.caption).foregroundStyle(.orange) }
                DocumentPane(doc:doc,locked:p.changingFiles,head:p.state.head).id(ObjectIdentifier(doc))
                Divider()
                DocumentStatus(doc:doc,p:p)
            } else {
                VStack(spacing:14) {
                    Image(systemName:"doc.text").font(.system(size:36)).foregroundStyle(.tertiary)
                    Text(p.name).font(.title3).foregroundStyle(.secondary)
                    Button("新建文件") { p.create() }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
    }
}

struct DocumentStatus: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var doc:Document
    @ObservedObject var p:Project
    var body:some View {
                HStack {
                    Text(String(doc.id.dropFirst(p.id.count+1))).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if doc.displayMode != .preview, doc.text.utf8.count < 200000 { Text("行 \(doc.line)   列 \(doc.column)") }
                    Tool("plus.forwardslash.minus","查看工作区差异") { p.show(.diff(doc.relative,false)) }
                    Menu {
                        Button("在文件树中定位") { p.reveal(doc) }
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([doc.url]) }
                        Button("复制相对路径") { copyText(doc.relative) }
                        Button("复制位置") { copyText(doc.reference(project:p.workspace?.label(p) ?? p.name,includeText:false)) }
                        Button("复制选区引用") { copyText(doc.reference(project:p.workspace?.label(p) ?? p.name,includeText:true)) }
                    } label: { Image(systemName:"doc.on.doc") }.menuStyle(.borderlessButton).fixedSize().help("复制代码位置")
                    if doc.displayMode != .preview {
                        Tool("person.text.rectangle",doc.showAuthors ? "隐藏逐行提交信息" : "显示逐行提交信息") {
                            doc.showAuthors.toggle()
                        }.foregroundStyle(doc.showAuthors ? accent:Color.secondary)
                    }
                    Tool("square.and.arrow.down","保存") { p.saveInBackground(doc) }.disabled(p.changingFiles)
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).frame(height:28)
    }
}

struct PatchView: View {
    @ObservedObject private var preferences = Preferences.shared
    let patch: String
    var body: some View {
        let lines = patch.split(separator:"\n",omittingEmptySubsequences:false)
        ScrollView([.horizontal,.vertical]) {
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(lines.indices,id:\.self) { i in
                    let line = lines[i]
                    let color: Color = line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : line.hasPrefix("@@") ? .blue : .primary
                    Text(line.isEmpty ? " " : String(line)).fixedSize().foregroundStyle(color)
                        .padding(.horizontal,12).frame(minHeight:20).frame(maxWidth:.infinity,alignment:.leading)
                        .background(color.opacity(color == .primary ? 0:0.07))
                }
            }.font(Font(preferences.options.font)).textSelection(.enabled).padding(.vertical,10)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
