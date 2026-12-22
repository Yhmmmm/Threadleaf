import Combine
import Foundation
import XCTest
@testable import Threadleaf

final class DropTests: XCTestCase {
    @MainActor func testReordersBeforeAndAfterAnchorWithinGroup() async throws {
        let workspace = Workspace(defaults: try makeDefaults())
        let first = Project(URL(fileURLWithPath: "/projects/first"))
        let anchor = Project(URL(fileURLWithPath: "/projects/anchor"))
        let last = Project(URL(fileURLWithPath: "/projects/last"))
        workspace.projects = [first, anchor, last]
        try workspace.groups.create("Target")
        for project in workspace.projects { workspace.groups.move(project.id, to: "Target") }
        let groups = workspace.groups

        XCTAssertTrue(workspace.dropProject(last, to: "Target", relativeTo: anchor, after: false))
        XCTAssertEqual(workspace.projects.map(\.id), [first.id, last.id, anchor.id])

        XCTAssertTrue(workspace.dropProject(first, to: "Target", relativeTo: anchor, after: true))
        XCTAssertEqual(workspace.projects.map(\.id), [last.id, anchor.id, first.id])
        XCTAssertEqual(workspace.defaults.stringArray(forKey: "roots"), [last.id, anchor.id, first.id])
        XCTAssertFalse(workspace.dropProject(first, to: "Target", relativeTo: anchor, after: true))
        XCTAssertEqual(workspace.groups, groups)
    }

    @MainActor func testUnanchoredDropAppendsToGroupAndUngroupedTails() async throws {
        let workspace = Workspace(defaults: try makeDefaults())
        let moved = Project(URL(fileURLWithPath: "/projects/moved"))
        let peer = Project(URL(fileURLWithPath: "/projects/peer"))
        let ungrouped = Project(URL(fileURLWithPath: "/projects/ungrouped"))
        workspace.projects = [moved, peer, ungrouped]
        try workspace.groups.create("Target")
        workspace.groups.move(moved.id, to: "Target")
        workspace.groups.move(peer.id, to: "Target")

        XCTAssertTrue(workspace.dropProject(moved, to: "Target", relativeTo: nil, after: false))
        let groupedRoots = [peer.id, moved.id, ungrouped.id]
        XCTAssertEqual(workspace.projects.map(\.id), groupedRoots)

        XCTAssertFalse(workspace.dropProject(moved, to: "Target", relativeTo: nil, after: true))
        XCTAssertEqual(workspace.projects.map(\.id), groupedRoots)

        XCTAssertTrue(workspace.dropProject(moved, to: nil, relativeTo: nil, after: false))
        XCTAssertEqual(workspace.groups.assignments, [peer.id: "Target"])
        XCTAssertEqual(workspace.projects.map(\.id), [peer.id, ungrouped.id, moved.id])
        XCTAssertFalse(workspace.dropProject(moved, to: nil, relativeTo: nil, after: true))

        XCTAssertTrue(workspace.dropProject(moved, to: nil, relativeTo: ungrouped, after: false))
        XCTAssertEqual(workspace.projects.map(\.id), groupedRoots)
    }

    @MainActor func testRejectsInvalidDropsWithoutChangingState() async throws {
        let defaults = try makeDefaults()
        let workspace = Workspace(defaults: defaults)
        let source = Project(URL(fileURLWithPath: "/projects/source"))
        let anchor = Project(URL(fileURLWithPath: "/projects/anchor"))
        workspace.projects = [source, anchor]
        try workspace.groups.create("Target")
        workspace.groups.move(anchor.id, to: "Target")
        workspace.groups.toggle("Target")
        let groups = workspace.groups
        let savedGroups = try XCTUnwrap(defaults.data(forKey: "groups"))

        XCTAssertFalse(workspace.dropProject(Project(source.root), to: "Target", relativeTo: anchor, after: true))
        XCTAssertFalse(workspace.dropProject(source, to: "Target", relativeTo: Project(anchor.root), after: true))
        XCTAssertFalse(workspace.dropProject(source, to: "Missing", relativeTo: nil, after: true))
        XCTAssertFalse(workspace.dropProject(source, to: nil, relativeTo: source, after: true))
        XCTAssertFalse(workspace.dropProject(source, to: nil, relativeTo: anchor, after: false))

        XCTAssertEqual(workspace.projects.map(ObjectIdentifier.init), [ObjectIdentifier(source), ObjectIdentifier(anchor)])
        XCTAssertEqual(workspace.groups, groups)
        XCTAssertEqual(defaults.data(forKey: "groups"), savedGroups)
        XCTAssertNil(defaults.object(forKey: "roots"))
    }

    @MainActor func testCrossGroupDropRestoresOrderAssignmentAndExpansion() async throws {
        let defaults = try makeDefaults()
        let workspace = Workspace(defaults: defaults)
        let source = Project(try makeDirectory())
        let anchor = Project(try makeDirectory())
        workspace.projects = [source, anchor]
        for name in ["Source", "Target"] {
            try workspace.groups.create(name)
            workspace.groups.toggle(name)
        }
        workspace.groups.move(source.id, to: "Source")
        workspace.groups.move(anchor.id, to: "Target")

        XCTAssertTrue(workspace.dropProject(source, to: "Target", relativeTo: anchor, after: true))
        let expectedRoots = [anchor.id, source.id]
        XCTAssertEqual(defaults.stringArray(forKey: "roots"), expectedRoots)

        let restored = Workspace(defaults: defaults)
        XCTAssertEqual(restored.projects.map(\.id), expectedRoots)
        XCTAssertEqual(restored.groups.assignments, [source.id: "Target", anchor.id: "Target"])
        XCTAssertEqual(restored.groups.collapsed, ["Source"])
    }

    @MainActor func testDropPreservesCurrentProjectAndUnsavedDraft() async throws {
        let defaults = try makeDefaults()
        let workspace = Workspace(defaults: defaults)
        let current = Project(try makeDirectory())
        let moved = Project(URL(fileURLWithPath: "/projects/moved"))
        let file = current.root.appendingPathComponent("draft.txt")
        let original = Data("Original text".utf8)
        try original.write(to: file)
        current.open(file)
        let draft = try XCTUnwrap(current.selected)
        draft.text = "Unsaved text"
        workspace.projects = [current, moved]
        workspace.current = current
        defaults.set(current.id, forKey: "active")
        try workspace.groups.create("Target")
        let generations = workspace.projects.map(\.generation)
        var currentChanges = 0
        let subscription = workspace.$current.dropFirst().sink { _ in currentChanges += 1 }
        defer { subscription.cancel() }

        XCTAssertTrue(workspace.dropProject(moved, to: "Target", relativeTo: nil, after: false))

        XCTAssertTrue(workspace.current === current)
        XCTAssertEqual(currentChanges, 0)
        XCTAssertEqual(defaults.string(forKey: "active"), current.id)
        XCTAssertEqual([current.generation, moved.generation], generations)
        XCTAssertTrue(current.selected === draft)
        XCTAssertEqual(current.docs.count, 1)
        XCTAssertTrue(current.docs.first === draft)
        XCTAssertEqual(draft.text, "Unsaved text")
        XCTAssertTrue(draft.dirty)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeDirectory() throws -> URL {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try files.removeItem(at: root) }
        return root
    }
}
