import XCTest
@testable import Threadleaf

final class FileIndexTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:root) }
        return root
    }

    func testRankPathsAndExclusions() throws {
        let root = try fixture(), fm = FileManager.default
        for path in ["src/订单/Test.swift","test.swift.bak",".ignored/秘密.txt",".git/config","src/.git/internal",".DS_Store"] {
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data().write(to:file)
        }
        try Data(".ignored/".utf8).write(to:root.appendingPathComponent(".gitignore"))
        try fm.createSymbolicLink(at:root.appendingPathComponent("alias"),withDestinationURL:root)
        let index = FileIndex(root:root)
        XCTAssertEqual(index.count,4)
        XCTAssertEqual(index.search("TEST.swift").first?.lastPathComponent,"Test.swift")
        XCTAssertEqual(index.search("  订单  sRc/ .SwIfT ").map(\.lastPathComponent),["Test.swift"])
        XCTAssertEqual(index.search("秘密").map(\.lastPathComponent),["秘密.txt"])
        XCTAssertTrue(index.search("  ").isEmpty)
        XCTAssertTrue(index.search("internal").isEmpty)
    }

    @MainActor func testCacheAndRefresh() async throws {
        let root = try fixture(), cache = FileIndexCache()
        let file = root.appendingPathComponent("hello")
        try Data().write(to:file)
        let first = await cache.prepare(root:root,version:0).value
        XCTAssertEqual(first.count,1)
        try FileManager.default.removeItem(at:file)
        let warm = await cache.prepare(root:root,version:0).value
        XCTAssertEqual(warm.search("hello").count,1)
        let updated = await cache.prepare(root:root,version:1).value
        XCTAssertTrue(updated.search("hello").isEmpty)
    }

    func testTenThousandFiles() throws {
        let root = try fixture()
        for n in 0..<10000 {
            try Data().write(to:root.appendingPathComponent("item-\(n).swift"))
        }
        let start = Date()
        let index = FileIndex(root:root)
        let built = Date()
        XCTAssertEqual(index.count,10000)
        XCTAssertEqual(index.search("item").count,120)
        XCTAssertEqual(index.search("item-9999.swift").first?.lastPathComponent,"item-9999.swift")
        let queries = ["item", "9999", "item 82", ".swift", "not-found"]
        var durations = [Double]()
        for n in 0..<30 {
            let before = Date()
            _ = index.search(queries[n % queries.count])
            durations.append(Date().timeIntervalSince(before)*1000)
        }
        let mean = durations.reduce(0,+)/Double(durations.count)
        print("INDEX 10000 build-ms=\(built.timeIntervalSince(start)*1000) mean-ms=\(mean) p95-ms=\(durations.sorted()[28])")
        XCTAssertLessThan(mean,50)
    }
}
