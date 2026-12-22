import SwiftUI

struct PanelSize {
    enum Column: Int { case projects, files, git }
    static let divider: CGFloat = 7
    static let minimumEditor: CGFloat = 330
    private let minimum: [CGFloat]
    private let widths: [CGFloat]
    let editor: CGFloat
    var projects: CGFloat { widths[0] }
    var files: CGFloat { widths[1] }
    var git: CGFloat { widths[2] }

    init(width: CGFloat, projects: CGFloat? = 220, files: CGFloat? = 240, git: CGFloat? = 300) {
        let preferred = [projects, files, git]
        let limits: [CGFloat] = [146, 162, 266]
        let minimum = preferred.indices.map { preferred[$0] == nil ? 0 : limits[$0] }
        let dividers = CGFloat(preferred.compactMap { $0 }.count) * Self.divider
        var available = max(0, width - dividers - Self.minimumEditor - minimum.reduce(0,+))
        var actual = minimum
        // Compress only the rendered widths. Never persist a window's temporary constraints.
        for index in preferred.indices {
            guard let value = preferred[index] else { continue }
            let extra = min(available, max(0,value - minimum[index]))
            actual[index] += extra
            available -= extra
        }
        self.minimum = minimum
        widths = actual
        editor = width - dividers - actual.reduce(0,+)
    }

    func resized(_ proposed: CGFloat, for column: Column) -> CGFloat? {
        let i = column.rawValue
        guard minimum[i] > 0 else { return nil }
        let width = max(minimum[i],min(proposed,widths[i]+editor-Self.minimumEditor))
        // A blocked drag must not replace a saved preference with a compressed width.
        return width == widths[i] ? nil : width
    }
}

struct Grip: View {
    @Environment(\.workspaceAccent) private var accent
    let vertical: Bool
    let label: String
    let value: CGFloat
    var direction: CGFloat = 1
    let resize: (CGFloat) -> Void
    @State private var start: CGFloat?
    @State private var hovering = false
    var body: some View {
        ZStack {
            Color.clear
            Rectangle().fill(hovering || start != nil ? accent : Color(nsColor:.separatorColor))
                .frame(width:vertical ? 1:nil,height:vertical ? nil:1)
            Capsule().fill(hovering ? accent:Color.secondary.opacity(0.4))
                .frame(width:vertical ? 3:26,height:vertical ? 26:3)
        }
        .frame(width:vertical ? PanelSize.divider:nil,height:vertical ? nil:PanelSize.divider)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() }
            else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
            .onChanged { event in
                let origin = start ?? value
                start = origin
                let change = vertical ? event.translation.width:event.translation.height
                resize(origin + direction*change)
            }.onEnded { _ in start = nil })
        .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(Int(value))")
        .accessibilityAdjustableAction { action in resize(value + (action == .increment ? 10 : -10)) }
    }
}

private struct GroupFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct ProjectList: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var w: Workspace
    @State private var frames: [String:CGRect] = [:]
    @State private var drag: (name:String, point:CGPoint)?
    @State private var escapeMonitor: Any?
    @State private var cancelled = false
    @GestureState private var tracking = false
    @Namespace private var viewport

    var body: some View {
        VStack(spacing:6) {
            HStack {
                Text("项目").font(.headline)
                Spacer()
                Tool("folder.badge.plus","新建分组") { w.editGroup() }
                Tool("plus","添加项目") { w.choose() }
            }
            GeometryReader { box in
                ScrollView {
                    VStack(alignment:.leading,spacing:3) {
                        ForEach(w.groups.names,id:\.self) { name in
                            section(name, size:box.size)
                                .background(GeometryReader { row in
                                    Color.clear.preference(key:GroupFrames.self,
                                        value:[name:row.frame(in:.named(viewport))])
                                })
                        }
                        if !w.groups.names.isEmpty {
                            Text("未分组").font(.caption).foregroundStyle(.secondary).padding(5)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .accessibilityHidden(true)
                                .overlay { GroupDropControl(workspace:w,name:nil) }
                        }
                        ForEach(w.projects.filter { w.groups.assignments[$0.id] == nil }) { p in
                            ProjectRow(w:w,p:p)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,3)
                }
                .coordinateSpace(name:viewport)
                .onPreferenceChange(GroupFrames.self) { frames = $0 }
                .overlay(alignment:.topLeading) {
                    if let drag, let slot = insertion(drag.point,in:box.size) {
                        ZStack(alignment:.topLeading) {
                            Rectangle().fill(accent).frame(height:2)
                                .overlay(alignment:.trailing) { Circle().fill(accent).frame(width:7,height:7) }
                                .offset(y:slot.y-1)
                            HStack(spacing:5) {
                                dots
                                Text(drag.name).lineLimit(1).fontWeight(.medium)
                                Text("\(w.projects.filter { w.groups.assignments[$0.id] == drag.name }.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.horizontal,8).frame(height:29)
                            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))
                            .shadow(color:.black.opacity(0.18),radius:4,y:2)
                            .offset(x:12,y:max(0,min(box.size.height-29,drag.point.y-15)))
                        }.allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            HStack {
                SettingsLink { Image(systemName:"gearshape").frame(width:22,height:22) }
                    .buttonStyle(.plain).help("设置").accessibilityLabel("设置")
                Spacer()
            }
        }
        .onChange(of:tracking) { if !tracking { endDrag() } }
        .onDisappear { endDrag() }
    }

    private var dots: some View {
        VStack(spacing:2) {
            ForEach(0..<3,id:\.self) { _ in
                HStack(spacing:2) { Circle().frame(width:2.5,height:2.5); Circle().frame(width:2.5,height:2.5) }
            }
        }.foregroundStyle(.secondary)
    }

    private func section(_ name:String, size:CGSize) -> some View {
        let members = w.projects.filter { w.groups.assignments[$0.id] == name }
        let folded = w.groups.collapsed.contains(name)
        return VStack(spacing:2) {
            HStack(spacing:4) {
                dots.frame(width:18,height:28).contentShape(Rectangle())
                    .help("拖动调整分组顺序").accessibilityLabel("调整\(name)的位置")
                    .gesture(DragGesture(minimumDistance:4,coordinateSpace:.named(viewport))
                        .updating($tracking) { _,active,_ in active = true }
                        .onChanged { value in
                            guard !cancelled else { return }
                            if escapeMonitor == nil {
                                escapeMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
                                    guard event.keyCode == 53 else { return event }
                                    cancelled = true
                                    drag = nil
                                    return nil
                                }
                            }
                            drag = (name,value.location)
                        }
                        .onEnded { value in
                            defer { endDrag() }
                            guard !cancelled, drag?.name == name, let slot = insertion(value.location,in:size) else { return }
                            w.groups.reorder(name,before:slot.before)
                        })
                HStack(spacing:5) {
                    Image(systemName:folded ? "chevron.right":"chevron.down").font(.caption).frame(width:10)
                    Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text("\(members.count)").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength:0)
                }.frame(height:28).accessibilityHidden(true)
                    .overlay { GroupDropControl(workspace:w,name:name) }
                Menu { actions(name) } label: { Image(systemName:"ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("管理分组")
            }.contextMenu { actions(name) }
            if !folded {
                ForEach(members) { p in ProjectRow(w:w,p:p).padding(.leading,12) }
            }
        }.opacity(drag?.name == name ? 0.48:1)
    }

    @ViewBuilder private func actions(_ name:String) -> some View {
        if let index = w.groups.names.firstIndex(of:name) {
            Button("上移分组") {
                let names = w.groups.names
                if let i = names.firstIndex(of:name), i > 0 { w.groups.reorder(name,before:names[i-1]) }
            }.disabled(index == 0)
            Button("下移分组") {
                let names = w.groups.names
                if let i = names.firstIndex(of:name), i+1 < names.count {
                    w.groups.reorder(name,before:i+2 < names.count ? names[i+2] : nil)
                }
            }.disabled(index+1 == w.groups.names.count)
            Divider()
        }
        Button("重命名分组…") { w.editGroup(name) }
        Button("解散分组") { w.groups.remove(name) }
    }

    // An expanded group and its members form a single drop target.
    private func insertion(_ point:CGPoint, in size:CGSize) -> (before:String?,y:CGFloat)? {
        guard CGRect(origin:.zero,size:size).contains(point) else { return nil }
        var bottom: CGFloat = 0
        for name in w.groups.names {
            guard let frame = frames[name] else { return nil }
            if point.y < frame.midY { return (name,frame.minY-1) }
            bottom = frame.maxY
        }
        return (nil,bottom+1)
    }

    private func endDrag() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        cancelled = false
        drag = nil
    }
}
