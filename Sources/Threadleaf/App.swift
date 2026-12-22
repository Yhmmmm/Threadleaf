import SwiftUI
import AppKit

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let workspace = Workspace()
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named:.aqua)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1200,height:760),
                              styleMask:[.titled,.resizable,.closable,.miniaturizable],
                              backing:.buffered,defer:false)
        window.title = "Threadleaf"
        for side in [NSLayoutConstraint.Attribute.left, .right] {
            let controls = NSTitlebarAccessoryViewController()
            controls.layoutAttribute = side
            let buttons = NSHostingView(rootView:ColumnButtons(left:side == .left))
            buttons.frame.size = buttons.fittingSize
            controls.view = buttons
            window.addTitlebarAccessoryViewController(controls)
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView:RootView(w:workspace))
        window.minSize = NSSize(width:930,height:550)
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps:true)
    }
    func application(_ application:NSApplication, open urls:[URL]) { workspace.add(urls) }
    func applicationDidBecomeActive(_ notification:Notification) { workspace.current?.checkOpenFiles() }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard workspace.canClose(workspace.projects) else { return .terminateCancel }
        workspace.projects.forEach { $0.persist() }
        return .terminateNow
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool { NSApp.terminate(nil); return false }
}

@main
struct ThreadleafApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Settings { PreferencesView() }.commands {
            CommandGroup(replacing:.newItem) {
                Button("添加项目…") { delegate.workspace.choose() }.keyboardShortcut("o")
                Button("新建文件…") { delegate.workspace.current?.create() }.keyboardShortcut("n")
                Button("快速打开…") { delegate.workspace.present(.files) }.keyboardShortcut("p")
                Button("搜索内容…") { delegate.workspace.present(.text) }.keyboardShortcut("f",modifiers:[.command,.shift])
                Button("切换项目…") { delegate.workspace.present(.projects) }.keyboardShortcut("p",modifiers:[.command,.shift])
                Button("后退") { delegate.workspace.travel(true) }.keyboardShortcut("[")
                Button("前进") { delegate.workspace.travel(false) }.keyboardShortcut("]")
                Button("保存") {
                    if let p = delegate.workspace.current, let doc = p.selected, p.preview == nil, !p.changingFiles { p.saveInBackground(doc) }
                }.keyboardShortcut("s")
                Button("关闭标签") {
                    if delegate.workspace.finder != nil { delegate.workspace.dismissFinder(); return }
                    if let p = delegate.workspace.current {
                        if p.preview != nil { p.preview = nil }
                        else if let doc = p.selected { p.close(doc) }
                    }
                }.keyboardShortcut("w")
            }
            CommandGroup(after:.textEditing) {
                Button("查找…") {
                    let command = NSMenuItem()
                    command.tag = NSTextFinder.Action.showFindInterface.rawValue
                    NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)),to:nil,from:command)
                }.keyboardShortcut("f")
            }
        }
    }
}

struct ColumnButtons: View {
    let left: Bool
    @AppStorage("showLeft") private var projects = true
    @AppStorage("showFiles") private var files = true
    @AppStorage("showGit") private var git = true
    var body: some View {
        HStack(spacing:9) {
            if left {
                Tool("sidebar.left","显示或隐藏项目栏") { projects.toggle() }
                    .foregroundStyle(projects ? Color.primary : .secondary)
                Tool("list.bullet.indent","显示或隐藏文件栏") { files.toggle() }
                    .foregroundStyle(files ? Color.primary : .secondary)
            } else {
                Tool("sidebar.right","显示或隐藏 Git") { git.toggle() }
                    .foregroundStyle(git ? Color.primary : .secondary)
            }
        }.padding(.horizontal,10).frame(height:26)
    }
}

struct RootView: View {
    @ObservedObject private var prefs = Preferences.shared
    private var accent: Color { Color(nsColor:prefs.options.palette.colors.accent) }
    @ObservedObject var w: Workspace
    @AppStorage("showLeft") var showLeft = true
    @AppStorage("showFiles") var showFiles = true
    @AppStorage("showGit") var showGit = true
    @AppStorage("sidebarWidth") var projects = 220.0
    @AppStorage("fileColumnWidth") var files = 240.0
    @AppStorage("gitWidth") var right = 300.0

    var body: some View {
        GeometryReader { geometry in
            let layout = PanelSize(width:geometry.size.width,
                projects:showLeft ? projects:nil,
                files:showFiles && w.current != nil ? files:nil,
                git:showGit && w.current != nil ? right:nil)
            HStack(spacing:0) {
                if layout.projects > 0 {
                    ProjectList(w:w).padding(9).frame(width:layout.projects)
                        .frame(maxHeight:.infinity,alignment:.top).background(.regularMaterial)
                    Grip(vertical:true,label:"项目栏宽度",value:layout.projects) {
                        if let width = layout.resized($0,for:.projects) { projects = width }
                    }
                }
                if let p = w.current {
                    if layout.files > 0 {
                        Files(p:p).id(p.id).padding(9).frame(width:layout.files)
                            .frame(maxHeight:.infinity,alignment:.top)
                            .background(Color(nsColor:.controlBackgroundColor))
                        Grip(vertical:true,label:"文件栏宽度",value:layout.files) {
                            if let width = layout.resized($0,for:.files) { files = width }
                        }
                    }
                    ProjectView(p:p).id(p.id)
                    if layout.git > 0 {
                        Grip(vertical:true,label:"Git 栏宽度",value:layout.git,direction:-1) {
                            if let width = layout.resized($0,for:.git) { right = width }
                        }
                        GitPanel(p:p).id(p.id).frame(width:layout.git)
                    }
                } else {
                    VStack(spacing:16) {
                        Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:88,height:88)
                        Text("Threadleaf").font(.title2.bold())
                        Button { w.choose() } label: { Label("添加项目",systemImage:"folder.badge.plus") }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
        }.frame(minWidth:930,minHeight:480)
        .overlay(alignment:.top) { if let mode = w.finder { FinderPanel(w:w).id(mode).padding(.top,44) } }
        .environment(\.workspaceAccent,accent)
        .tint(accent)
    }
}

struct ProjectRow: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var w: Workspace
    @ObservedObject var p: Project
    var body: some View {
        HStack {
            Image(systemName:"folder.fill").foregroundStyle(accent)
            Text(w.label(p)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:0)
            if p.docs.contains(where:\.dirty) { Image(systemName:"circle.fill").font(.system(size:7)).foregroundStyle(.orange) }
            if p.unavailable || !p.state.error.isEmpty || p.generation == 0 { Text("?").foregroundStyle(.secondary) }
            else if p.state.changes.contains(where: \.conflict) { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange) }
            else if !p.state.changes.isEmpty { Text(String(Set(p.state.changes.map(\.path)).count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if p.error != nil { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange) }
        }.padding(.horizontal,8).frame(height:30)
            .background(w.current === p ? accent.opacity(0.17):Color.clear,in:RoundedRectangle(cornerRadius:6))
            .accessibilityHidden(true)
            .overlay { ProjectControl(workspace:w,project:p) }
    }
}

struct ProjectView: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var p: Project
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Tool("chevron.left","后退") { p.workspace?.travel(true) }
                Tool("chevron.right","前进") { p.workspace?.travel(false) }
                Tool("folder","切换项目") { p.workspace?.present(.projects) }
                Tool("magnifyingglass","快速打开") { p.workspace?.present(.files) }
                Tool("text.magnifyingglass","搜索内容") { p.workspace?.present(.text) }
                Text(p.id).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                if !p.state.branch.isEmpty {
                    Label(p.state.branch,systemImage:"arrow.triangle.branch").lineLimit(1).foregroundStyle(accent)
                }
            }.padding(.horizontal,12).frame(height:35)
            Divider()
            HStack(spacing:0) {
                if p.unavailable {
                    VStack { Text("目录不可用或无权访问")
                        Button("重试") { p.activate() }
                        Button("重新定位…") { p.relocate() }
                        Button("从列表移除") { p.workspace?.remove(p) }
                    }.frame(maxWidth:.infinity)
                } else { CanvasView(p:p).frame(minWidth:PanelSize.minimumEditor,maxWidth:.infinity,maxHeight:.infinity) }

            }
        }.alert("操作未完成",isPresented:Binding(get:{p.error != nil},set:{ if !$0 { p.error = nil }})) {
            Button("好") { p.error = nil }
        } message: { Text(p.error ?? "") }
    }
}
