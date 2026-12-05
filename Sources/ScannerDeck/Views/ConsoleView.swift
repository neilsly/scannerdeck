import SwiftUI

struct ConsoleView: View {
    @EnvironmentObject private var scanner: ScannerController
    @State private var command = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(scanner.console) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.date.formatted(date: .omitted, time: .standard))
                            .foregroundStyle(.tertiary)
                        Text(prefix(line.direction)).foregroundStyle(color(line.direction))
                        Text(line.text).textSelection(.enabled)
                    }
                    .font(.system(.callout, design: .monospaced))
                    .id(line.id)
                }
                .onChange(of: scanner.console.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            Divider()
            HStack {
                TextField("Remote command, e.g. MDL, VER, GSI, VOL,10, KEY,M,P", text: $command)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(sendCommand)
                Button("Send", action: sendCommand).disabled(!scanner.isConnected || command.isEmpty)
            }
            .padding(10)
        }
        .navigationTitle("Console")
        .toolbar {
            Toggle("Show status packets", isOn: $scanner.showStatusPacketsInConsole)
            Button { scanner.clearConsole() } label: { Label("Clear", systemImage: "trash") }
        }
    }

    private func sendCommand() {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        scanner.send(c)
        command = ""
    }

    private func prefix(_ d: ConsoleLine.Direction) -> String {
        switch d {
        case .sent: return "→"
        case .received: return "←"
        case .info: return "•"
        }
    }

    private func color(_ d: ConsoleLine.Direction) -> Color {
        switch d {
        case .sent: return .blue
        case .received: return .green
        case .info: return .secondary
        }
    }
}
