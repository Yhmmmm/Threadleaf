import XCTest
@testable import Threadleaf

final class GroupOrderTests: XCTestCase {
    func testMovesGroupBeforeAnEarlierTarget() throws {
        var groups = try makeGroups()
        var expected = groups
        expected.names = ["Library", "Platform", "Tools", "Archive"]

        XCTAssertTrue(groups.reorder("Library", before: "Platform"))
        XCTAssertEqual(groups, expected)
    }

    func testMovesGroupBeforeALaterTarget() throws {
        var groups = try makeGroups()
        var expected = groups
        expected.names = ["Tools", "Library", "Platform", "Archive"]

        XCTAssertTrue(groups.reorder("Platform", before: "Archive"))
        XCTAssertEqual(groups, expected)
    }

    func testNilTargetMovesGroupToEnd() throws {
        var groups = try makeGroups()
        var expected = groups
        expected.names = ["Platform", "Library", "Archive", "Tools"]

        XCTAssertTrue(groups.reorder("Tools", before: nil))
        XCTAssertEqual(groups, expected)
    }

    func testMissingGroupsAndSelfTargetLeaveGroupsUnchanged() throws {
        var groups = try makeGroups()
        let original = groups

        XCTAssertFalse(groups.reorder("Missing", before: "Tools"))
        XCTAssertEqual(groups, original)
        XCTAssertFalse(groups.reorder("Missing", before: nil))
        XCTAssertEqual(groups, original)
        XCTAssertFalse(groups.reorder("Tools", before: "Missing"))
        XCTAssertEqual(groups, original)
        XCTAssertFalse(groups.reorder("Tools", before: "Tools"))
        XCTAssertEqual(groups, original)
    }

    func testAlreadyInRequestedPositionLeavesGroupsUnchanged() throws {
        var groups = try makeGroups()
        let original = groups

        XCTAssertFalse(groups.reorder("Tools", before: "Library"))
        XCTAssertEqual(groups, original)
        XCTAssertFalse(groups.reorder("Archive", before: nil))
        XCTAssertEqual(groups, original)
    }

    @MainActor func testWorkspacePersistsOrderAndPreservesGroupMemberAndCollapseState() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(defaults: defaults)
        let original = try makeGroups()
        workspace.groups = original

        XCTAssertTrue(workspace.groups.reorder("Library", before: "Platform"))

        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let restored = Workspace(defaults: reopenedDefaults)
        XCTAssertEqual(restored.groups.names, ["Library", "Platform", "Tools", "Archive"])
        XCTAssertEqual(restored.groups.assignments, original.assignments)
        XCTAssertEqual(restored.groups.collapsed, original.collapsed)
    }

    private func makeGroups() throws -> ProjectGroups {
        var groups = ProjectGroups()
        for name in ["Platform", "Tools", "Library", "Archive"] {
            try groups.create(name)
        }
        groups.move("/projects/app", to: "Platform")
        groups.move("/projects/cli", to: "Tools")
        groups.move("/projects/core", to: "Library")
        groups.move("/projects/shared", to: "Library")
        groups.toggle("Tools")
        groups.toggle("Library")
        return groups
    }
}
