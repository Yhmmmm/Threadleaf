import XCTest
@testable import Threadleaf

final class TreeStatusTests: XCTestCase {
    func testFileStatusesUseExactRepositoryRelativePaths() {
        let index = TreeStatusIndex([
            Change(path: "Sources/with space.txt", staged: false, code: "M"),
            Change(path: "Docs/with space.txt", staged: true, code: "A"),
            Change(path: "Sources/draft\nfile.txt", staged: false, code: "?"),
            Change(path: "Docs/removed.txt", staged: true, code: "D"),
            Change(path: "Docs/ignored.txt", staged: false, code: "!")
        ])

        XCTAssertEqual(index["Sources/with space.txt"], TreeStatus(kind: .modified, staged: false))
        XCTAssertEqual(index["Docs/with space.txt"], TreeStatus(kind: .added, staged: true))
        XCTAssertEqual(index["Sources/draft\nfile.txt"], TreeStatus(kind: .untracked, staged: false))
        XCTAssertEqual(index["Docs/removed.txt"], TreeStatus(kind: .deleted, staged: true))
        XCTAssertNil(index["Docs/ignored.txt"])
        XCTAssertNil(index["Sources/unchanged.txt"])
        XCTAssertNil(index["with space.txt"])
        XCTAssertNil(index["/Sources/with space.txt"])
    }

    func testWorkingTreeStatusWinsWhileStagedMarkerIsPreserved() {
        let path = "file.txt"
        let staged = Change(path: path, staged: true, code: "A")
        let working = Change(path: path, staged: false, code: "M")
        let expected = TreeStatus(kind: .modified, staged: true)

        XCTAssertEqual(TreeStatusIndex([staged, working])[path], expected)
        XCTAssertEqual(TreeStatusIndex([working, staged])[path], expected)
    }

    func testAllUnmergedPairsTakePrecedenceWithoutStagedMarker() {
        let path = "conflict.txt"
        for (stagedCode, workingCode) in [("D", "D"), ("A", "U"), ("U", "D"),
                                          ("U", "A"), ("D", "U"), ("A", "A"), ("U", "U")] {
            let staged = Change(path: path, staged: true, code: stagedCode)
            let working = Change(path: path, staged: false, code: workingCode)
            let expected = TreeStatus(kind: .conflicted, staged: false)
            let pair = stagedCode + workingCode

            XCTAssertEqual(TreeStatusIndex([staged, working])[path], expected, pair)
            XCTAssertEqual(TreeStatusIndex([working, staged])[path], expected, pair)
        }
    }

    func testRecreatedStagedDeletionUsesUntrackedWorkingTreeStatus() {
        let path = "recreated.txt"
        let deletion = Change(path: path, staged: true, code: "D")
        let recreation = Change(path: path, staged: false, code: "?")
        let expected = TreeStatus(kind: .untracked, staged: true)

        XCTAssertEqual(TreeStatusIndex([deletion, recreation])[path], expected)
        XCTAssertEqual(TreeStatusIndex([recreation, deletion])[path], expected)
    }

    func testSubmoduleStatusIsRecordedOnTheDirectoryItself() {
        let index = TreeStatusIndex([Change(path: "deps/module", staged: true, code: "M")])
        XCTAssertEqual(index["deps/module", folder: true], TreeStatus(kind: .modified, staged: false))
        XCTAssertEqual(index["deps", folder: true]?.kind, .modified)
    }

    func testReplacementDoesNotConfuseFileWithDirectory() {
        let index = TreeStatusIndex([
            Change(path: "empty", staged: false, code: "D"),
            Change(path: "folder", staged: false, code: "D"),
            Change(path: "folder/new", staged: false, code: "?"),
            Change(path: "file/previous", staged: false, code: "D"),
            Change(path: "file", staged: false, code: "?")
        ])
        XCTAssertNil(index["empty", folder: true])
        XCTAssertEqual(index["folder", folder: true]?.kind, .untracked)
        XCTAssertEqual(index["file"]?.kind, .untracked)
        XCTAssertNil(TreeStatusIndex([])["file"])
    }

    func testDirectoriesUseHighestPriorityDescendantWithoutStagedMarker() {
        let changes = [
            Change(path: "src/removed.txt", staged: true, code: "D"),
            Change(path: "src/live/edited.txt", staged: true, code: "M"),
            Change(path: "src/live/new/added.txt", staged: true, code: "A"),
            Change(path: "src/live/new/drafts/local.txt", staged: false, code: "?"),
            Change(path: "src-legacy/archive/conflict.txt", staged: true, code: "U"),
            Change(path: "src-legacy/archive/conflict.txt", staged: false, code: "U"),
            Change(path: "src-legacy/removed.txt", staged: true, code: "D")
        ]
        let expected: [(String, TreeStatusKind)] = [
            ("src", .deleted),
            ("src/live", .modified),
            ("src/live/new", .added),
            ("src/live/new/drafts", .untracked),
            ("src-legacy", .conflicted),
            ("src-legacy/archive", .conflicted)
        ]

        for index in [TreeStatusIndex(changes), TreeStatusIndex(Array(changes.reversed()))] {
            for (path, kind) in expected {
                XCTAssertEqual(index[path, folder: true], TreeStatus(kind: kind, staged: false), path)
            }
            XCTAssertNil(index["sr", folder: true])
            XCTAssertNil(index["src/clean"])
        }
    }
}
