import Foundation

struct LineInfo {
    let hash, author, subject: String
    let timestamp: TimeInterval
    let zone: String

    static func lineNumber(_ text: NSString, at index: Int) -> Int {
        let prefix = text.substring(to:min(max(0,index),text.length))
        return 1 + prefix.utf8.reduce(0) { $1 == 10 ? $0+1 : $0 }
    }

    static func count(_ text: String) -> Int {
        text.utf8.reduce(0) { $1 == 10 ? $0+1 : $0 } + (text.isEmpty || text.utf8.last == 10 ? 0 : 1)
    }

    static func parse(_ raw:String) throws -> LineInfo? {
        let lines = raw.split(separator:"\n")
        guard let hash = lines.first?.split(separator:" ").first else { throw Notice("无法读取行提交信息。") }
        if hash.allSatisfy({ $0 == "0" }) { return nil }
        func field(_ key:String) -> String {
            guard let value = lines.first(where:{ $0.hasPrefix(key+" ") }) else { return "" }
            return String(value.dropFirst(key.count+1))
        }
        guard let time = TimeInterval(field("author-time")), !field("author").isEmpty else {
            throw Notice("Git 未返回完整的作者和时间。")
        }
        return LineInfo(hash:String(hash),author:field("author"),subject:field("summary"),timestamp:time,zone:field("author-tz"))
    }

    var description: String {
        let format = DateFormatter()
        format.locale = Locale(identifier:"en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        if let hours = Int(zone.dropFirst().prefix(2)), let minutes = Int(zone.suffix(2)) {
            format.timeZone = TimeZone(secondsFromGMT:(zone.hasPrefix("-") ? -1:1)*(hours*3600+minutes*60))
        }
        return "作者　\(author)\n时间　\(format.string(from:Date(timeIntervalSince1970:timestamp)))\n提交　\(hash.prefix(12))\n\n\(subject)"
    }
}
