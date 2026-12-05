import ScannerKit
import SwiftUI

/// Replaces the scanner display while the scanner is in its menu: shows the menu's items
/// (from `MSI`) with the selection, and drives it with the knob / E / Menu keys.
struct MenuPanel: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        let menu = scanner.menu
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MENU").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if scanner.info != nil, menu == nil {
                    ProgressView().controlSize(.small)
                }
            }
            Text(menu?.title.nonEmpty ?? scanner.info?.menuTitle ?? "Menu")
                .font(.title3.weight(.semibold))

            if let menu, menu.isList {
                list(menu)
            } else if let menu {
                VStack(alignment: .leading, spacing: 4) {
                    if !menu.value.isEmpty { Text(menu.value).font(.headline) }
                    Text("This screen isn't a list. Use the knob and keys on the Front Panel, or Back to leave it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            } else {
                Text("Reading the menu from the scanner…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            }

            HStack(spacing: 8) {
                Button { scanner.press(.knobLeft) } label: { Label("Up", systemImage: "chevron.up") }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .help("Move up (knob left) – ↑")
                Button { scanner.press(.knobRight) } label: { Label("Down", systemImage: "chevron.down") }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .help("Move down (knob right) – ↓")
                Button { scanner.press(.enter) } label: { Label("Select", systemImage: "return") }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(.borderedProminent)
                    .help("Choose the highlighted item (E/Yes) – Return")
                Spacer()
                Button { scanner.press(.menu) } label: { Label("Back", systemImage: "chevron.backward") }
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Up one menu level; leaves the menu from the top level (Menu key) – Esc")
            }
            .controlSize(.large)
            .disabled(!scanner.isConnected)

            Text("Click an item to move to it, then Select. Selecting can change settings or start a mode, just like on the scanner.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    private func list(_ menu: MenuStatus) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(menu.items) { item in
                        let selected = menu.isSelected(item)
                        HStack {
                            Text(item.name)
                                .fontWeight(selected ? .semibold : .regular)
                            Spacer()
                            if selected { Image(systemName: "chevron.right").font(.caption) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor : Color.clear))
                        .contentShape(Rectangle())
                        .onTapGesture { move(to: item, in: menu) }
                        .id(item.index)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 300)
            .onAppear { scrollToSelection(menu, proxy) }
            .onChange(of: menu.selectedIndex) { _, _ in scrollToSelection(menu, proxy) }
        }
    }

    private func scrollToSelection(_ menu: MenuStatus, _ proxy: ScrollViewProxy) {
        guard let item = menu.items.first(where: menu.isSelected) else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(item.index, anchor: .center) }
    }

    /// Moves the selection with knob turns. It doesn't press Select: choosing an item can
    /// start a mode or change a setting, so that stays an explicit action.
    private func move(to item: MenuStatus.Item, in menu: MenuStatus) {
        guard let from = menu.items.firstIndex(where: menu.isSelected),
              let to = menu.items.firstIndex(of: item), from != to else { return }
        let key: ScannerKey = to > from ? .knobRight : .knobLeft
        for _ in 0 ..< abs(to - from) { scanner.press(key) }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
