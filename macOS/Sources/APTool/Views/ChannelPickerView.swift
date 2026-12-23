import SwiftUI

struct ChannelPickerView: View {
    var names: [String]
    var selected: [Int]
    var enabled: Bool = true
    var onChange: ([Int]) -> Void

    @State private var open = false

    private var label: String {
        if names.isEmpty {
            return "未连接"
        }
        if selected.isEmpty {
            return enabled ? "请选择通道" : "未连接"
        }
        if selected.count == 1, selected[0] < names.count {
            return names[selected[0]]
        }
        var ranges: [String] = []
        var i = 0
        while i < selected.count {
            let start = selected[i] + 1
            while i + 1 < selected.count && selected[i + 1] == selected[i] + 1 { i += 1 }
            ranges.append(start == selected[i] + 1 ? "\(start)" : "\(start)–\(selected[i] + 1)")
            i += 1
        }
        return "\(selected.count) 路    CH \(ranges.joined(separator: ", "))"
    }

    var body: some View {
        Button {
            if enabled { open.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundColor(enabled ? Theme.text : Theme.text.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Text("⌄")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(hex: "#B0C4DE"))
                    .offset(y: -1)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.fieldBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.54)
        .help(selected.isEmpty ? "最多选择 16 路" : selected.compactMap { $0 < names.count ? names[$0] : nil }.joined(separator: "\n"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            pickerContent
        }
    }

    private func select(_ channels: [Int]) {
        let valid = Array(Set(channels.filter { $0 >= 0 && $0 < names.count })).sorted().prefix(16)
        onChange(Array(valid))
    }

    private var pickerContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("已选 \(selected.count) / 16")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.dim)
                Spacer()
                Button("选前 16 路") { select(Array(0..<min(names.count, 16))) }
                    .buttonStyle(PrimaryButtonStyle())
                Button("清空") { select([]) }
                    .buttonStyle(PrimaryButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                        let checked = selected.contains(index)
                        Button {
                            if checked {
                                select(selected.filter { $0 != index })
                            } else if selected.count < 16 {
                                select(selected + [index])
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 13))
                                    .foregroundColor(checked ? Theme.aqua : Theme.dim)
                                Text(name)
                                    .font(.system(size: 13))
                                    .foregroundColor(Theme.text)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(checked ? Color.white.opacity(0.05) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!checked && selected.count >= 16)
                        .opacity(!checked && selected.count >= 16 ? 0.4 : 1)
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(12)
        .frame(width: 305)
        .background(Color(hex: "#1F2A39"))
    }
}
