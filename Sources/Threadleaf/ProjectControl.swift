import SwiftUI
import AppKit

// Keep menu tracking out of the SwiftUI focus tree while Git refreshes project rows.
struct ProjectControl: NSViewRepresentable {
    let workspace: Workspace
    let project: Project

    func makeNSView(context: Context) -> ProjectButton {
        let button = ProjectButton(frame:.zero)
        button.isBordered = false
        button.title = ""
        button.target = button
        button.action = #selector(ProjectButton.selectProject)
        return button
    }

    func updateNSView(_ button: ProjectButton, context: Context) {
        button.workspace = workspace
        button.project = project
        button.toolTip = project.id
        button.setAccessibilityLabel(project.name)
        button.setAccessibilityHelp(project.id)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProjectButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

class ProjectDropButton: NSButton {
    weak var workspace: Workspace?
    var destinationGroup: String?
    var anchor: Project? { nil }
    fileprivate var indicator: NSRect? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let indicator else { return }
        NSColor.systemTeal.withAlphaComponent(anchor == nil ? 0.24 : 1).setFill()
        NSBezierPath(roundedRect:indicator,xRadius:4,yRadius:4).fill()
    }

    fileprivate func insertAfter(_ point: NSPoint) -> Bool {
        let y = convert(point,from:nil).y
        return isFlipped ? y >= bounds.midY : y < bounds.midY
    }

    fileprivate func highlightDrop(at point: NSPoint) {
        if anchor == nil { indicator = bounds }
        else {
            let y = insertAfter(point) == isFlipped ? bounds.maxY - 2 : bounds.minY
            indicator = NSRect(x:0,y:y,width:bounds.width,height:2)
        }
    }

    @objc func toggleGroup() {
        if let destinationGroup { workspace?.groups.toggle(destinationGroup) }
    }
}

struct GroupDropControl: NSViewRepresentable {
    let workspace: Workspace
    let name: String?
    func makeNSView(context: Context) -> ProjectDropButton {
        let button = ProjectDropButton(frame:.zero)
        button.isBordered = false
        button.title = ""
        button.target = button
        button.action = #selector(ProjectDropButton.toggleGroup)
        return button
    }
    func updateNSView(_ button: ProjectDropButton, context: Context) {
        button.workspace = workspace
        button.destinationGroup = name
        button.setAccessibilityLabel(name ?? "未分组")
        button.setAccessibilityRole(name == nil ? .staticText : .button)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProjectDropButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class ProjectButton: ProjectDropButton {
    weak var project: Project?
    override var anchor: Project? { project }
    private var press: NSPoint?
    private weak var dropTarget: ProjectDropButton?
    private var escapeMonitor: Any?

    private func finishTracking() {
        press = nil
        dropTarget?.indicator = nil
        dropTarget = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        alphaValue = 1
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        finishTracking()
        super.viewWillMove(toWindow:newWindow)
    }

    private func target(at point: NSPoint) -> ProjectDropButton? {
        guard let content = window?.contentView,
              let target = content.hitTest(point) as? ProjectDropButton,
              target !== self, target.workspace === workspace,
              !(target is ProjectButton && target.anchor == nil) else { return nil }
        return target
    }

    @objc func selectProject() {
        guard let project, let workspace, workspace.projects.contains(where:{ $0 === project }) else { return }
        workspace.select(project)
    }

    private enum Command {
        case move(String?), create, reveal, remove
    }

    private final class Item: NSMenuItem {
        let command: Command
        init(_ name: String, command: Command, target: ProjectButton) {
            self.command = command
            super.init(title:name,action:#selector(ProjectButton.choose(_:)),keyEquivalent:"")
            self.target = target
        }
        required init(coder: NSCoder) { fatalError("programmatic menu") }
    }

    // Only record the choice inside AppKit's tracking loop. The row can disappear on move.
    private var selection: Command?
    @objc private func choose(_ item: NSMenuItem) {
        selection = (item as? Item)?.command
    }

    override func rightMouseDown(with event: NSEvent) {
        showMenu(at:convert(event.locationInWindow,from:nil))
    }

    override func mouseDown(with event: NSEvent) {
        finishTracking()
        if event.modifierFlags.contains(.control) { rightMouseDown(with:event); return }
        press = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        defer { finishTracking() }
        let point = event.locationInWindow
        if escapeMonitor == nil {
            if bounds.contains(convert(point,from:nil)) {
                window?.makeFirstResponder(self)
                selectProject()
            }
            return
        }
        guard let workspace, let project, let target = target(at:point) else { return }
        let anchor = target.anchor
        let group = anchor.flatMap { workspace.groups.assignments[$0.id] } ?? target.destinationGroup
        workspace.dropProject(project,to:group,relativeTo:anchor,after:target.insertAfter(point))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = event.locationInWindow
        if escapeMonitor == nil {
            guard hypot(point.x-press.x,point.y-press.y) >= 4 else { return }
            alphaValue = 0.45
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] key in
                guard key.keyCode == 53 else { return key }
                self?.finishTracking()
                return nil
            }
        }
        autoscroll(with:event)
        dropTarget?.indicator = nil
        dropTarget = target(at:point)
        dropTarget?.highlightDrop(at:point)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 109 && event.modifierFlags.contains(.shift) {
            if !event.isARepeat { showMenu(at:NSPoint(x:bounds.midX,y:bounds.midY)) }
        } else { super.keyDown(with:event) }
    }

    override func accessibilityPerformShowMenu() -> Bool {
        showMenu(at:NSPoint(x:bounds.midX,y:bounds.midY))
        return true
    }

    private func showMenu(at point: NSPoint) {
        guard let project, let workspace else { return }
        let groups = workspace.groups
        let current = groups.assignments[project.id]
        let menu = NSMenu()
        menu.autoenablesItems = false
        let destinations = NSMenu(title:"移到分组")
        destinations.autoenablesItems = false
        for name in groups.names.map(Optional.some) + [nil] {
            let item = Item(name ?? "未分组",command:.move(name),target:self)
            item.isEnabled = current != name
            item.state = current == name ? .on : .off
            destinations.addItem(item)
        }
        destinations.addItem(.separator())
        destinations.addItem(Item("新建分组…",command:.create,target:self))
        menu.addItem(withTitle:"移到分组",action:nil,keyEquivalent:"").submenu = destinations
        menu.addItem(.separator())
        menu.addItem(Item("在访达中显示",command:.reveal,target:self))
        menu.addItem(Item("移出项目列表",command:.remove,target:self))

        selection = nil
        menu.popUp(positioning:nil,at:point,in:self)
        guard let choice = selection else { return }
        selection = nil
        DispatchQueue.main.async {
            guard workspace.projects.contains(where:{ $0 === project }) else { return }
            switch choice {
            case .move(let destination): workspace.moveProject(project,to:destination)
            case .create: workspace.editGroup(moving:project)
            case .reveal: NSWorkspace.shared.activateFileViewerSelecting([project.root])
            case .remove: workspace.remove(project)
            }
        }
    }
}
