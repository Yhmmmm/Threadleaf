import XCTest
import SwiftUI
@testable import Threadleaf

final class PreferencesTests: XCTestCase {
    func testHexColors() {
        XCTAssertEqual(RGB(hex:"#1aFF40")?.hex, "#1AFF40")
        XCTAssertEqual(RGB(hex:"FF00BB")?.hex, "#FF00BB")
        XCTAssertNil(RGB(hex:"12345"))
        XCTAssertNil(RGB(hex:"-12345"))
        XCTAssertNil(RGB(hex:"#FFzz00"))
    }

    func testMissingKeysKeepStoredSettings() throws {
        let data = Data(#"{"size":19,"theme":"dark"}"#.utf8)
        let saved = try JSONDecoder().decode(AppearanceOptions.self,from:data)
        XCTAssertEqual(saved.size,19)
        XCTAssertEqual(saved.palette,.vscode)
        XCTAssertEqual(saved.family,"")
        XCTAssertTrue(saved.colors.isEmpty)
    }

    @MainActor func testSettingsRoundTrip() async throws {
        let key = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { store.removePersistentDomain(forName:key) }
        store.set(288,forKey:"sidebarWidth")
        let p = Preferences(defaults:store)
        XCTAssertEqual(p.options, AppearanceOptions())
        p.options.palette = .github
        p.options.family = "Menlo"
        p.options.size = 22
        for kind in TreeStatusKind.allCases { p.options.colors[kind.rawValue] = RGB(.cyan) }
        let restored = Preferences(defaults:store)
        XCTAssertEqual(restored.options, p.options)
        XCTAssertEqual(restored.options.colors.count, 6)
        XCTAssertEqual(restored.options.font.pointSize, 22)
        restored.options.colors = [:]
        XCTAssertEqual(restored.options.palette, .github)
        XCTAssertEqual(restored.options.color(.ignored), Color.gray)
        restored.options = AppearanceOptions()
        XCTAssertEqual(Preferences(defaults:store).options,AppearanceOptions())
        XCTAssertEqual(store.integer(forKey:"sidebarWidth"),288)
    }

    @MainActor func testUnavailableFontAndSizeFallback() async throws {
        let key = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { store.removePersistentDomain(forName:key) }
        let p = Preferences(defaults:store)
        p.options.family = "unavailable-" + key
        p.options.size = 9000
        XCTAssertEqual(Preferences(defaults:store).options, AppearanceOptions())
        store.set(Data("invalid".utf8),forKey:Preferences.key)
        XCTAssertEqual(Preferences(defaults:store).options, AppearanceOptions())
    }
}
