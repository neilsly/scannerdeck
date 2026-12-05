import ScannerKit
import SwiftUI

/// Replaces the scanner display while the scanner is in its menu: shows the menu screen
/// (from `MSI`) and drives it with the knob / digit / E / Menu keys.
///
/// Three kinds of screen:
/// - lists (most menus), where items can carry their own On/Off value;
/// - number entry (`TypeInput`: Set Time, Set Date…), typed with digits and accepted with E;
/// - anything else (`TypeError`), which is left to the Front Panel keys.
struct MenuPanel: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        let menu = scanner.menu
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MENU").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if menu == nil { ProgressView().controlSize(.small) }
            }
            Text(menu?.title.nonEmpty ?? scanner.info?.menuTitle ?? "Menu")
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            if let menu, menu.isInput {
                InputEditor(menu: menu)
            } else if let menu, menu.isList {
                list(menu)
                listControls
            } else if let menu {
                VStack(alignment: .leading, spacing: 4) {
                    if !menu.value.isEmpty { Text(menu.value).font(.headline) }
                    Text("This screen isn't a list. Use the knob and keys on the Front Panel, or Back to leave it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                listControls
            } else {
                Text("Reading the menu from the scanner…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                listControls
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    private var listControls: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                    .help("Choose the highlighted item, or switch its On/Off setting (E/Yes) – Return")
                Spacer()
                backButton
            }
            .controlSize(.large)
            .disabled(!scanner.isConnected)
            Text("Click an item to move to it, then Select. Selecting can change settings or start a mode, just like on the scanner.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var backButton: some View {
        Button { scanner.press(.menu) } label: { Label("Back", systemImage: "chevron.backward") }
            .keyboardShortcut(.escape, modifiers: [])
            .help("Up one menu level without saving; leaves the menu from the top level (Menu key) – Esc")
    }

    private func list(_ menu: MenuStatus) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(menu.items) { item in
                        row(item, selected: menu.isSelected(item))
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

    private func row(_ item: MenuStatus.Item, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.name)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let value = item.value { ValueBadge(value: value, onSelected: selected) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor : Color.clear))
        .contentShape(Rectangle())
    }

    private func scrollToSelection(_ menu: MenuStatus, _ proxy: ScrollViewProxy) {
        guard let item = menu.items.first(where: menu.isSelected) else { return }
        // No animation: several knob steps arrive in quick succession and animating each
        // one makes the list lurch.
        proxy.scrollTo(item.index, anchor: .center)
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

/// On/Off (or other) setting shown at the end of a menu row.
private struct ValueBadge: View {
    let value: String
    let onSelected: Bool

    var body: some View {
        let on = value.caseInsensitiveCompare("On") == .orderedSame
        let off = value.caseInsensitiveCompare("Off") == .orderedSame
        Text(value)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(onSelected ? Color.white : on ? Color.green : off ? Color.secondary : Color.primary)
            .background(Capsule().fill(onSelected ? Color.white.opacity(0.25)
                    : on ? Color.green.opacity(0.15) : Color.secondary.opacity(0.12)))
    }
}

/// Number entry (Set Hour, Set Minute, Set Year…). Digits go straight to the scanner, which
/// overwrites the value as you type; E accepts and moves to the next field.
private struct InputEditor: View {
    @EnvironmentObject private var scanner: ScannerController
    let menu: MenuStatus

    private var keys: [Character] {
        let allowed = menu.input?.enabledKeys ?? "0123456789"
        return Array(allowed.isEmpty ? "0123456789" : allowed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(menu.value.isEmpty ? "–" : menu.value)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                if let hint = menu.input?.hint, !hint.isEmpty {
                    Text(hint).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 6), count: 6), alignment: .leading, spacing: 6) {
                ForEach(keys, id: \.self) { ch in
                    Button(String(ch)) { type(ch) }
                        .font(.title3.monospacedDigit())
                        .frame(width: 52)
                        .keyboardShortcut(KeyEquivalent(ch), modifiers: [])
                        .help("Type " + String(ch))
                }
            }
            .buttonStyle(.bordered)
            HStack(spacing: 8) {
                Button { scanner.press(.enter) } label: { Label("Accept", systemImage: "checkmark") }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(.borderedProminent)
                    .help("Accept this value and go to the next field (E/Yes) – Return")
                Spacer()
                Button { scanner.press(.menu) } label: { Label("Cancel", systemImage: "xmark") }
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Go back without saving this field (Menu key) – Esc")
            }
            .controlSize(.large)
            Text("Type the digits (on the keyboard or the buttons); the value above updates as the scanner takes them. Accept moves on, e.g. from hour to minute; the scanner saves after the last field.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!scanner.isConnected)
    }

    private func type(_ ch: Character) {
        guard let key = ScannerKey(rawValue: String(ch)) else { return }
        scanner.press(key)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
