import XCTest
@testable import Threadleaf

final class EditorTests: XCTestCase {
    func testQuickOpenNestedTarget() throws {
        let root = try fixture(), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at:target,withIntermediateDirectories:false)
        try Data().write(to:target.appendingPathComponent("unique.txt"))
        XCTAssertEqual(Entry.search(root,key:"uniq").map(\.lastPathComponent),["unique.txt"])
    }

    @MainActor func testRedirectedAncestor() async throws {
        let base = try fixture()
        let parent = base.appendingPathComponent("parent")
        let other = base.appendingPathComponent("other")
        let root = parent.appendingPathComponent("repo")
        let dest = other.appendingPathComponent("repo")
        let fm = FileManager.default
        for dir in [root,dest] { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
        let git = Process()
        git.executableURL = URL(fileURLWithPath:"/usr/bin/git")
        git.arguments = ["init","--quiet",dest.path]
        try git.run()
        git.waitUntilExit()
        XCTAssertEqual(git.terminationStatus,0)
        XCTAssertNoThrow(try Repo(root:dest).status())
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:defaults)
        w.add([root,dest])
        let old = Repo(root:w.projects[0].root)
        try fm.moveItem(at:parent,to:base.appendingPathComponent("before"))
        try fm.createSymbolicLink(at:parent,withDestinationURL:other)
        XCTAssertThrowsError(try old.status())
        XCTAssertThrowsError(try Repo(root:root).status())
        XCTAssertEqual(Workspace(defaults:defaults).projects.map(\.id),[dest.path])
    }

    func testRacingWrite() throws {
        let root = try fixture(), file = root.appendingPathComponent("race")
        try Data("first".utf8).write(to:file)
        let doc = try Document(file,root:root)
        doc.text = "mine"
        XCTAssertThrowsError(try doc.save { try Data("other".utf8).write(to:file) })
        XCTAssertEqual(try String(contentsOf:file),"other")
        XCTAssertEqual(doc.text,"mine")
        XCTAssertTrue(doc.dirty)
    }

    @MainActor func testOverlappingDraft() async throws {
        let root = try fixture(), child = root.appendingPathComponent("child")
        try FileManager.default.createDirectory(at:child,withIntermediateDirectories:true)
        let file = child.appendingPathComponent("a")
        try Data("initial".utf8).write(to:file)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:defaults)
        w.add([root,child])
        let restored = Workspace(defaults:defaults)
        let outer = restored.projects[0]
        restored.projects[1].open(file)
        restored.projects[1].selected?.text = "draft"
        outer.perform(changing:true) { _ in XCTFail("should not switch") }
        XCTAssertTrue(outer.error?.contains("草稿") == true)
        XCTAssertFalse(outer.writing)
    }
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        return root
    }

    func testExternalChangeAndLimits() throws {
        let root = try fixture(), file = root.appendingPathComponent("check.txt")
        try Data("old".utf8).write(to:file)
        let doc = try Document(file,root:root)
        doc.text = "new"
        try Data("ext".utf8).write(to:file)
        XCTAssertThrowsError(try doc.save())
        XCTAssertEqual(try Data(contentsOf:file),Data("ext".utf8))
        XCTAssertTrue(doc.dirty)
        for content in [Data([255]),Data([0]),Data(repeating:65,count:Document.limit+1)] {
            try content.write(to:file)
            XCTAssertThrowsError(try Document(file,root:root))
        }
        try Data(repeating:65,count:Document.limit).write(to:file)
        let start = Date()
        let large = try Document(file,root:root)
        let elapsed = Date().timeIntervalSince(start)
        print("4 MiB UTF-8 read, seconds",elapsed)
        XCTAssertLessThan(elapsed,1)
        XCTAssertEqual(large.text.utf8.count,Document.limit)
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertThrowsError(try Document(link,root:root))
        XCTAssertThrowsError(try Document(file,root:try fixture()))
        XCTAssertThrowsError(try Document(root,root:root))
    }

    @MainActor func testWorkspace() async throws {
        let a = try fixture(), b = try fixture()
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:defaults)
        w.add([a,b,a])
        XCTAssertEqual(w.projects.count,2)
        let first = w.projects[0], second = w.projects[1]
        for p in [first,second] {
            w.select(p)
            let file = p.root.appendingPathComponent("same.swift")
            try Data("original".utf8).write(to:file)
            p.open(file)
            p.selected?.text = p.name
            let results = Entry.search(p.root,key:"same")
            XCTAssertEqual(results.map { $0.resolvingSymlinksInPath().path },[file.resolvingSymlinksInPath().path])
            p.open(try XCTUnwrap(results.first))
            XCTAssertEqual(p.docs.count,1)
            XCTAssertEqual(p.selected?.text,p.name)
        }
        XCTAssertEqual(Workspace(defaults:defaults).current?.id,b.path)
        w.select(first)
        XCTAssertEqual(first.selected?.text,first.name)
        XCTAssertEqual(second.selected?.text,second.name)
        for p in [first,second] {
            let doc = try XCTUnwrap(p.selected)
            try doc.save()
            XCTAssertFalse(doc.dirty)
            XCTAssertEqual(try String(contentsOf:doc.url),p.name)
        }
        w.remove(second)
        XCTAssertEqual(Workspace(defaults:defaults).projects.map(\.id),[a.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath:b.path))
    }
}
