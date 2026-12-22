import SwiftUI

struct GraphRow: Identifiable {
    struct Edge {
        let from, to, color: Int
    }
    let id: String
    let parents: [String]
    let refs, author, date, subject: String
    let lane, color: Int
    let incoming: Bool
    let outgoing, passing: [Edge]
    var columns: Int { 1 + max(lane, (outgoing + passing).map { max($0.from,$0.to) }.max() ?? 0) }

    // Each live lane tracks a pending parent. The same parent only needs one lane.
    static func parse(_ raw: String) throws -> [GraphRow] {
        if raw.isEmpty { return [] }
        var fields = raw.components(separatedBy:"\0")
        if fields.last == "" { fields.removeLast() }
        guard fields.count.isMultiple(of:6) else { throw Notice("提交记录格式异常。") }
        var pending = [(id:String, color:Int)]()
        var rows = [GraphRow]()
        var next = 0
        for i in stride(from:0,to:fields.count,by:6) {
            let id = fields[i], parents = fields[i+1].split(separator:" ").map(String.init)
            let prior = pending
            let index = prior.firstIndex { $0.id == id }
            let lane = index ?? prior.count
            let color = index.map { prior[$0].color } ?? next
            if index == nil { next += 1 } else { pending.remove(at:lane) }
            var outgoing = [Edge]()
            for (n,parent) in parents.enumerated() {
                if let j = pending.firstIndex(where:{ $0.id == parent }) {
                    outgoing.append(.init(from:lane,to:j,color:pending[j].color))
                } else {
                    let slot = n == 0 ? lane : pending.count
                    let shade = n == 0 ? color : next
                    if n > 0 { next += 1 }
                    pending.insert((parent,shade),at:slot)
                    outgoing.append(.init(from:lane,to:slot,color:shade))
                }
            }
            let positions = Dictionary(uniqueKeysWithValues:pending.enumerated().map { ($0.element.id,$0.offset) })
            let passing = prior.enumerated().compactMap { (k,item) -> Edge? in
                guard k != index, let target = positions[item.id] else { return nil }
                return Edge(from:k,to:target,color:item.color)
            }
            rows.append(GraphRow(id:id,parents:parents,refs:fields[i+2],author:fields[i+3],
                date:fields[i+4],subject:fields[i+5],lane:lane,color:color,incoming:index != nil,
                outgoing:outgoing,passing:passing))
        }
        return rows
    }
}

enum HistoryScope:String,CaseIterable {
    case branch = "当前分支", all = "全部引用", file = "当前文件"
}

extension Repo {
    func historyPage(scope:HistoryScope, file:String?, anchors:[String], limit:Int) throws -> ([String],[GraphRow]) {
        var fixed = anchors
        if fixed.isEmpty {
            if scope == .all {
                fixed = try readGit(["rev-parse","--all"]).split(separator:"\n").map(String.init)
            }
            if let head = try? readGit(["rev-parse","--verify","HEAD"]).trimmingCharacters(in:.newlines), !head.isEmpty {
                fixed.append(head)
            }
        }
        guard !fixed.isEmpty else { return ([],[]) }
        var args = ["log","--topo-order","-z","--no-show-signature","--decorate=short","-\(limit)",
                    "--format=%H%x00%P%x00%D%x00%an%x00%ar%x00%s"] + fixed + ["--"]
        if scope == .file {
            guard let file else { throw Notice("请先打开文件。") }
            args.append(file)
        }
        return (fixed,try GraphRow.parse(readGit(args)))
    }

    func historyGraph(limit:Int = 150) throws -> [GraphRow] {
        var args = ["log","--topo-order","--all","-z","--no-show-signature","--decorate=short",
                    "-\(max(1,limit))","--format=%H%x00%P%x00%D%x00%an%x00%ar%x00%s"]
        if try readGit(["branch","--show-current"]).trimmingCharacters(in:.newlines).isEmpty {
            args.append("HEAD")
        }
        return try GraphRow.parse(run(args + ["--"]))
    }
}

struct GraphMark: View {
    let row: GraphRow
    let count: Int
    var body: some View {
        Canvas { context, size in
            let colors:[Color] = [.teal,.indigo,.orange,.pink,.blue,.green,.purple]
            func color(_ i:Int) -> Color { colors[i % colors.count] }
            let mid = size.height / 2
            func x(_ lane:Int) -> CGFloat { 8 + CGFloat(lane) * min(13,(size.width-16)/CGFloat(max(1,count-1))) }
            func stroke(_ a:Int,_ b:Int,_ y:CGFloat,_ end:CGFloat,_ c:Int) {
                var path = Path()
                path.move(to:CGPoint(x:x(a),y:y))
                let control = (y+end)/2
                path.addCurve(to:CGPoint(x:x(b),y:end),control1:CGPoint(x:x(a),y:control),control2:CGPoint(x:x(b),y:control))
                context.stroke(path,with:.color(color(c)),lineWidth:1.7)
            }
            for e in row.passing {
                stroke(e.from,e.from,0,mid,e.color)
                stroke(e.from,e.to,mid,size.height,e.color)
            }
            if row.incoming { stroke(row.lane,row.lane,0,mid,row.color) }
            for e in row.outgoing { stroke(e.from,e.to,mid,size.height,e.color) }
            let dot = Path(ellipseIn:CGRect(x:x(row.lane)-4,y:mid-4,width:8,height:8))
            context.fill(dot,with:.color(row.parents.count > 1 ? Color(nsColor:.windowBackgroundColor) : color(row.color)))
            context.stroke(dot,with:.color(color(row.color)),lineWidth:2)
        }.frame(width:min(100,CGFloat(max(1,count)-1)*13+20))
    }
}

struct GraphHistory: View {
    @Environment(\.workspaceAccent) private var accent
    @ObservedObject var p: Project
    var body: some View {
        let columns = p.state.history.map(\.columns).max() ?? 1
        LazyVStack(alignment:.leading,spacing:0) {
            ForEach(p.state.history.filter { p.filter.isEmpty || [$0.id,$0.subject,$0.author].joined(separator:" ").localizedCaseInsensitiveContains(p.filter) }) { row in
                Button {
                    p.historySelection = row.id
                    p.show(.commit(row.id))
                } label: {
                    HStack(spacing:7) {
                        GraphMark(row:row,count:columns)
                        VStack(alignment:.leading,spacing:3) {
                            if !row.refs.isEmpty {
                                Label(row.refs,systemImage:"arrow.triangle.branch").font(.caption.weight(.medium))
                                    .foregroundStyle(accent).lineLimit(1)
                            }
                            Text(row.subject.isEmpty ? "无提交说明":row.subject).lineLimit(1)
                            HStack(spacing:6) {
                                Text(row.id.prefix(8)).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                                Text(row.author).lineLimit(1)
                                Spacer(minLength:0)
                                Text(row.date).lineLimit(1)
                            }.font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.padding(.horizontal,3).frame(height:row.refs.isEmpty ? 48:65)
                        .background(p.historySelection == row.id ? accent.opacity(0.1):Color.clear)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help([row.refs,row.subject,row.author,row.date,row.id].filter{ !$0.isEmpty }.joined(separator:"\n"))
            }
        }
    }
}

struct RemoteAction: View {
    @Environment(\.workspaceAccent) private var accent
    let title, symbol, hint: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action:action) {
            HStack(spacing:5) {
                Image(systemName:symbol).font(.system(size:13,weight:.semibold)).foregroundStyle(accent)
                Text(title).font(.system(size:12,weight:.medium))
            }.frame(maxWidth:.infinity).frame(height:30)
                .background(hovering && enabled ? accent.opacity(0.12) : Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(.secondary.opacity(0.22)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }.help(hint)
    }
}
