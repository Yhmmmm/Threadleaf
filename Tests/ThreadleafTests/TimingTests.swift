import XCTest
@testable import Threadleaf

final class TimingTests: XCTestCase {
    func testSearchPerformance() async throws {
        guard let base = ProcessInfo.processInfo.environment["THREADLEAF_FIXTURE"] else { throw XCTSkip("opt-in") }
        let root = URL(fileURLWithPath:base).resolvingSymlinksInPath()
        let project = SearchRoot(url:root,label:"service-b",revision:0,drafts:[:],group:"",included:true)
        for i in 0..<20 {
            for (label,key) in [("early","firstkey"),("late","tailkey"),("miss","absent-key")] {
                let start = DispatchTime.now().uptimeNanoseconds
                try await FindRequest(text:key,mode:.text).run([project],current:nil,recent:[]) { hits,note in
                    print("METRIC",label+(note == "搜索中…" ? "-first":"-total"),i,Double(DispatchTime.now().uptimeNanoseconds-start)/1e6,hits.count == (label == "miss" ? 0:1) ? 0:1)
                }
            }
        }
        let stress = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("stress")
        let start = DispatchTime.now().uptimeNanoseconds
        let patch = try Repo(root:stress).diff("d000/f000002.txt",staged:false)
        XCTAssertTrue(patch.contains("已截断"))
        print("METRIC stress-patch 0",Double(DispatchTime.now().uptimeNanoseconds-start)/1e6,patch.utf8.count)
        let index = FileIndex(root:stress,excludingIgnored:true)
        XCTAssertEqual(index.count,100000)
    }

    func testSamples() throws {
        guard let base = ProcessInfo.processInfo.environment["THREADLEAF_FIXTURE"] else { throw XCTSkip("opt-in") }
        let root = URL(fileURLWithPath:base).resolvingSymlinksInPath()
        let repo = Repo(root: root)
        let file = root.appendingPathComponent("src/orders.py")
        let index = FileIndex(root:root)
        for i in 0..<20 {
            func measureOne(_ name:String, _ work:() throws -> Bool) rethrows {
                let start = DispatchTime.now().uptimeNanoseconds
                let ok = try work()
                print("METRIC",name,i,Double(DispatchTime.now().uptimeNanoseconds-start)/1e6,ok ? 0:1)
            }
            let project = SearchRoot(url:root,label:"service-b",revision:0,drafts:[:],group:"",included:true)
            try measureOne("direct") {
                let hit = try FindRequest(text:"service-b/src/orders.py:128:9").direct([project],current:nil).1
                let text = try Document(file,root:root).text
                return hit.first?.place.range(in:text).1 == 128
            }
            measureOne("index") { FileIndex(root:root).count >= 10000 }
            measureOne("warm") { index.search("orders").first?.lastPathComponent == "orders.py" }
            try measureOne("open") { try Document(file,root:root).text.contains("00128 new") }
            try measureOne("diff") { try repo.diff("d000/f000000.txt",staged:false).contains("@@") }
            try measureOne("state") { try Snapshot(repo:repo,complete:false).changes.count == 51 }
        }
    }
}
