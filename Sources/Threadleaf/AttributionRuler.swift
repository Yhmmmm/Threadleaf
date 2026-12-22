import AppKit

struct Attribution {
    let author: String
    let day: String
    let color: Int
    struct Span {
        let lines: Range<Int>
        let credit: Attribution?
    }

    // Incremental blame emits blocks out of order and metadata only once per hash.
    static func decode(_ raw:String) throws -> [Span] {
        let format = DateFormatter()
        format.locale = Locale(identifier:"en_US_POSIX")
        format.dateFormat = "yyyy/M/d"
        var authors = [String:Attribution]()
        var spans = [Span]()
        var hash = "", name = "", zone = "", start = 0, count = 0
        var stamp: TimeInterval?
        for line in raw.split(separator:"\n") {
            if hash.isEmpty {
                let parts = line.split(separator:" ")
                guard parts.count == 4, let n = Int(parts[2]), let c = Int(parts[3]), n > 0, c > 0, c <= Int.max-n else {
                    throw Notice("无法读取行归属范围。")
                }
                hash = String(parts[0]); start = n; count = c
                name = ""; stamp = nil; zone = ""
            } else if line.hasPrefix("author ") { name = String(line.dropFirst(7)) }
            else if line.hasPrefix("author-time ") { stamp = TimeInterval(line.dropFirst(12)) }
            else if line.hasPrefix("author-tz ") { zone = String(line.dropFirst(10)) }
            else if line.hasPrefix("filename ") {
                if !hash.allSatisfy({ $0 == "0" }), authors[hash] == nil {
                    guard let stamp, !name.isEmpty else { throw Notice("提交作者信息不完整。") }
                    let sign = zone.hasPrefix("-") ? -1 : 1
                    let hours = Int(zone.dropFirst().prefix(2)) ?? 0
                    let minutes = Int(zone.suffix(2)) ?? 0
                    format.timeZone = TimeZone(secondsFromGMT:sign * (hours*3600 + minutes*60))
                    let day = format.string(from:Date(timeIntervalSince1970:stamp))
                    authors[hash] = Attribution(author:name,day:day,color:(Int(hash.prefix(2),radix:16) ?? 0) % 5)
                }
                spans.append(Span(lines:start..<(start+count),credit:authors[hash]))
                hash = ""
            }
        }
        guard hash.isEmpty else { throw Notice("读取行归属时输出不完整。") }
        return spans.sorted { $0.lines.lowerBound < $1.lines.lowerBound }
    }
}

final class AttributionRuler: NSRulerView {
    private var starts = [0]
    private var blocks = [Attribution.Span]()
    private var pending: Task<Void,Never>?
    private var status = ""
    private var expanded = false
    private var displayedHead: String?
    private var numberWidth: CGFloat = 42
    override var isFlipped: Bool { true }
    override var requiredThickness: CGFloat { numberWidth + (expanded ? 152:0) }

    init(scroll:NSScrollView, view:NSTextView) {
        super.init(scrollView:scroll,orientation:.verticalRuler)
        clipsToBounds = true
        clientView = view
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(redraw),name:NSView.boundsDidChangeNotification,object:scroll.contentView)
        NotificationCenter.default.addObserver(self,selector:#selector(redraw),name:NSView.frameDidChangeNotification,object:view)
    }

    required init(coder:NSCoder) { fatalError("programmatic ruler") }
    deinit { pending?.cancel() }
    @objc func redraw() { needsDisplay = true }

    func load(_ doc:Document, edited:Bool = false, head:String? = nil) {
        let text = doc.text
        if !edited && displayedHead == head && expanded == doc.showAuthors { return }
        if let head { displayedHead = head }
        pending?.cancel()
        expanded = doc.showAuthors
        blocks = []
        starts = [0]
        for (i,unit) in text.utf16.enumerated() where unit == 10 { starts.append(i+1) }
        numberWidth = max(40,CGFloat(String(starts.count).count)*8+16)
        ruleThickness = requiredThickness
        status = expanded ? "正在读取…" : ""
        needsDisplay = true
        guard expanded else { return }
        let root = doc.root
        let path = String(doc.url.path.dropFirst(root.path == "/" ? 1 : root.path.count+1))
        pending = Task { @MainActor [weak self] in
            if edited { try? await Task.sleep(for:.milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority:.utility) {
                Result { try Repo(root:root).attributions(path:path,contents:text) }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .success(let spans): self.blocks = spans; self.status = ""; self.toolTip = nil
            case .failure(let error): self.status = "无法读取"; self.toolTip = error.localizedDescription
            }
            self.needsDisplay = true
        }
    }

    private func index(beforeOrAt key:Int, count:Int, value:(Int)->Int) -> Int {
        var a = 0, b = count
        while a < b {
            let middle = (a+b)/2
            if value(middle) <= key { a = middle + 1 } else { b = middle }
        }
        return a - 1
    }

    override func draw(_ dirtyRect:NSRect) {
        ((clientView as? NSTextView)?.backgroundColor ?? .textBackgroundColor).setFill()
        bounds.fill()
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        bounds.fill()
        guard let view = clientView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx:-origin.x,dy:-origin.y)
        let range = layout.glyphRange(forBoundingRect:visible,in:container)
        let selected = index(beforeOrAt:view.selectedRange().location,count:starts.count) { starts[$0] }
        let font = NSFont.monospacedDigitSystemFont(ofSize:11.5,weight:.regular)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func drawRow(_ i:Int,_ rect:NSRect) {
            let r = convert(rect.offsetBy(dx:origin.x,dy:origin.y),from:view)
            guard r.maxY >= 0, r.minY <= bounds.maxY else { return }
            let y = floor(r.midY - (font.ascender-font.descender)/2)
            func label(_ text:String,_ x:CGFloat,_ width:CGFloat,_ align:NSTextAlignment,_ color:NSColor) {
                style.alignment = align
                (text as NSString).draw(in:NSRect(x:x,y:y,width:width,height:ceil(r.height)+2),
                    withAttributes:[.font:font,.foregroundColor:color,.paragraphStyle:style])
            }
            if expanded {
                let k = index(beforeOrAt:i+1,count:blocks.count) { blocks[$0].lines.lowerBound }
                let credit = k >= 0 && blocks[k].lines.contains(i+1) ? blocks[k].credit : nil
                let shade = credit.map { 0.09 + Double($0.color)*0.042 } ?? 0.04
                view.insertionPointColor.withAlphaComponent(shade).setFill()
                NSRect(x:0,y:r.minY,width:152,height:r.height).fill()
                if let credit {
                    label(credit.day,7,72,.left,.secondaryLabelColor)
                    label(credit.author,81,66,.left,.labelColor)
                } else {
                    label(status.isEmpty ? "尚未提交" : status,8,135,.left,.secondaryLabelColor)
                }
            }
            label(String(i+1),bounds.width-numberWidth,numberWidth-9,.right,i == selected ? view.insertionPointColor : .secondaryLabelColor)
        }
        layout.enumerateLineFragments(forGlyphRange:range) { [self] rect,_,_,glyphs,_ in
            let offset = layout.characterIndexForGlyph(at:glyphs.location)
            let i = index(beforeOrAt:offset,count:starts.count) { starts[$0] }
            if i >= 0 && starts[i] == offset { drawRow(i,rect) }
        }
        if layout.extraLineFragmentTextContainer === container,
           starts.last == (view.string as NSString).length {
            drawRow(starts.count-1,layout.extraLineFragmentRect)
        }
        NSColor.separatorColor.setFill()
        NSRect(x:bounds.width-1,y:0,width:1,height:bounds.height).fill()
    }
}
