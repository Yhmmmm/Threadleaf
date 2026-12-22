import SwiftUI
@preconcurrency import WebKit
import JavaScriptCore

enum DisplayMode { case source, split, preview }

enum PreviewFormat {
    case markdown, html, svg

    init?(_ file: URL) {
        switch file.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdx": self = .markdown
        case "html", "htm", "xhtml": self = .html
        case "svg": self = .svg
        default: return nil
        }
    }

    private static let policy = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline' threadleaf:; img-src threadleaf: data:; font-src threadleaf: data:; form-action 'none'; base-uri 'none'">
        """
    private static let style = """
        <style>
        :root{color-scheme:light dark;--line:#d8dee4;--soft:#f5f7f9;--link:#086f7b}
        @media(prefers-color-scheme:dark){:root{--line:#43464b;--soft:#282b30;--link:#60cfcb}}
        body{font:15px/1.65 -apple-system,sans-serif;max-width:820px;margin:auto;padding:22px 6% 64px;overflow-wrap:anywhere}
        h1,h2,h3,h4{line-height:1.3;margin:1.4em 0 .65em}h1,h2{border-bottom:1px solid var(--line);padding-bottom:.32em}
        h1{font-size:1.85em}h2{font-size:1.45em}body>:first-child{margin-top:0}
        a{color:var(--link)}blockquote{margin:1em 0;padding:0 1em;border-left:4px solid var(--line);opacity:.82}
        code,pre{font: .9em/1.55 ui-monospace,Menlo,monospace;background:var(--soft);border-radius:5px}
        code{padding:.15em .35em}pre{overflow:auto;padding:14px}pre code{padding:0;font:inherit}
        table{border-collapse:collapse;display:block;overflow:auto}th,td{border:1px solid var(--line);padding:6px 12px}
        th,tr:nth-child(even){background:var(--soft)}img{max-width:100%;height:auto}
        hr{border:0;border-top:1px solid var(--line)}ul,ol{padding-left:1.6em}input{accent-color:var(--link)}
        </style>
        """

    func render(_ source: String) throws -> String {
        switch self {
        case .html: return Self.policy + source
        case .svg:
            let data = Data(source.utf8).base64EncodedString()
            return Self.policy + """
            <style>body{margin:0;display:grid;place-items:center;min-height:100vh}img{max-width:100%;max-height:100vh}</style>
            <img alt="SVG" src="data:image/svg+xml;base64,\(data)">
            """
        case .markdown:
            guard let library = Self.marked, let context = JSContext() else {
                throw Notice("无法载入 Markdown 解析器。")
            }
            context.evaluateScript(library)
            guard let parse = context.objectForKeyedSubscript("marked")?.objectForKeyedSubscript("parse"),
                  let output = parse.call(withArguments:[source]), output.isString, let html = output.toString() else {
                throw Notice("无法解析 Markdown 文档。")
            }
            return Self.policy + Self.style + "<body>" + html + "</body>"
        }
    }

    private static let marked: String? = {
        let path = Bundle.main.url(forResource:"marked.umd",withExtension:"js",subdirectory:"Marked")
            ?? Bundle.module.url(forResource:"marked.umd",withExtension:"js",subdirectory:"Marked")
        return path.flatMap { try? String(contentsOf:$0,encoding:.utf8) }
    }()
}

struct DocumentPane: View {
    @ObservedObject var doc: Document
    let locked: Bool
    let head: String
    @State private var fraction: CGFloat = 0.5

    var body: some View {
        GeometryReader { geometry in
            let split = doc.displayMode == .split
            let hidden = doc.displayMode == .preview
            let width = max(1,geometry.size.width - 7)
            let editorWidth = split ? width * fraction : geometry.size.width
            HStack(spacing:0) {
                Editor(doc:doc,locked:locked || hidden,head:head)
                    .frame(width:editorWidth)
                    .frame(width:hidden ? 0 : editorWidth).clipped()
                    .accessibilityHidden(hidden).allowsHitTesting(!hidden)
                if split {
                    Grip(vertical:true,label:"源码栏宽度",value:editorWidth) {
                        fraction = max(0.22,min(0.78,$0 / width))
                    }
                }
                if doc.displayMode != .source, let format = doc.previewFormat {
                    RenderedDocument(format:format,root:doc.root,url:doc.url,source:doc.text)
                }
            }
        }
    }
}

private struct RenderedDocument: View {
    let format: PreviewFormat
    let root: URL
    let url: URL
    let source: String
    @State private var html: String?
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let failure { Text(failure).foregroundStyle(.secondary) }
            else if let html { PreviewWebView(root:root,file:url,html:html) }
            else { ProgressView().controlSize(.small) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .task(id:source) {
            do {
                if html != nil { try await Task.sleep(for:.milliseconds(160)) }
                let rendered = try await Task.detached(priority:.userInitiated) { try format.render(source) }.value
                try Task.checkCancellation()
                html = rendered
                failure = nil
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

final class PreviewAssets: NSObject, WKURLSchemeHandler {
    let root: URL
    init(root: URL) { self.root = root }
    private var loads: [ObjectIdentifier:Task<Void,Never>] = [:]

    nonisolated static func base(for file: URL, root: URL) -> URL {
        let path = file.pathComponents.dropFirst(root.pathComponents.count)
        return path.reduce(URL(string:"threadleaf://project/")!) { $0.appendingPathComponent($1,isDirectory:false) }
    }

    nonisolated static func read(_ request: URL, root: URL) throws -> (Data,String) {
        let types = ["css":"text/css","png":"image/png","jpg":"image/jpeg","jpeg":"image/jpeg","gif":"image/gif",
                     "webp":"image/webp","svg":"image/svg+xml","avif":"image/avif","ico":"image/x-icon",
                     "woff":"font/woff","woff2":"font/woff2","ttf":"font/ttf","otf":"font/otf"]
        let parts = request.pathComponents.dropFirst()
        guard request.scheme == "threadleaf", request.host == "project",
              let type = types[request.pathExtension.lowercased()],
              !parts.contains(where:{ $0 == ".." || $0.lowercased() == ".git" || $0.contains("/") || $0.contains("\0") })
        else { throw URLError(.noPermissionsToReadFile) }
        let file = parts.reduce(root) { $0.appendingPathComponent($1,isDirectory:false) }
        guard file.resolvingSymlinksInPath().path == file.path,
              file.standardizedFileURL.pathComponents.starts(with:root.pathComponents),
              try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true
        else { throw URLError(.noPermissionsToReadFile) }
        let input = try FileHandle(forReadingFrom:file)
        defer { try? input.close() }
        let limit = 16 * 1024 * 1024
        let data = try input.read(upToCount:limit+1) ?? Data()
        guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        return (data,type)
    }

    @MainActor func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        let root = root
        loads[id] = Task { @MainActor [weak self] in
            defer { self?.loads[id] = nil }
            do {
                guard let url = task.request.url else { throw URLError(.badURL) }
                let (data,type) = try await Task.detached { try Self.read(url,root:root) }.value
                guard !Task.isCancelled else { return }
                task.didReceive(URLResponse(url:url,mimeType:type,expectedContentLength:data.count,textEncodingName:nil))
                task.didReceive(data)
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }
    @MainActor func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        loads.removeValue(forKey:ObjectIdentifier(task))?.cancel()
    }
}

struct PreviewWebView: NSViewRepresentable {
    let root: URL
    let file: URL
    let html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        var base: URL?
        var scrollY: Double = 0
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            let local = url == base || url?.absoluteString == "about:blank"
            decisionHandler(action.targetFrame?.isMainFrame == true && local && action.navigationType == .other ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if scrollY > 0 { webView.evaluateJavaScript("window.scrollTo(0,\(scrollY))") }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(PreviewAssets(root:root),forURLScheme:"threadleaf")
        let view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = context.coordinator
        view.setAccessibilityLabel("文档预览")
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.lastHTML != html else { return }
        let initial = coordinator.lastHTML == nil
        coordinator.lastHTML = html
        let base = PreviewAssets.base(for:file,root:root)
        coordinator.base = base
        if initial { view.loadHTMLString(html,baseURL:base); return }
        view.evaluateJavaScript("window.scrollY") { [weak view] value,_ in
            guard coordinator.lastHTML == html else { return }
            coordinator.scrollY = value as? Double ?? 0
            view?.loadHTMLString(html,baseURL:base)
        }
    }
}
