import Foundation
import XCTest
@testable import Threadleaf

final class RepoTests: XCTestCase {
    func testTagCollisionAndStagedObstruction() throws {
        let repo = try makeRepository("fixture",in:try makeSandbox())
        let file = repo.root.appendingPathComponent("same")
        try Data("base\n".utf8).write(to:file)
        try repo.stage("same")
        try repo.commit("first")
        try git(["tag","main"],in:repo.root)
        let snapshot = try Snapshot(repo:repo)
        XCTAssertEqual(snapshot.branches,["main"])
        XCTAssertEqual(snapshot.history.count,1)
        try Data("edited\n".utf8).write(to:file)
        try repo.stage("same")
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createDirectory(at:file,withIntermediateDirectories:false)
        XCTAssertTrue(try repo.diff("same",staged:true).contains("+edited"))
        try repo.unstage("same")
        XCTAssertEqual(try git(["show",":same"],in:repo.root),"base\n")
    }

    func testFileReplacesDirectory() throws {
        let repo = try makeRepository("fixture",in:try makeSandbox())
        let dir = repo.root.appendingPathComponent("one")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        try Data("child".utf8).write(to:dir.appendingPathComponent("two"))
        try repo.stage("one/two")
        try repo.commit("base")
        try FileManager.default.removeItem(at:dir)
        try Data("new".utf8).write(to:dir)
        XCTAssertThrowsError(try repo.stage("one"))
        XCTAssertTrue(try repo.status().filter(\.staged).isEmpty)
        try repo.stage("one/two")
        XCTAssertEqual(try repo.status().filter(\.staged).map(\.path),["one/two"])
        try repo.stage("one")
        XCTAssertEqual(try repo.status().filter(\.staged).count,2)
        XCTAssertFalse(try repo.diff("one",staged:true).contains("one/two"))
        try repo.unstage("one")
        XCTAssertEqual(try repo.status().filter(\.staged).map(\.path),["one/two"])
    }

    func testDirectoryReplacesTrackedFile() throws {
        let repo = try makeRepository("fixture",in:try makeSandbox())
        let file = repo.root.appendingPathComponent("one")
        try Data("old".utf8).write(to:file)
        try repo.stage("one")
        try repo.commit("base")
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createDirectory(at:file,withIntermediateDirectories:false)
        try Data("child".utf8).write(to:file.appendingPathComponent("two"))
        XCTAssertTrue(try repo.diff("one",staged:false).contains("-old"))
        try repo.stage("one")
        XCTAssertEqual(try repo.status().filter(\.staged).map(\.path),["one"])
        XCTAssertEqual(try repo.status().filter { !$0.staged }.map(\.path),["one/two"])
        try repo.unstage("one")
        XCTAssertTrue(try repo.status().filter(\.staged).isEmpty)
    }

    func testUnstageBeforeFirstCommitAndCommitOnlyTheIndex() throws {
        let sandbox = try makeSandbox()
        let repo = try makeRepository("project", in: sandbox)
        try assertStatus(repo, staged: [], unstaged: [])

        try write("indexed\n", to: "first.txt", in: repo.root)
        try write("draft\n", to: "draft.txt", in: repo.root)
        try repo.stage("first.txt")
        try assertStatus(repo, staged: ["first.txt"], unstaged: ["draft.txt"])
        XCTAssertTrue(try repo.diff("first.txt", staged: true).contains("+indexed\n"))

        try repo.unstage("first.txt")
        try assertStatus(repo, staged: [], unstaged: ["draft.txt", "first.txt"])
        XCTAssertEqual(try git(["ls-files", "-z"], in: repo.root), "")
        XCTAssertEqual(try read("first.txt", in: repo.root), "indexed\n")

        try repo.stage("first.txt")
        try write("edited after staging\n", to: "first.txt", in: repo.root)
        try repo.commit("Initial index snapshot")

        XCTAssertEqual(try git(["ls-tree", "--name-only", "-z", "HEAD"], in: repo.root), "first.txt\0")
        XCTAssertEqual(try git(["show", "HEAD:first.txt"], in: repo.root), "indexed\n")
        XCTAssertEqual(try read("first.txt", in: repo.root), "edited after staging\n")
        XCTAssertEqual(try read("draft.txt", in: repo.root), "draft\n")
        try assertStatus(repo, staged: [], unstaged: ["draft.txt", "first.txt"])
        XCTAssertEqual(
            try repo.run(["log", "-1", "--format=%s"]).trimmingCharacters(in: .newlines),
            "Initial index snapshot"
        )
    }

    func testStatusAndDiffShowSeparateChangesForTheSameFile() throws {
        let sandbox = try makeSandbox()
        let repo = try makeRepository("project", in: sandbox)
        try seed(repo.root)

        try write("index version\n", to: "base.txt", in: repo.root)
        try repo.stage("base.txt")
        try write("working version\n", to: "base.txt", in: repo.root)

        try assertStatus(repo, staged: ["base.txt"], unstaged: ["base.txt"])
        XCTAssertEqual(
            try patchLines(repo.diff("base.txt", staged: true)),
            ["-base", "+index version"]
        )
        XCTAssertEqual(
            try patchLines(repo.diff("base.txt", staged: false)),
            ["-index version", "+working version"]
        )

        try repo.unstage("base.txt")
        try assertStatus(repo, staged: [], unstaged: ["base.txt"])
        XCTAssertEqual(try repo.diff("base.txt", staged: true), "")
        XCTAssertEqual(
            try patchLines(repo.diff("base.txt", staged: false)),
            ["-base", "+working version"]
        )
        XCTAssertEqual(try read("base.txt", in: repo.root), "working version\n")
    }

    func testLiteralPathsRoundTripThroughStatusDiffStageAndUnstage() throws {
        let sandbox = try makeSandbox()
        let repo = try makeRepository("project", in: sandbox)
        let paths = ["literal-*.txt", "literal-match.txt", "--all", "with spaces.txt", "line\nbreak.txt", "中文.txt"]
        for path in paths {
            try write("base\n", to: path, in: repo.root)
        }
        try git(["add", "--all"], in: repo.root)
        try git(["commit", "-m", "Track literal names"], in: repo.root)

        for (index, path) in paths.enumerated() {
            try write("edit \(index)\n", to: path, in: repo.root)
        }
        try assertStatus(repo, staged: [], unstaged: paths)

        for (index, path) in paths.enumerated() {
            XCTAssertEqual(try patchLines(repo.diff(path, staged: false)), ["-base", "+edit \(index)"])
            try repo.stage(path)
            try assertStatus(repo, staged: Array(paths.prefix(index + 1)), unstaged: Array(paths.dropFirst(index + 1)))
            XCTAssertEqual(try patchLines(repo.diff(path, staged: true)), ["-base", "+edit \(index)"])
        }

        for (index, path) in paths.enumerated() {
            try repo.unstage(path)
            try assertStatus(repo, staged: Array(paths.dropFirst(index + 1)), unstaged: Array(paths.prefix(index + 1)))
        }
    }

    func testIgnoredPathsUsesBothIgnoreFilesAndKeepsTrackedChanges() throws {
        let repo = try makeRepository("project", in: makeSandbox())
        try git(["config", "--local", "core.excludesFile", "/dev/null"], in: repo.root)
        try seed(repo.root)
        try write("/ignored-build/\n/base.txt\n", to: ".gitignore", in: repo.root)
        try FileManager.default.createDirectory(
            at: repo.root.appendingPathComponent(".git/info", isDirectory: true),
            withIntermediateDirectories: true
        )
        try write("/local-only.txt\n", to: ".git/info/exclude", in: repo.root)
        try FileManager.default.createDirectory(
            at: repo.root.appendingPathComponent("ignored-build", isDirectory: true),
            withIntermediateDirectories: false
        )
        try write("generated\n", to: "ignored-build/output.txt", in: repo.root)
        try write("local\n", to: "local-only.txt", in: repo.root)
        try write("visible\n", to: "visible.txt", in: repo.root)
        try write("tracked edit\n", to: "base.txt", in: repo.root)

        XCTAssertEqual(
            try repo.ignoredPaths(["base.txt", "ignored-build", "visible.txt", "local-only.txt", "ignored-build/output.txt"]),
            Set(["ignored-build", "ignored-build/output.txt", "local-only.txt"])
        )
        XCTAssertTrue(try repo.ignoredPaths(["base.txt", "visible.txt"]).isEmpty)
        try assertStatus(repo, staged: [], unstaged: [".gitignore", "base.txt", "visible.txt"])
    }

    func testIgnoredPathsPreservesSpecialRelativeNames() throws {
        let repo = try makeRepository("project", in: makeSandbox())
        try git(["config", "--local", "core.excludesFile", "/dev/null"], in: repo.root)
        try write("/*.ignored\n", to: ".gitignore", in: repo.root)
        let paths = [
            ":(glob)colon.ignored", "--flag.ignored", "literal-*.ignored",
            "with spaces.ignored", "line\nbreak.ignored", "中文.ignored"
        ]
        for path in paths {
            try write("ignored\n", to: path, in: repo.root)
        }

        XCTAssertEqual(try repo.ignoredPaths(paths), Set(paths))
    }

    func testStatusReportsARenameAsSeparateAdditionAndDeletion() throws {
        let sandbox = try makeSandbox()
        let repo = try makeRepository("project", in: sandbox)
        try seed(repo.root)
        try git(["config", "--local", "status.renames", "true"], in: repo.root)
        try FileManager.default.moveItem(
            at: repo.root.appendingPathComponent("base.txt"),
            to: repo.root.appendingPathComponent("renamed.txt")
        )
        try repo.stage("base.txt")
        try repo.stage("renamed.txt")

        try assertStatus(repo, staged: ["base.txt", "renamed.txt"], unstaged: [])
        XCTAssertEqual(try patchLines(repo.diff("base.txt", staged: true)), ["-base"])
        XCTAssertEqual(try patchLines(repo.diff("renamed.txt", staged: true)), ["+base"])
    }

    func testCreatesAndSwitchesLocalBranchesAndSurfacesInvalidNames() throws {
        let sandbox = try makeSandbox()
        let repo = try makeRepository("project", in: sandbox)
        try seed(repo.root)
        let base = try revision("HEAD", in: repo.root)

        try repo.branch("feature/editor", create: true)
        XCTAssertEqual(try revision("refs/heads/feature/editor", in: repo.root), base)
        try repo.branch("feature/editor", create: false)
        XCTAssertEqual(try currentBranch(in: repo.root), "feature/editor")
        try commitFixtureFile("feature.txt", contents: "feature\n", in: repo.root)
        let feature = try revision("HEAD", in: repo.root)

        try repo.branch("main", create: false)
        XCTAssertEqual(try currentBranch(in: repo.root), "main")
        XCTAssertEqual(try revision("HEAD", in: repo.root), base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("feature.txt").path))

        try repo.branch("feature/editor", create: false)
        XCTAssertEqual(try revision("HEAD", in: repo.root), feature)
        XCTAssertEqual(try read("feature.txt", in: repo.root), "feature\n")
        XCTAssertThrowsError(try repo.branch("feature..invalid", create: true))
        XCTAssertThrowsError(try repo.branch("missing-branch", create: false))
        XCTAssertEqual(try currentBranch(in: repo.root), "feature/editor")
        XCTAssertEqual(try revision("HEAD", in: repo.root), feature)
        try assertStatus(repo, staged: [], unstaged: [])
    }

    func testKeepsOperationsAtTheSelectedRepositoryRoot() throws {
        let sandbox = try makeSandbox()
        let selected = try makeRepository("selected", in: sandbox)
        let other = try makeRepository("other", in: sandbox)
        let nested = selected.root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try commitFixtureFile("nested/inner.txt", contents: "original\n", in: selected.root)
        try write("selected\n", to: "shared.txt", in: selected.root)
        try write("other\n", to: "shared.txt", in: other.root)

        try selected.stage("shared.txt")
        try assertStatus(selected, staged: ["shared.txt"], unstaged: [])
        try assertStatus(other, staged: [], unstaged: ["shared.txt"])
        XCTAssertThrowsError(try selected.stage("../other/shared.txt"))

        try write("nested file\n", to: "inner.txt", in: nested)
        let nestedRepo = Repo(root: nested)
        XCTAssertThrowsError(try nestedRepo.status())
        XCTAssertThrowsError(try nestedRepo.stage("inner.txt"))

        try assertStatus(selected, staged: ["shared.txt"], unstaged: ["nested/inner.txt"])
        XCTAssertEqual(try git(["show", ":shared.txt"], in: selected.root), "selected\n")
        try assertStatus(other, staged: [], unstaged: ["shared.txt"])
        XCTAssertEqual(try read("shared.txt", in: other.root), "other\n")
    }

    func testFetchTargetsOriginAndPullFastForwardsTheCurrentBranch() throws {
        let (local, peer, _) = try makeRemoteFixture()
        let original = try revision("HEAD", in: local.root)
        let fetched = try publishFromPeer("incoming.txt", contents: "first update\n", in: peer)

        try git(["config", "--local", "branch.main.remote", "."], in: local.root)
        try local.fetch()
        XCTAssertEqual(try revision("refs/remotes/origin/main", in: local.root), fetched)
        XCTAssertEqual(try revision("HEAD", in: local.root), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.root.appendingPathComponent("incoming.txt").path))
        try git(["config", "--local", "branch.main.remote", "origin"], in: local.root)

        let latest = try publishFromPeer("incoming.txt", contents: "second update\n", in: peer)
        try local.pull()
        XCTAssertEqual(try currentBranch(in: local.root), "main")
        XCTAssertEqual(try revision("HEAD", in: local.root), latest)
        XCTAssertEqual(try read("incoming.txt", in: local.root), "second update\n")
        try assertStatus(local, staged: [], unstaged: [])
    }

    func testPullRejectsDivergenceEvenWhenRebaseIsConfigured() throws {
        let (local, peer, _) = try makeRemoteFixture()
        try commitFixtureFile("local.txt", contents: "local commit\n", in: local.root)
        let localHead = try revision("HEAD", in: local.root)
        let remoteHead = try publishFromPeer("remote.txt", contents: "remote commit\n", in: peer)
        XCTAssertNotEqual(localHead, remoteHead)
        try git(["config", "--local", "pull.rebase", "true"], in: local.root)

        XCTAssertThrowsError(try local.pull())
        XCTAssertEqual(try currentBranch(in: local.root), "main")
        XCTAssertEqual(try revision("HEAD", in: local.root), localHead)
        XCTAssertEqual(try read("local.txt", in: local.root), "local commit\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.root.appendingPathComponent("remote.txt").path))
        try assertStatus(local, staged: [], unstaged: [])
    }

    func testPushPublishesTheNamedBranchToTheSameNameOnOrigin() throws {
        let (local, _, origin) = try makeRemoteFixture()
        let original = try revision("HEAD", in: local.root)
        let branch = "feature/publish"
        try git(["switch", "-c", branch], in: local.root)
        try commitFixtureFile("feature.txt", contents: "feature to publish\n", in: local.root)
        let feature = try revision("HEAD", in: local.root)
        try git(["switch", "main"], in: local.root)

        try local.push(branch)

        XCTAssertEqual(try revision("refs/heads/\(branch)", in: origin), feature)
        XCTAssertEqual(try revision("refs/heads/main", in: origin), original)
        XCTAssertEqual(try currentBranch(in: local.root), "main")
        XCTAssertEqual(try revision("HEAD", in: local.root), original)
    }

    private func assertStatus(
        _ repo: Repo,
        staged: [String],
        unstaged: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let changes = try repo.status()
        XCTAssertEqual(changes.filter(\.staged).map(\.path).sorted(), staged.sorted(), file: file, line: line)
        XCTAssertEqual(changes.filter { !$0.staged }.map(\.path).sorted(), unstaged.sorted(), file: file, line: line)
    }

    private func patchLines(_ patch: String) -> [String] {
        patch.split(separator: "\n").map(String.init).filter { line in
            (line.hasPrefix("+") && !line.hasPrefix("+++")) || (line.hasPrefix("-") && !line.hasPrefix("---"))
        }
    }

    private func makeSandbox() throws -> URL {
        let sandbox = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Threadleaf-RepoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: false)
        addTeardownBlock {
            try FileManager.default.removeItem(at: sandbox)
        }
        return sandbox
    }

    private func makeRepository(_ name: String, in sandbox: URL) throws -> Repo {
        let root = sandbox.appendingPathComponent(name, isDirectory: true)
        try git(["init", "--quiet", "--initial-branch=main", "--template=", root.path], in: sandbox)
        try configure(root)
        return Repo(root: root)
    }

    private func configure(_ root: URL) throws {
        let settings = [
            ("user.name", "Threadleaf Tests"),
            ("user.email", "threadleaf-tests@example.invalid"),
            ("commit.gpgSign", "false"),
            ("core.hooksPath", "/dev/null"),
            ("core.autocrlf", "false"),
            ("protocol.allow", "never"),
            ("protocol.file.allow", "always")
        ]
        for (key, value) in settings {
            try git(["config", "--local", key, value], in: root)
        }
    }

    private func makeRemoteFixture() throws -> (local: Repo, peer: URL, origin: URL) {
        let sandbox = try makeSandbox()
        let origin = sandbox.appendingPathComponent("origin.git", isDirectory: true)
        try git(["init", "--bare", "--quiet", "--initial-branch=main", "--template=", origin.path], in: sandbox)

        let local = try makeRepository("local", in: sandbox)
        try seed(local.root)
        try git(["remote", "add", "origin", origin.path], in: local.root)
        try git(["push", "--set-upstream", "origin", "main"], in: local.root)

        let peer = sandbox.appendingPathComponent("peer", isDirectory: true)
        try git(["clone", "--quiet", "--template=", origin.path, peer.path], in: sandbox)
        try configure(peer)
        return (local, peer, origin)
    }

    private func seed(_ root: URL) throws {
        try commitFixtureFile("base.txt", contents: "base\n", in: root)
    }

    private func commitFixtureFile(_ path: String, contents: String, in root: URL) throws {
        try write(contents, to: path, in: root)
        try git(["--literal-pathspecs", "add", "--", path], in: root)
        try git(["commit", "-m", "Update \(path)"], in: root)
    }

    private func publishFromPeer(_ path: String, contents: String, in peer: URL) throws -> String {
        try commitFixtureFile(path, contents: contents, in: peer)
        try git(["push", "origin", "main"], in: peer)
        return try revision("HEAD", in: peer)
    }

    private func write(_ contents: String, to path: String, in root: URL) throws {
        try Data(contents.utf8).write(to: root.appendingPathComponent(path))
    }

    private func read(_ path: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func revision(_ ref: String, in root: URL) throws -> String {
        try git(["rev-parse", "--verify", ref], in: root).trimmingCharacters(in: .newlines)
    }

    private func currentBranch(in root: URL) throws -> String {
        try git(["symbolic-ref", "--short", "HEAD"], in: root).trimmingCharacters(in: .newlines)
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = directory
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ALLOW_PROTOCOL": "file",
            "GIT_TERMINAL_PROMPT": "0"
        ]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "Threadleaf.RepoTests.Git",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(arguments) in \(directory.path) failed\n\(text)"]
            )
        }
        return text
    }
}
