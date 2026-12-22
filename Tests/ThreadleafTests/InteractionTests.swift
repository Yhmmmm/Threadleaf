import Foundation
import XCTest
@testable import Threadleaf

final class InteractionTests: XCTestCase {
    func testPanelBounds() {
        for width in stride(from:930,through:2000,by:10) {
            for mask in 0..<8 {
                let panels = PanelSize(width:CGFloat(width),projects:mask & 1 != 0 ? 880:nil,
                                       files:mask & 2 != 0 ? 900:nil,git:mask & 4 != 0 ? 740:nil)
                XCTAssertGreaterThanOrEqual(panels.editor,330)
                XCTAssertEqual(panels.projects > 0,mask & 1 != 0)
                XCTAssertEqual(panels.files > 0,mask & 2 != 0)
                XCTAssertEqual(panels.git > 0,mask & 4 != 0)
                if panels.git > 0 { XCTAssertGreaterThanOrEqual(panels.git,266) }
                let sum = panels.editor + panels.projects + panels.files + panels.git
                XCTAssertEqual(sum + 7 * CGFloat(mask.nonzeroBitCount), CGFloat(width))
            }
        }
    }

    func testColumnDefaultsAndResize() {
        let layout = PanelSize(width:1200)
        XCTAssertEqual(layout.projects,220)
        XCTAssertEqual(layout.files,240)
        XCTAssertEqual(layout.git,300)
        XCTAssertEqual(layout.resized(900,for:.files),layout.files+layout.editor-330)
        XCTAssertEqual(layout.resized(-100,for:.projects),146)
        XCTAssertNil(PanelSize(width:930,projects:nil).resized(900,for:.projects))
    }

    func testBlockedDragPreservesPreferredWidths() {
        let narrow = PanelSize(width:930,projects:300,files:240,git:300)
        XCTAssertEqual(narrow.editor,330)
        XCTAssertNil(narrow.resized(400,for:.projects))
        XCTAssertNil(narrow.resized(300,for:.files))
        XCTAssertNil(narrow.resized(360,for:.git))
        XCTAssertNil(narrow.resized(250,for:.git))
        XCTAssertEqual(narrow.resized(146,for:.projects),146)
        let wide = PanelSize(width:1440,projects:300,files:240,git:narrow.resized(360,for:.git) ?? 300)
        XCTAssertEqual(wide.projects,300)
        XCTAssertEqual(wide.files,240)
        XCTAssertEqual(wide.git,300)
    }

    @MainActor func testExistingWorkspaceGroups() async throws {
        let suite = UUID().uuidString, fm = FileManager.default
        let d = UserDefaults(suiteName:suite)!
        let url = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite)
        try fm.createDirectory(at:url,withIntermediateDirectories:false)
        defer { d.removePersistentDomain(forName:suite); try? fm.removeItem(at:url) }
        d.set([url.path],forKey:"roots")
        let w = Workspace(defaults:d)
        XCTAssertEqual(w.projects.count,1)
        try w.groups.create("我的项目")
        w.groups.move(url.path,to:"我的项目")
        let restored = Workspace(defaults:d)
        XCTAssertEqual(restored.groups.assignments[url.path],"我的项目")
        restored.groups.remove("我的项目")
        XCTAssertEqual(restored.projects.count,1)
        XCTAssertTrue(fm.fileExists(atPath:url.path))
    }

    func testGroupMigrationAndPersistence() throws {
        var groups = ProjectGroups()
        let app = "/projects/应用"
        let library = "/projects/库"
        try groups.create("  平台 \n")
        try groups.create("工具")
        groups.move(app, to: "平台")
        groups.move(library, to: "平台")
        groups.toggle("平台")

        let original = groups
        for invalid in [" \n ", " 工具 ", " 未分组 "] {
            XCTAssertThrowsError(try groups.create(invalid))
            XCTAssertThrowsError(try groups.rename("平台", to: invalid))
        }
        XCTAssertEqual(groups, original)

        try groups.rename("平台", to: " 产品 ")
        XCTAssertEqual(Set(groups.names), ["产品", "工具"])
        XCTAssertEqual(groups.assignments, [app: "产品", library: "产品"])
        XCTAssertEqual(groups.collapsed, ["产品"])
        groups.move(library, to: "工具")
        XCTAssertEqual(groups.assignments, [app: "产品", library: "工具"])

        let suite = "Threadleaf.InteractionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(groups), forKey: "groups")
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        let stored = try XCTUnwrap(reopened.data(forKey: "groups"))
        var restored = try JSONDecoder().decode(ProjectGroups.self, from: stored)
        XCTAssertEqual(restored, groups)

        restored.toggle("产品")
        XCTAssertTrue(restored.collapsed.isEmpty)
        restored.toggle("产品")
        restored.move(library, to: nil)
        XCTAssertEqual(restored.assignments, [app: "产品"])
        restored.remove("产品")
        XCTAssertEqual(restored.names, ["工具"])
        XCTAssertTrue(restored.assignments.isEmpty)
        XCTAssertTrue(restored.collapsed.isEmpty)
    }

    func testStagedNewLineHasNoAuthor() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        _ = try git(["init","--template=","-b","main"],in:root)
        let repo = Repo(root:root)
        for file in ["first.txt","second.txt"] {
            try Data("first\n".utf8).write(to:root.appendingPathComponent(file))
            try repo.stage(file)
            XCTAssertNil(try repo.blame(path:file,line:1,contents:"first\n"))
            let previous = try Snapshot(repo:repo).head
            XCTAssertTrue(try repo.attributions(path:file,contents:"first\n").isEmpty)
            _ = try commit(["commit","-m",file],in:root,author:"Lin",time:1700000000)
            XCTAssertNotEqual(try Snapshot(repo:repo).head,previous)
            XCTAssertEqual(try repo.attributions(path:file,contents:"first\n").first?.credit?.author,"Lin")
        }
        let old = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at:old,withIntermediateDirectories:false)
        try Data("hi".utf8).write(to:old.appendingPathComponent("a"))
        try repo.stage("folder/a")
        _ = try commit(["commit","-m","directory"],in:root,author:"Lin",time:1700000000)
        try FileManager.default.removeItem(at:old)
        try Data("new".utf8).write(to:old)
        XCTAssertNil(try repo.blame(path:"folder",line:1,contents:"new"))
    }

    func testMergeGraphAndBlameFromUnsavedContents() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = Repo(root: root)
        let path = "文档/稿 件.txt"
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: false)

        let baseTime = 1_700_000_000
        let featureTime = baseTime + 60
        _ = try git(["init", "--template=", "-b", "main"], in: root)
        let baseText = "基础内容\n保留原文\n末尾内容\n"
        try Data(baseText.utf8).write(to: file)
        _ = try git(["add", "--", path], in: root)
        let base = try commit(["commit", "-m", "初始文档"], in: root, author: "Lin One", time: baseTime)
        _ = try git(["tag", "base-tag"], in: root)

        _ = try git(["switch", "-c", "feature/topic"], in: root)
        let featureText = baseText + "分支内容\n"
        try Data(featureText.utf8).write(to: file)
        _ = try git(["add", "--", path], in: root)
        let feature = try commit(["commit", "-m", "补充分支内容"], in: root, author: "Chen Two", time: featureTime)

        _ = try git(["switch", "main"], in: root)
        try Data("主线说明\n".utf8).write(to: root.appendingPathComponent("main.txt"))
        _ = try git(["add", "--", "main.txt"], in: root)
        let main = try commit(["commit", "-m", "补充主线说明"], in: root, author: "Lin One", time: baseTime + 120)
        let merge = try commit(["merge", "--no-ff", "-m", "合并分支", "feature/topic"],
                               in: root, author: "Lin One", time: baseTime + 180)

        let rows = try repo.historyGraph()
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.first?.id, merge)
        XCTAssertEqual(try repo.historyGraph(limit: 1).map(\.id), [merge])
        let mergeRow = try XCTUnwrap(rows.first { $0.id == merge })
        let mainRow = try XCTUnwrap(rows.first { $0.id == main })
        let featureRow = try XCTUnwrap(rows.first { $0.id == feature })
        let baseRow = try XCTUnwrap(rows.first { $0.id == base })
        XCTAssertEqual(mergeRow.parents, [main, feature])
        XCTAssertEqual(mainRow.parents, [base])
        XCTAssertEqual(featureRow.parents, [base])
        XCTAssertTrue(baseRow.parents.isEmpty)
        XCTAssertNotEqual(mainRow.lane, featureRow.lane)
        XCTAssertEqual(mergeRow.subject, "合并分支")
        XCTAssertTrue(mergeRow.refs.contains("main"))
        XCTAssertTrue(featureRow.refs.contains("feature/topic"))
        XCTAssertTrue(baseRow.refs.contains("base-tag"))

        let draft = "插入草稿\n基础内容\n修改草稿\n末尾内容\n分支内容\n"
        XCTAssertNil(try repo.blame(path: path, line: 1, contents: draft))
        XCTAssertNil(try repo.blame(path: path, line: 3, contents: draft))
        let first = try XCTUnwrap(repo.blame(path: path, line: 2, contents: draft))
        XCTAssertEqual(first.author, "Lin One")
        XCTAssertEqual(first.timestamp, TimeInterval(baseTime))
        XCTAssertEqual(first.hash, base)
        let last = try XCTUnwrap(repo.blame(path: path, line: 5, contents: draft))
        XCTAssertEqual(last.author, "Chen Two")
        XCTAssertEqual(last.timestamp, TimeInterval(featureTime))
        XCTAssertEqual(last.hash, feature)
        let spans = try repo.attributions(path:path,contents:draft)
        func credit(_ line:Int) -> Attribution? { spans.first { $0.lines.contains(line) }?.credit }
        XCTAssertNil(credit(1))
        XCTAssertEqual(credit(2)?.author,"Lin One")
        XCTAssertNil(credit(3))
        XCTAssertEqual(credit(4)?.author,"Lin One")
        XCTAssertEqual(credit(5)?.author,"Chen Two")
        XCTAssertEqual(credit(5)?.day,"2023/11/14")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), featureText)
    }

    private func commit(_ args: [String], in root: URL, author: String, time: Int) throws -> String {
        let date = "@\(time) +0000"
        _ = try git(["-c", "user.name=\(author)", "-c", "user.email=fixture@example.invalid"] + args,
                    in: root, environment: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date])
        return try git(["rev-parse", "HEAD"], in: root)
    }

    private func git(_ args: [String], in root: URL, environment: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = args
        var config = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        config["GIT_CONFIG_GLOBAL"] = "/dev/null"
        config["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = config.merging(environment) { _, fixture in fixture }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        return try XCTUnwrap(process.terminationStatus == 0 ? result : nil, "git \(args): \(result)")
    }
}
