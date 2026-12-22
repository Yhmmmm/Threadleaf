import AppKit

struct Place: Equatable, Sendable {
    var path: String
    var line = 1
    var column = 1
    var end: Int?
    var version: String?
    static func parse(_ raw:String, literal: (String)->Bool) throws -> Place {
        let lines = raw.components(separatedBy:"\n")
        var value = lines[0].trimmingCharacters(in:.whitespacesAndNewlines)
        if value.first == "[" && value.last == ")", let link = value.range(of:"](") {
            value = String(value[link.upperBound...].dropLast()).trimmingCharacters(in:CharacterSet(charactersIn:"<>"))
            value = value.removingPercentEncoding ?? value
        }
        value = value.trimmingCharacters(in:CharacterSet(charactersIn:"\u{60}"))
        guard !value.contains("://"), !value.utf8.contains(0) else { throw Notice("仅支持本地位置。") }
        var place = Place(path:value)
        if lines.count > 1 && lines[1].hasPrefix("版本：") { place.version = String(lines[1].dropFirst(3)) }
        guard !literal(value) else { return place }
        let pattern = try NSRegularExpression(pattern:#"(?:#L(\d+)(?:-L(\d+))?|:(\d+)(?::(\d+))?)$"#)
        let ns = value as NSString
        if let m = pattern.firstMatch(in:value,range:NSRange(location:0,length:ns.length)) {
            func number(_ i:Int) throws -> Int? {
                guard m.range(at:i).location != NSNotFound else { return nil }
                guard let n = Int(ns.substring(with:m.range(at:i))), n>0 else { throw Notice("行列从 1 开始。") }
                return n
            }
            place.path = ns.substring(to:m.range.location)
            place.line = try number(1) ?? number(3) ?? 1
            place.column = try number(4) ?? 1
            place.end = try number(2)
            if let end = place.end, end < place.line { throw Notice("范围终点早于起点。") }
        }
        return place
    }

    // Locations count grapheme clusters. NSTextView stores UTF-16 offsets.
    func range(in text:String) -> (NSRange,Int,Int,Bool) {
        let ns = text as NSString
        var start = 0, n = 1
        func next(_ from:Int) -> Int? {
            let r = ns.range(of:"\n",range:NSRange(location:from,length:ns.length-from))
            return r.location == NSNotFound ? nil : NSMaxRange(r)
        }
        while n < line, let position = next(start) { start = position; n += 1 }
        func tail(_ pos:Int) -> Int {
            guard let after = next(pos) else { return ns.length }
            return after > pos+1 && ns.character(at:after-2) == 13 ? after-2 : after-1
        }
        let string = ns.substring(with:NSRange(location:start,length:tail(start)-start))
        let prefix = string.prefix(column-1)
        let location = start + prefix.utf16.count
        var last = n, finish = location
        if let end {
            while last < end, let position = next(start) { start = position; last += 1 }
            finish = tail(start)
        }
        return (NSRange(location:location,length:max(0,finish-location)),n,prefix.count+1,
                n != line || prefix.count+1 != column || (end != nil && last != end))
    }
}

func copyText(_ value:String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value,forType:.string)
}

extension Document {
    var relative: String { String(id.dropFirst(root.path == "/" ? 1:root.path.count+1)) }
    func reference(project:String, includeText:Bool) -> String {
        let ns = text as NSString
        let range = NSIntersectionRange(selection,NSRange(location:0,length:ns.length))
        let first = LineInfo.lineNumber(ns,at:range.location)
        let last = LineInfo.lineNumber(ns,at:max(range.location,NSMaxRange(range)-1))
        let marker = "#L\(first)" + (last > first ? "-L\(last)" : "")
        let header = project + "/" + relative + marker
        guard includeText else { return header }
        return header + "\n版本：" + (dirty ? "未保存":"磁盘") + "\n" + ns.substring(with:range)
    }

    @MainActor func position(_ place:Place) {
        let (range,row,col,clamped) = place.range(in:text)
        selection = range
        line = row
        column = col
        scrollPoint = nil
        view?.setSelectedRange(range)
        view?.scrollRangeToVisible(range)
        if let view { view.window?.makeFirstResponder(view) }
        if clamped { owner?.notice = "位置越界，已到第 \(row) 行第 \(col) 列" }
    }
}

struct Reading {
    let root:String
    let file:String?
    let selection:NSRange
    let scroll:NSPoint?
    let review:ReviewTarget?
    let row:Int?
    let filter:String
    let history:Bool
    let query:String
    let search:FinderMode?
    let request:FindRequest
    @MainActor init(_ p:Project) {
        root = p.id
        file = p.selected?.id
        selection = p.selected?.selection ?? NSRange(location:0,length:0)
        scroll = p.selected?.view?.enclosingScrollView?.contentView.bounds.origin ?? p.selected?.scrollPoint
        review = p.preview == nil ? nil : p.review
        row = p.patchRow
        filter = p.filter
        history = p.historyVisible
        query = p.query
        search = p.workspace?.finder
        request = p.workspace?.request ?? FindRequest()
    }
}

extension Workspace {
    func label(_ p: Project) -> String {
        let others = projects.filter { $0 !== p && $0.name == p.name }
        guard !others.isEmpty else { return p.name }
        let parts = p.root.pathComponents
        for n in 2...max(2,parts.count) {
            let suffix = parts.suffix(n)
            if !others.contains(where:{ $0.root.pathComponents.suffix(n).elementsEqual(suffix) }) {
                return suffix.filter { $0 != "/" }.joined(separator:"/")
            }
        }
        return p.name
    }

    func record() {
        guard let current, !restoring else { return }
        back.append(Reading(current))
        if back.count > 100 { back.removeFirst() }
        forward.removeAll()
    }

    func travel(_ previous:Bool) {
        guard let current, let old = previous ? back.popLast():forward.popLast(),
              let p = projects.first(where: { $0.id == old.root }) else { return }
        if previous { forward.append(Reading(current)) } else { back.append(Reading(current)) }
        restoring = true
        defer { restoring = false }
        if current !== p { select(p) }
        p.preview = nil
        p.query = old.query
        p.historyVisible = old.history
        p.filter = old.filter
        p.cancelOpening()
        if let file = old.file {
            if let doc = p.docs.first(where:{ $0.id == file }) {
                p.selected = doc
                let length = (doc.text as NSString).length
                let start = min(old.selection.location,length)
                doc.selection = NSRange(location:start,length:min(old.selection.length,length-start))
                doc.scrollPoint = old.scroll
                if let view = doc.view {
                    view.setSelectedRange(doc.selection)
                    if let point = old.scroll { view.enclosingScrollView?.contentView.scroll(to:point) }
                    view.window?.makeFirstResponder(view)
                }
            } else { p.open(URL(fileURLWithPath:file)) }
        } else { p.selected = nil }
        if let target = old.review { p.show(target,remember:false,row:old.row) }
        request = old.request
        finder = old.search
    }
}

extension Project {
    func cancelOpening() { opening?.cancel(); opening = nil }
    func navigate(_ url:URL, to place:Place? = nil, temporary:Bool = false) {
        guard !changingFiles else { return }
        cancelOpening()
        let base = root
        let source = workspace?.current
        let activeFinder = workspace?.finder
        let existing = docs.first(where:{ $0.id == url.path })
        opening = Task {
            do {
                let doc: Document
                if let existing { doc = existing }
                else { doc = try await Task.detached(priority:.userInitiated) { try Document(url,root:base) }.value }
                guard !Task.isCancelled, !changingFiles, let w = workspace, w.projects.contains(where:{$0 === self}), w.current === source, w.finder == activeFinder else { return }
                if place?.version == "磁盘", doc.dirty { throw Notice("当前有未保存草稿，无法直接套用磁盘行号。") }
                if let version = place?.version, version != "磁盘" && !(version == "未保存" && doc.dirty) {
                    throw Notice("此版本已失效，请重新选择。")
                }
                w.record()
                w.restoring = true
                if w.current !== self { w.select(self) }
                w.restoring = false
                w.finder = nil
                if temporary, let last = transient, last !== doc, !last.dirty, !last.saving, !last.external { close(last) }
                if let restored = docs.first(where:{ $0.id == doc.id && $0 !== doc }) {
                    selected = restored; preview = nil
                    if let place { restored.position(place) }
                    return
                }
                if existing == nil { attach(doc); transient = temporary ? doc:nil }
                else if !temporary && transient === doc { transient = nil }
                preview = nil
                selected = doc
                notice = ""
                if let place { doc.position(place) }
                else if let view = doc.view { view.window?.makeFirstResponder(view) }
            } catch {
                if !Task.isCancelled { workspace?.current?.error = error.localizedDescription }
            }
        }
    }
}
