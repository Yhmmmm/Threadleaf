import XCTest
@testable import Threadleaf

final class FileTrashTests: XCTestCase {
    @MainActor private func fixture() throws -> (Project, URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        let url = root.appendingPathComponent("report.txt")
        try Data("old".utf8).write(to:url)
        let project = Project(root)
        project.open(url)
        return (project,url)
    }

    @MainActor func testCancelFailureAndReplacementKeepTab() async throws {
        let (p,file) = try fixture()
        let doc = try XCTUnwrap(p.selected)
        try p.trashFile(file,confirm:{ false },move:{ _ in XCTFail() })
        XCTAssertThrowsError(try p.trashFile(file,confirm:{ true },move:{ _ in throw Notice("failed") }))
        XCTAssertEqual(try String(contentsOf:file),"old")
        XCTAssertThrowsError(try p.trashFile(file,confirm:{
            try? Data("new".utf8).write(to:file,options:.atomic)
            return true
        },move:{ _ in XCTFail() }))
        XCTAssertEqual(try String(contentsOf:file),"new")
        XCTAssertTrue(p.selected === doc)
        XCTAssertEqual(p.fileRevision,0)
    }

    @MainActor func testUnreadableFileInWritableDirectory() async throws {
        let (p,file) = try fixture()
        try FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:file.path)
        let moved = p.root.appendingPathComponent("moved")
        try p.trashFile(file,confirm:{ true },move:{ try FileManager.default.moveItem(at:$0,to:moved) })
        XCTAssertTrue(FileManager.default.fileExists(atPath:moved.path))
    }

    @MainActor func testRestrictions() async throws {
        let (p,file) = try fixture()
        let (_,other) = try fixture()
        let link = p.root.appendingPathComponent("link")
        let git = p.root.appendingPathComponent(".git")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:other)
        try FileManager.default.createDirectory(at:git,withIntermediateDirectories:true)
        let config = git.appendingPathComponent("config")
        try Data().write(to:config)
        for path in [link,other,p.root,git,config] {
            XCTAssertThrowsError(try p.trashFile(path,confirm:{ XCTFail(); return true },move:{ _ in XCTFail() }))
        }
        p.writing = true
        XCTAssertThrowsError(try p.trashFile(file,confirm:{ true },move:{ _ in XCTFail() }))
        p.writing = false
        XCTAssertThrowsError(try p.trashFile(file,confirm:{ p.selected?.text = "dirty"; return true },move:{ _ in XCTFail() }))
        XCTAssertTrue(p.selected?.dirty == true)
    }

    @MainActor func testFolderMovesOnlyItsDescendants() async throws {
        let (p,_) = try fixture()
        let fm = FileManager.default
        let folder = p.root.appendingPathComponent("src")
        for path in ["src-old/file.txt","src/deep/file.txt","src/other.txt"] {
            let url = p.root.appendingPathComponent(path)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data("body".utf8).write(to:url)
            p.open(url)
        }
        let sibling = p.docs[1]
        sibling.text = "keep"
        try p.trashFile(folder,folder:true,confirm:{ false },move:{ _ in XCTFail() })
        XCTAssertThrowsError(try p.trashFile(folder,folder:true,confirm:{ true },move:{ _ in throw Notice("failed") }))
        XCTAssertEqual(p.docs.count,4)
        XCTAssertEqual(p.fileRevision,0)
        let destination = p.root.appendingPathComponent("moved")
        try p.trashFile(folder,folder:true,confirm:{ true },move:{ try fm.moveItem(at:$0,to:destination) })
        XCTAssertTrue(fm.fileExists(atPath:destination.appendingPathComponent("deep/file.txt").path))
        XCTAssertEqual(p.docs.count,2)
        XCTAssertTrue(p.selected === sibling)
        XCTAssertTrue(sibling.dirty)
        XCTAssertEqual(p.fileRevision,1)
    }

    @MainActor func testFolderGuardsDraftProjectAndType() async throws {
        let (p,file) = try fixture()
        let folder = p.root.appendingPathComponent("folder")
        let child = folder.appendingPathComponent("nested")
        let fm = FileManager.default
        try fm.createDirectory(at:child,withIntermediateDirectories:true)
        let nestedFile = child.appendingPathComponent("nested.txt")
        try Data().write(to:nestedFile)
        p.open(nestedFile)
        let draft = try XCTUnwrap(p.selected)
        XCTAssertThrowsError(try p.trashFile(folder,folder:true,confirm:{ draft.text = "keep"; return true },move:{ _ in XCTFail() }))
        XCTAssertTrue(draft.dirty)
        draft.text = ""
        let link = p.root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at:link,withDestinationURL:folder)
        for url in [p.root,file,link] {
            XCTAssertThrowsError(try p.trashFile(url,folder:true,confirm:{ XCTFail(); return true },move:{ _ in XCTFail() }))
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:defaults)
        w.projects = [p,Project(child)]
        p.workspace = w
        for url in [folder,child] {
            XCTAssertThrowsError(try p.trashFile(url,folder:true,confirm:{ XCTFail(); return true },move:{ _ in XCTFail() }))
        }
        XCTAssertTrue(fm.fileExists(atPath:nestedFile.path))
    }

    @MainActor func testOverlappingProjects() async throws {
        let (child,file) = try fixture()
        let parent = Project(child.root.deletingLastPathComponent())
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:defaults)
        w.projects = [parent,child]
        child.workspace = w
        parent.workspace = w
        parent.open(file)
        child.selected?.text = "draft"
        XCTAssertThrowsError(try parent.trashFile(file,confirm:{ true },move:{ _ in XCTFail() }))
        child.selected?.text = "old"
        let destination = child.root.appendingPathComponent("recovered")
        try parent.trashFile(file,confirm:{ true },move:{ try FileManager.default.moveItem(at:$0,to:destination) })
        XCTAssertEqual(try String(contentsOf:destination),"old")
        for project in [parent,child] {
            XCTAssertTrue(project.docs.isEmpty)
            XCTAssertNil(project.selected)
            XCTAssertEqual(project.fileRevision,1)
        }
    }
}
