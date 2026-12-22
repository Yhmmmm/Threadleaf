import XCTest
@testable import Threadleaf

final class ReviewTests:XCTestCase {
    func fixture() throws -> URL {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:base) }
        return base
    }
    func testLocation() throws {
        let pos = try Place.parse("[链接](中文%20文件:2:3)") { _ in false }
        XCTAssertEqual(pos.path,"中文 文件")
        let text = "a\r\n中😀文\r\nend"
        XCTAssertEqual(pos.range(in:text).0.location,6)
        let range = try Place.parse("file#L2-L3") { _ in false }.range(in:text).0
        XCTAssertEqual((text as NSString).substring(with:range),"中😀文\r\nend")
        XCTAssertTrue(Place(path:"",line:9000).range(in:text).3)
        XCTAssertEqual(try Place.parse("a:3") { _ in true }.path,"a:3")
        XCTAssertThrowsError(try Place.parse("https://example.invalid") { _ in false })
        XCTAssertThrowsError(try Place.parse("a:0") { _ in false })
    }
    func testDirectRootAndLinks() throws {
        let root = try fixture()
        let f = root.appendingPathComponent("a:3")
        try Data().write(to:f)
        try FileManager.default.createSymbolicLink(at:root.appendingPathComponent("bad"),withDestinationURL:f)
        let project = SearchRoot(url:root,label:"service-b",revision:0,drafts:[:],group:"",included:false)
        XCTAssertEqual(try FindRequest(text:"service-b/a:3").direct([project],current:nil).1.first?.place.path,"a:3")
        XCTAssertTrue(try FindRequest(text:"service-b/bad").direct([project],current:nil).1.isEmpty)
        XCTAssertTrue(try FindRequest(text:"service-b/../x").direct([project],current:nil).1.isEmpty)
    }
    func testRootedReader() throws {
        let root = try fixture(), fm = FileManager.default
        let file = root.appendingPathComponent("中文")
        try Data("text".utf8).write(to:file)
        try fm.createSymbolicLink(at:root.appendingPathComponent("file"),withDestinationURL:file)
        try fm.createSymbolicLink(at:root.appendingPathComponent("dir"),withDestinationURL:root)
        let reader = try SearchReader(root)
        XCTAssertEqual(reader.text("中文"),"text")
        XCTAssertNil(reader.text("file"))
        XCTAssertNil(reader.text("dir/中文"))
        XCTAssertNil(reader.text("../中文"))
        XCTAssertNil(reader.text(".git/config"))
    }
    func testDiffLines() {
        let rows = DiffLine.parse("@@ -7,2 +8,2 @@\n-old\n+new\n context\n@@ -22 +38 @@\n+x")
        XCTAssertEqual(rows[1].old,7)
        XCTAssertNil(rows[1].new)
        XCTAssertEqual(rows[2].new,8)
        XCTAssertEqual(rows[3].old,8)
        XCTAssertEqual(rows[5].new,38)
    }
    func testIndexRaceAndReadOnly() throws {
        let root = try fixture()
        let repo = Repo(root:root)
        let file = root.appendingPathComponent("a")
        _ = try repoInit(root)
        try Data("first\n".utf8).write(to:file)
        try repo.stage("a")
        let unborn = try ReviewData.read(.diff("a",true),repo:repo)
        XCTAssertTrue(unborn.body.contains("+first"))
        try repo.commit("base")
        let hash = try repo.overview().0
        try Data("second\n".utf8).write(to:file)
        try repo.stage("a")
        let review = try repo.inspectIndex()
        let version = try ReviewData.read(.diff("a",true),repo:repo).version
        XCTAssertEqual(try repo.blob("a",version:version),"second\n")
        try Data("third\n".utf8).write(to:file)
        XCTAssertEqual(try repo.blob("a",version:"索引"),"second\n")
        XCTAssertEqual(try repo.blob("a",version:hash),"first\n")
        XCTAssertEqual(try ReviewData.read(.commit(hash),repo:repo).files,["a"])
        XCTAssertTrue(try ReviewData.read(.historical(hash,"a"),repo:repo).body.contains("+first"))
        XCTAssertEqual(try repo.inspectIndex(),review)
        try repo.stage("a")
        XCTAssertThrowsError(try repo.blob("a",version:version))
        XCTAssertThrowsError(try repo.confirmedCommit("stale",review:review))
        XCTAssertEqual(try repo.overview().0,hash)
    }
    private func repoInit(_ root:URL) throws -> Repo {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["init","-q","-b","main"]
        try process.run(); process.waitUntilExit()
        let repo = Repo(root:root)
        _ = try repo.run(["config","user.name","Fixture"])
        _ = try repo.run(["config","user.email","test@example.invalid"])
        return repo
    }
    @MainActor func testReadingLoop() async throws {
        let base = try fixture(), a = base.appendingPathComponent("service-a"), b = base.appendingPathComponent("service-b")
        try FileManager.default.createDirectory(at:a,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:b.appendingPathComponent("src"),withIntermediateDirectories:true)
        let start = a.appendingPathComponent("start"), other = b.appendingPathComponent("other")
        let target = b.appendingPathComponent("src/orders.py")
        try Data("abc".utf8).write(to:start)
        try Data("other".utf8).write(to:other)
        let original = (1...150).map { "line number \($0)\n" }.joined()
        try Data(original.utf8).write(to:target)
        let repo = try repoInit(b)
        try repo.stage("other"); try repo.stage("src/orders.py"); try repo.commit("seed")
        let index = try repo.inspectIndex()
        let value = original.replacingOccurrences(of:"line number 128",with:"different line 128")
        try Data(value.utf8).write(to:target)
        let suite = UUID().uuidString, prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let w = Workspace(defaults:prefs)
        w.add([b,a])
        let p = w.projects[0]
        let first = w.projects[1]
        first.open(start)
        first.selected?.text = "abc draft"
        first.selected?.selection = NSRange(location:1,length:2)
        let request = FindRequest(text:"service-b/src/orders.py:128:9")
        let hit = try XCTUnwrap(request.direct([SearchRoot(url:b,label:p.name,revision:0,drafts:[:],group:"",included:false)],current:start.path).1.first)
        p.navigate(target,to:hit.place)
        await p.opening?.value
        XCTAssertTrue(w.current === p)
        XCTAssertEqual(p.selected?.line,128)
        XCTAssertEqual(p.selected?.column,9)
        p.show(.diff("src/orders.py",false))
        _ = await p.reviewJob?.result
        for _ in 0..<100 where p.reviewData.rows.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
        let i = try XCTUnwrap(p.reviewData.rows.firstIndex(where:{$0.new == 128}))
        p.jump(i)
        for _ in 0..<100 where p.preview != nil { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertNil(p.preview)
        XCTAssertNil(try repo.blame(path:"src/orders.py",line:128,contents:value))
        let info = try XCTUnwrap(repo.blame(path:"src/orders.py",line:127,contents:value))
        p.show(.commit(info.hash))
        _ = await p.reviewJob?.result
        for _ in 0..<100 where p.reviewData.files.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(p.reviewData.files.contains("other"))
        p.show(.snapshot("other",info.hash,1))
        let snapshot = try await p.reviewJob?.value
        XCTAssertEqual(snapshot?.body,"other")
        for _ in 0..<5 { w.travel(true) }
        XCTAssertTrue(w.current === first)
        XCTAssertEqual(first.selected?.selection,NSRange(location:1,length:2))
        XCTAssertEqual(first.selected?.text,"abc draft")
        XCTAssertEqual(try String(contentsOf:start),"abc")
        XCTAssertEqual(try repo.inspectIndex(),index)
    }
    @MainActor func testExternalAndUndo() async throws {
        let base = try fixture(), file = base.appendingPathComponent("a")
        try Data("one".utf8).write(to:file)
        let doc = try Document(file,root:base)
        doc.reconcile(Data("two".utf8))
        XCTAssertEqual(doc.text,"two")
        doc.text = "mine"
        doc.reconcile(nil)
        XCTAssertTrue(doc.external)
        XCTAssertEqual(doc.text,"mine")
        doc.text = "two"
        XCTAssertFalse(doc.dirty)
    }

    @MainActor func testRenameAndExternalProtection() throws {
        let root = try fixture(), p = Project(root), file = root.appendingPathComponent("a")
        try Data("before".utf8).write(to:file)
        p.open(file)
        p.selected?.text = "draft"
        XCTAssertThrowsError(try p.rename(file,to:"b"))
        p.selected?.text = "before"
        XCTAssertThrowsError(try p.rename(file,to:"../outside"))
        try p.rename(file,to:"b")
        XCTAssertEqual(p.selected?.url.lastPathComponent,"b")
        XCTAssertEqual(try String(contentsOf:root.appendingPathComponent("b")),"before")
    }
    func testDraftOverridesSavedContents() async throws {
        let root = try fixture(), file = root.appendingPathComponent("a")
        try Data("word\n".utf8).write(to:file)
        let source = SearchRoot(url:root,label:"a",revision:0,drafts:["a":"x\nWORD\nwordy"],group:"",included:true)
        let query = FindRequest(text:"word",words:true,mode:.text)
        let callback = expectation(description:"final")
        try await query.run([source],current:nil,recent:[]) { hits,note in
            if note.isEmpty {
                XCTAssertEqual(hits.map(\.place.line),[2])
                callback.fulfill()
            }
        }
        await fulfillment(of:[callback],timeout:1)
    }
    func testHistoryAndConflict() throws {
        let base = try fixture(), repo = try repoInit(base), file = base.appendingPathComponent("a")
        try Data("a\n".utf8).write(to:file)
        try repo.stage("a"); try repo.commit("seed")
        let page = try repo.historyPage(scope:.branch,file:nil,anchors:[],limit:1)
        try repo.branch("side",create:true)
        try Data("b\n".utf8).write(to:file)
        try repo.stage("a"); try repo.commit("side")
        let fixed = try repo.historyPage(scope:.branch,file:nil,anchors:page.0,limit:20)
        XCTAssertEqual(fixed.1.map(\.id),page.1.map(\.id))
        try repo.branch("main",create:false)
        try Data("c\n".utf8).write(to:file)
        try repo.stage("a"); try repo.commit("main")
        XCTAssertThrowsError(try repo.run(["merge","side"]))
        let conflicts = try repo.status()
        XCTAssertEqual(conflicts.count,1)
        XCTAssertEqual(conflicts.first?.conflict,true)
    }
}
