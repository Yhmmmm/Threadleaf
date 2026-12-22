import Combine
import Foundation
import XCTest
@testable import Threadleaf

final class ProjectMoveTests: XCTestCase {
    @MainActor func testMovePublishesAssignmentAndExpansionTogether() async throws {
        let workspace = Workspace(defaults: try makeDefaults())
        let project = Project(URL(fileURLWithPath: "/projects/app"))
        let peer = Project(URL(fileURLWithPath: "/projects/peer"))
        workspace.projects = [project, peer]
        var initial = ProjectGroups()
        try initial.create("Source")
        try initial.create("Target")
        initial.move(project.id, to: "Source")
        initial.move(peer.id, to: "Source")
        initial.toggle("Source")
        initial.toggle("Target")
        workspace.groups = initial

        var publications = [ProjectGroups]()
        let subscription = workspace.$groups.dropFirst().sink { publications.append($0) }
        defer { subscription.cancel() }

        workspace.moveProject(project, to: "Target")

        var expected = initial
        expected.assignments[project.id] = "Target"
        expected.collapsed = ["Source"]
        XCTAssertEqual(workspace.groups, expected)
        XCTAssertEqual(publications, [expected])

        workspace.moveProject(project, to: nil)

        let grouped = expected
        expected.assignments.removeValue(forKey: project.id)
        XCTAssertEqual(workspace.groups, expected)
        XCTAssertEqual(publications, [grouped, expected])
    }

    @MainActor func testStaleProjectMissingGroupAndSameGroupDoNotPublish() async throws {
        let workspace = Workspace(defaults: try makeDefaults())
        let root = URL(fileURLWithPath: "/projects/app")
        let staleProject = Project(root)
        let replacement = Project(root)
        let ungrouped = Project(URL(fileURLWithPath: "/projects/ungrouped"))
        workspace.projects = [replacement, ungrouped]
        var initial = ProjectGroups()
        try initial.create("Source")
        try initial.create("Target")
        initial.move(replacement.id, to: "Source")
        initial.toggle("Source")
        initial.toggle("Target")
        workspace.groups = initial
        let saved = try XCTUnwrap(workspace.defaults.data(forKey: "groups"))

        var publications = [ProjectGroups]()
        let subscription = workspace.$groups.dropFirst().sink { publications.append($0) }
        defer { subscription.cancel() }

        workspace.moveProject(staleProject, to: "Target")
        workspace.moveProject(replacement, to: "Missing")
        workspace.moveProject(replacement, to: "Source")
        workspace.moveProject(ungrouped, to: nil)

        XCTAssertEqual(workspace.groups, initial)
        XCTAssertTrue(publications.isEmpty)
        XCTAssertEqual(workspace.defaults.data(forKey: "groups"), saved)
    }

    @MainActor func testMovingAnotherProjectPreservesCurrentProjectAndDraft() async throws {
        let workspace = Workspace(defaults: try makeDefaults())
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let file = root.appendingPathComponent("draft.txt")
        let original = Data("Original text".utf8)
        try original.write(to: file)

        let current = Project(root)
        let other = Project(root.appendingPathComponent("other"))
        current.open(file)
        let draft = try XCTUnwrap(current.selected)
        draft.text = "Unsaved text"
        workspace.projects = [current, other]
        workspace.current = current
        try workspace.groups.create("Target")
        let currentGeneration = current.generation
        let otherGeneration = other.generation
        var currentChanges = 0
        let subscription = workspace.$current.dropFirst().sink { _ in currentChanges += 1 }
        defer { subscription.cancel() }

        workspace.moveProject(other, to: "Target")

        XCTAssertEqual(workspace.groups.assignments[other.id], "Target")
        XCTAssertTrue(workspace.current === current)
        XCTAssertEqual(currentChanges, 0)
        XCTAssertEqual(current.generation, currentGeneration)
        XCTAssertEqual(other.generation, otherGeneration)
        XCTAssertTrue(current.selected === draft)
        XCTAssertEqual(current.docs.count, 1)
        XCTAssertTrue(current.docs.first === draft)
        XCTAssertEqual(draft.text, "Unsaved text")
        XCTAssertTrue(draft.dirty)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    @MainActor func testMovePersistsAssignmentAndExpansionInNewWorkspace() async throws {
        let suite = UUID().uuidString
        let defaults = try makeDefaults(suite: suite)
        let workspace = Workspace(defaults: defaults)
        let project = Project(URL(fileURLWithPath: "/projects/app"))
        workspace.projects = [project]
        try workspace.groups.create("Target")
        workspace.groups.toggle("Target")

        workspace.moveProject(project, to: "Target")

        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let restored = Workspace(defaults: reopenedDefaults)
        XCTAssertEqual(restored.groups.names, ["Target"])
        XCTAssertEqual(restored.groups.assignments, [project.id: "Target"])
        XCTAssertTrue(restored.groups.collapsed.isEmpty)

        workspace.moveProject(project, to: nil)

        XCTAssertTrue(Workspace(defaults: reopenedDefaults).groups.assignments.isEmpty)
    }

    private func makeDefaults(suite: String = UUID().uuidString) throws -> UserDefaults {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}
