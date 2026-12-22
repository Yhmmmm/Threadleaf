import SwiftUI
import XCTest
@testable import Threadleaf

final class ThemeTests: XCTestCase {
    func testOldAndInvalidValuesKeepExistingOptions() throws {
        for extra in ["", #","palette":"gone","accent":{"red":2,"green":0,"blue":0}"#] {
            let json = #"{"theme":"dark","family":"Menlo","size":19,"colors":{"modified":{"red":0,"green":1,"blue":0}}"# + extra + "}"
            let value = try JSONDecoder().decode(AppearanceOptions.self,from:Data(json.utf8))
            XCTAssertEqual(value.palette,.vscode)
            let saved = try JSONEncoder().encode(value)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with:saved) as? [String:Any])
            XCTAssertNil(fields["theme"])
            XCTAssertNil(fields["accent"])
            XCTAssertEqual(value.family,"Menlo")
            XCTAssertEqual(value.size,19)
            XCTAssertEqual(value.colors["modified"]?.hex,"#00FF00")
        }
    }

    @MainActor func testThemePersistenceAndReset() async throws {
        let domain = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { store.removePersistentDomain(forName:domain) }
        let prefs = Preferences(defaults:store)
        prefs.options.family = "Menlo"
        prefs.options.size = 18
        for kind in TreeStatusKind.allCases { prefs.options.colors[kind.rawValue] = RGB(hex:"379BCA") }
        let original = prefs.options
        for palette in WorkspaceTheme.allCases {
            prefs.options.palette = palette
            XCTAssertEqual(Preferences(defaults:store).options,prefs.options)
        }
        prefs.options.resetTheme()
        XCTAssertEqual(Preferences(defaults:store).options,original)
    }

    @MainActor func testLargeDocumentRecolorsExistingTokensAndCaret() async throws {
        let root = FileManager.default.temporaryDirectory
        let file = root.appendingPathComponent(UUID().uuidString + ".swift")
        let source = "let x = 1\n" + String(repeating:"// hello\n",count:12000)
        try Data(source.utf8).write(to:file)
        defer { try? FileManager.default.removeItem(at:file) }
        let coordinator = Editor.Coordinator(try Document(file,root:root))
        let view = NSTextView()
        view.string = source
        view.setSelectedRange(NSRange(location:3,length:0))
        let layout = try XCTUnwrap(view.layoutManager)
        coordinator.apply(.vscode,to:view)
        coordinator.paint(view,edited:true)
        func keyword() -> NSColor? {
            let attrs = layout.temporaryAttributes(atCharacterIndex:0,effectiveRange:nil)
            return coordinator.layoutManager(layout,shouldUseTemporaryAttributes:attrs,
                forDrawingToScreen:true,atCharacterIndex:0,effectiveRange:nil)?[.foregroundColor] as? NSColor
        }
        XCTAssertEqual(keyword(),WorkspaceTheme.vscode.colors.keyword)
        coordinator.apply(.github,to:view)
        XCTAssertEqual(keyword(),WorkspaceTheme.github.colors.keyword)
        XCTAssertEqual(view.insertionPointColor,WorkspaceTheme.github.colors.accent)
        XCTAssertEqual(view.string,source)
        XCTAssertEqual(view.selectedRange(),NSRange(location:3,length:0))
    }

    func testPaletteContrast() {
        func luminance(_ color:NSColor) -> Double {
            func linear(_ v:Double) -> Double { v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4) }
            return 0.2126*linear(color.redComponent) + 0.7152*linear(color.greenComponent) + 0.0722*linear(color.blueComponent)
        }
        for theme in WorkspaceTheme.allCases {
            let c = theme.colors
            let bg = luminance(c.background)
            XCTAssertGreaterThan(bg,0.9)
            for ink in [c.text,c.keyword,c.number,c.string,c.comment,c.accent] {
                let fg = luminance(ink)
                XCTAssertGreaterThanOrEqual((bg+0.05)/(fg+0.05),4.5,"\(theme) \(ink)")
            }
        }
    }
}
