import SwiftUI
import AppKit

enum WorkspaceTheme: String, Codable, CaseIterable {
    case vscode = "VS Code", github = "GitHub", xcode = "Xcode", intellij = "IntelliJ"

    var colors: EditorColors {
        switch self {
        case .vscode: return EditorColors(0x0069BD,0xFFFFFF,0x202020,0x0000FF,0x096D4A,0xA31515,0x007500)
        case .github: return EditorColors(0x0969DA,0xF6F8FA,0x1F2328,0xC52232,0x0550AE,0x0A3069,0x59636E)
        case .xcode: return EditorColors(0x1464BD,0xFFFFFF,0x191919,0xAD238B,0x1C00CF,0xC41A16,0x51616C)
        case .intellij: return EditorColors(0x3559AE,0xFAFAFA,0x24272E,0x000080,0x164AAD,0x067D17,0x676767)
        }
    }
}

struct EditorColors {
    let accent, background, text, keyword, number, string, comment: NSColor

    init(_ accent: Int, _ background: Int, _ text: Int, _ keyword: Int,
         _ number: Int, _ string: Int, _ comment: Int) {
        func rgb(_ value: Int) -> NSColor {
            NSColor(srgbRed:CGFloat(value >> 16) / 255,
                    green:CGFloat((value >> 8) & 255) / 255,
                    blue:CGFloat(value & 255) / 255,alpha:1)
        }
        self.accent = rgb(accent)
        self.background = rgb(background)
        self.text = rgb(text)
        self.keyword = rgb(keyword)
        self.number = rgb(number)
        self.string = rgb(string)
        self.comment = rgb(comment)
    }
}

private struct WorkspaceAccent: EnvironmentKey {
    static let defaultValue = Color(nsColor:WorkspaceTheme.vscode.colors.accent)
}

extension EnvironmentValues {
    var workspaceAccent: Color {
        get { self[WorkspaceAccent.self] }
        set { self[WorkspaceAccent.self] = newValue }
    }
}
