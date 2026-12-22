import AppKit
import SwiftUI

struct RGB: Codable, Equatable {
    let red, green, blue: Double
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits,radix:16) else { return nil }
        red = Double(value >> 16) / 255
        green = Double((value >> 8) & 255) / 255
        blue = Double(value & 255) / 255
    }

    var hex: String {
        "#" + [red,green,blue].map {
            String(format:"%02X", Int((min(1,max(0,$0))*255).rounded()))
        }.joined()
    }
    init?(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        red = rgb.redComponent
        green = rgb.greenComponent
        blue = rgb.blueComponent
    }
    var color: Color { Color(.sRGB, red:red, green:green, blue:blue) }
}

struct AppearanceOptions: Codable, Equatable {
    static let sizes = 11...32
    var family = ""
    var size = 14
    var palette = WorkspaceTheme.vscode
    var colors = [String:RGB]()

    init() {}

    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy:CodingKeys.self)
        family = (try? saved.decode(String.self,forKey:.family)) ?? family
        size = (try? saved.decode(Int.self,forKey:.size)) ?? size
        palette = (try? saved.decode(WorkspaceTheme.self,forKey:.palette)) ?? palette
        colors = (try? saved.decode([String:RGB].self,forKey:.colors)) ?? colors
    }

    mutating func resetTheme() {
        palette = .vscode
    }

    var font: NSFont {
        let points = CGFloat(size)
        if !family.isEmpty,
           let face = NSFontManager.shared.font(withFamily:family, traits:[], weight:5, size:points) {
            return face
        }
        return NSFont.monospacedSystemFont(ofSize:points,weight:.regular)
    }

    func color(_ kind: TreeStatusKind) -> Color {
        colors[kind.rawValue]?.color ?? kind.style.color
    }
}

@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()
    static let key = "editorAppearance.v1"
    private let defaults: UserDefaults
    @Published var options: AppearanceOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options) { defaults.set(data,forKey:Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved = defaults.data(forKey:Self.key).flatMap {
            try? JSONDecoder().decode(AppearanceOptions.self,from:$0)
        } ?? AppearanceOptions()
        if !AppearanceOptions.sizes.contains(saved.size) { saved.size = 14 }
        if !saved.family.isEmpty && !NSFontManager.shared.availableFontFamilies.contains(saved.family) {
            saved.family = ""
        }
        options = saved
    }

}

extension TreeStatusKind {
    var style: (color: Color, code: String, title: String) {
        switch self {
        case .modified: return (.blue, "M", "已修改")
        case .added: return (.green, "A", "新增")
        case .untracked: return (.orange, "?", "未跟踪")
        case .conflicted: return (.red, "!", "有冲突")
        case .deleted: return (.pink, "D", "已删除")
        case .ignored: return (.gray, "I", "已忽略")
        }
    }
}

private struct HexField: View {
    let title: String
    @Binding var custom: RGB?
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("",text:Binding(get:{ draft ?? custom?.hex ?? "" },set:{ text in
            draft = text
            if let color = RGB(hex:text) { custom = color }
        }),prompt:Text("默认"))
        .labelsHidden().textFieldStyle(.roundedBorder)
        .font(.system(.body,design:.monospaced)).frame(width:88)
        .accessibilityLabel(title + "色值")
        .focused($focused)
        .onChange(of:focused) { _,active in if !active { draft = nil } }
        .onChange(of:custom) { _,value in if draft.flatMap(RGB.init(hex:)) != value { draft = nil } }
        .onSubmit { draft = nil; focused = false }
        .help("十六进制颜色，如 #3388FF")
    }
}

struct PreferencesView: View {
    @ObservedObject private var prefs = Preferences.shared
    private static let families = NSFontManager.shared.availableFontFamilies.sorted {
        $0.localizedStandardCompare($1) == .orderedAscending
    }

    var body: some View {
        TabView {
            themePage.tabItem { Label("主题",systemImage:"paintpalette") }
            editorPage.tabItem { Label("编辑器",systemImage:"textformat.size") }
            gitPage.tabItem { Label("Git 配色",systemImage:"arrow.triangle.branch") }
        }.frame(width:550,height:510)
    }

    private var themePage: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("编辑器主题").font(.headline)
            LazyVGrid(columns:[GridItem(.flexible(),spacing:14),GridItem(.flexible())],spacing:14) {
                ForEach(WorkspaceTheme.allCases,id:\.self) { theme in
                    swatch(theme)
                }
            }
            HStack {
                Text("实时预览").font(.headline)
                Spacer()
                Button("恢复默认主题") { prefs.options.resetTheme() }
                    .disabled(prefs.options.palette == .vscode)
            }
            sample
        }.padding(20)
    }

    private func swatch(_ theme: WorkspaceTheme) -> some View {
        let c = theme.colors
        let selected = prefs.options.palette == theme
        let tint = Color(nsColor:c.accent)
        return Button { prefs.options.palette = theme } label: {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(theme.rawValue).fontWeight(.semibold)
                    Spacer()
                    Image(systemName:selected ? "checkmark.circle.fill":"circle")
                        .foregroundStyle(selected ? tint : Color.secondary.opacity(0.5))
                }
                VStack(alignment:.leading,spacing:3) {
                    Text("// main.swift").foregroundColor(Color(nsColor:c.comment))
                    Text("let ").foregroundColor(Color(nsColor:c.keyword)) + Text("id = ") + Text("42").foregroundColor(Color(nsColor:c.number))
                    Text("print(") + Text("\"Hello\"").foregroundColor(Color(nsColor:c.string)) + Text(")")
                }.font(.system(size:12,design:.monospaced)).foregroundStyle(Color(nsColor:c.text))
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                .background(Color(nsColor:c.background),in:RoundedRectangle(cornerRadius:7))
                .overlay { RoundedRectangle(cornerRadius:7).strokeBorder(selected ? tint:Color.secondary.opacity(0.3),lineWidth:selected ? 2:1) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(theme.rawValue)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }

    private var sample: some View {
        let c = prefs.options.palette.colors
        return HStack(spacing:14) {
            VStack(alignment:.trailing,spacing:5) {
                Text("1").foregroundStyle(Color(nsColor:c.accent))
                Text("2")
                Text("3")
            }.foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:5) {
                Text("// Threadleaf").foregroundColor(Color(nsColor:c.comment))
                Text("let ").foregroundColor(Color(nsColor:c.keyword)) + Text("name = ") + Text("\"Leaf\"").foregroundColor(Color(nsColor:c.string))
                Text("let ").foregroundColor(Color(nsColor:c.keyword)) + Text("count = ") + Text("42").foregroundColor(Color(nsColor:c.number))
            }.foregroundStyle(Color(nsColor:c.text))
        }.font(Font(prefs.options.font)).lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth:.infinity,minHeight:90,alignment:.leading).padding(12)
            .background(Color(nsColor:c.background),in:RoundedRectangle(cornerRadius:7))
            .overlay { RoundedRectangle(cornerRadius:7).strokeBorder(.quaternary) }
    }

    private var editorPage: some View {
        Form {
            Section("编辑器字体") {
                Picker("字体",selection:$prefs.options.family) {
                    Text("系统等宽字体").tag("")
                    Divider()
                    ForEach(Self.families,id:\.self) { Text($0).tag($0) }
                }.frame(maxWidth:320)
                LabeledContent("字号") {
                    Stepper(value:$prefs.options.size,in:AppearanceOptions.sizes) {
                        Text("\(prefs.options.size) pt").monospacedDigit()
                    }.fixedSize().accessibilityLabel("字号")
                }
                sample
                Button("恢复默认字体") {
                    prefs.options.family = ""
                    prefs.options.size = AppearanceOptions().size
                }.disabled(prefs.options.family.isEmpty && prefs.options.size == AppearanceOptions().size)
            }
        }.formStyle(.grouped)
    }

    private var gitPage: some View {
        Form {
            Section("文件树 · Git 状态颜色") {
                ForEach(TreeStatusKind.allCases,id:\.self) { kind in
                    let style = kind.style
                    let tint = prefs.options.color(kind)
                    HStack(spacing:10) {
                        Image(systemName:"doc.text").foregroundStyle(tint)
                        Text(style.title)
                        Spacer()
                        Text(style.code).font(.system(.body,design:.monospaced).weight(.semibold)).foregroundStyle(tint)
                        HexField(title:style.title,custom:$prefs.options.colors[kind.rawValue])
                        ColorPicker(style.title, selection: Binding(get:{ prefs.options.color(kind) },
                            set:{ prefs.options.colors[kind.rawValue] = RGB($0) }), supportsOpacity:false)
                            .labelsHidden().accessibilityLabel(style.title)
                        Button {
                            prefs.options.colors.removeValue(forKey:kind.rawValue)
                        } label: { Image(systemName:"arrow.counterclockwise") }
                        .buttonStyle(.borderless).help("恢复" + style.title + "颜色")
                        .disabled(prefs.options.colors[kind.rawValue] == nil)
                    }
                }
                HStack {
                    Button("恢复默认配色") { prefs.options.colors = [:] }
                        .disabled(prefs.options.colors.isEmpty)
                    Spacer()
                    Button("恢复外观默认值") { prefs.options = AppearanceOptions() }
                        .disabled(prefs.options == AppearanceOptions())
                }
            }
        }.formStyle(.grouped)
    }
}
