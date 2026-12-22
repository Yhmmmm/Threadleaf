import XCTest
@testable import Threadleaf

final class PreviewTests: XCTestCase {
    func testFormats() {
        for name in ["README.md","readme.MARKDOWN","notes.mdown","example.mdx"] {
            XCTAssertEqual(PreviewFormat(URL(fileURLWithPath:name)),.markdown)
        }
        for name in ["test.HTM","test.html","test.xhtml"] {
            XCTAssertEqual(PreviewFormat(URL(fileURLWithPath:name)),.html)
        }
        XCTAssertEqual(PreviewFormat(URL(fileURLWithPath:"diagram.svg")),.svg)
        XCTAssertNil(PreviewFormat(URL(fileURLWithPath:"code.swift")))
    }

    func testMarkdown() throws {
        let page = try PreviewFormat.markdown.render("""
        # 测试文档

        | A | B |
        |---|---|
        | 1 | 2 |

        - [x] 已完成
        - [ ] 待办

        ```html
        <b>Hello</b>
        ```
        """)
        for token in ["<h1>测试文档</h1>","<table>","checkbox","checked","&lt;b&gt;Hello&lt;/b&gt;"] {
            XCTAssertTrue(page.contains(token),token)
        }
        XCTAssertTrue(try PreviewFormat.markdown.render("").contains("<body>"))
    }

    func testHTMLAndSVG() throws {
        let page = try PreviewFormat.html.render("<h1>标题</h1>")
        XCTAssertTrue(page.hasSuffix("<h1>标题</h1>"))
        XCTAssertTrue(page.contains("default-src 'none'"))
        let svg = try PreviewFormat.svg.render("<svg></svg>")
        XCTAssertTrue(svg.contains("data:image/svg+xml;base64,"))
        XCTAssertFalse(svg.contains("<svg>"))
    }

    func testLocalAssetsAndUnsavedChanges() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let file = root.appendingPathComponent("中文 文档.md")
        try Data("old".utf8).write(to:file)
        let doc = try Document(file,root:root)
        doc.text = "# 草稿"
        doc.displayMode = .split
        XCTAssertTrue(try XCTUnwrap(doc.previewFormat).render(doc.text).contains("<h1>草稿</h1>"))
        XCTAssertTrue(doc.dirty)
        XCTAssertEqual(try String(contentsOf:file),"old")
        let base = PreviewAssets.base(for:file,root:root)
        let css = root.appendingPathComponent("示例 样式.css")
        try Data("body{}".utf8).write(to:css)
        let request = try XCTUnwrap(URL(string:"示例 样式.css",relativeTo:base)?.absoluteURL)
        let (data,type) = try PreviewAssets.read(request,root:root)
        XCTAssertEqual(data,Data("body{}".utf8))
        XCTAssertEqual(type,"text/css")
        try fm.createSymbolicLink(at:root.appendingPathComponent("alias.css"),withDestinationURL:css)
        for path in ["alias.css","中文 文档.md",".git/style.css","https://example.invalid/test.css","threadleaf://other/test.css"] {
            let invalid = try XCTUnwrap(URL(string:path,relativeTo:base)?.absoluteURL)
            XCTAssertThrowsError(try PreviewAssets.read(invalid,root:root))
        }
    }
}
