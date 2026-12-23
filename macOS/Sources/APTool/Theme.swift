import SwiftUI
import AppKit

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}

extension Color {
    init(hex: String) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

enum Theme {
    static let background = Color(hex: "#10151E")
    static let header = Color(hex: "#181F2B")
    static let panel = Color(hex: "#1A2330")
    static let plot = Color(hex: "#131C28")
    static let field = Color(hex: "#111924")
    static let fieldBorder = Color(hex: "#38465B")
    static let border = Color(hex: "#2B3544")
    static let divider = Color(hex: "#303D4E")
    static let dim = Color(hex: "#A2B1C6")
    static let aqua = Color(hex: "#52E2C2")
    static let text = Color(hex: "#F0F4FA")
    static let button = Color(hex: "#243041")
    static let buttonHover = Color(hex: "#35465D")
    static let switchOn = Color(hex: "#16433F")
    static let orange = Color(hex: "#FFB964")
    static let coral = Color(hex: "#FF788A")
    static let grid = Color(hex: "#304054")
    static let plotBorder = Color(hex: "#334458")
    static let mellow = Color(hex: "#B8C9DE")
}

let paletteHex: [String] = [
    "#52DCC0", "#74B7FF", "#FFB964", "#BC9BFF", "#F4869A", "#7CD8FF", "#B4D978", "#EF8CCA",
    "#55BDA8", "#83A2F9", "#F39563", "#9582E1", "#FF8F87", "#5AC4D3", "#9FCEAF", "#DD7BE9"
]
let paletteColors: [Color] = paletteHex.map { Color(hex: $0) }
let paletteNSColors: [NSColor] = paletteHex.map { NSColor(hex: $0) }

extension Color {
    static func palette(_ index: Int) -> Color { paletteColors[((index % paletteColors.count) + paletteColors.count) % paletteColors.count] }
}

extension NSColor {
    static func palette(_ index: Int) -> NSColor { paletteNSColors[((index % paletteNSColors.count) + paletteNSColors.count) % paletteNSColors.count] }
}

// MARK: - Shared small controls

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var prominent = false
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .regular))
            .foregroundColor(danger ? Color(hex: "#FFB3BF") : Color(hex: "#E0E9F7"))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(configuration.isPressed ? Color(hex: "#435775") : (prominent ? Theme.switchOn : Theme.button))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(prominent ? Theme.aqua.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct PanelBox<Content: View>: View {
    var padding: EdgeInsets = EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct CaptionText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(Theme.dim)
    }
}

/// Dark-styled popup menu replacing the system look.
struct DarkMenuPicker<Value: Hashable>: View {
    let options: [Value]
    let label: (Value) -> String
    @Binding var selection: Value
    var width: CGFloat? = nil
    var height: CGFloat = 32

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button(label(option)) { selection = option }
            }
        } label: {
            HStack(spacing: 6) {
                Text(label(selection))
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color(hex: "#AFBFD3"))
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: height, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.fieldBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: width != nil, vertical: true)
    }
}
