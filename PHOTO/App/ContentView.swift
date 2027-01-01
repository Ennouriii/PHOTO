import SwiftUI

struct ContentView: View {
    private var rustChecksum: String {
        let value = RustBridge.batchChecksum([Data("PHOTO".utf8)])
        return String(value, radix: 16, uppercase: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("PHOTO")
                    .font(.largeTitle.bold())
                Text("M1 native architecture smoke build")
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 28, verticalSpacing: 6) {
                ForEach(ModuleStatus.all) { module in
                    GridRow {
                        Text(module.name)
                            .fontWeight(.medium)
                        Text(module.responsibility)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Rust ABI version: \(RustBridge.abiVersion)")
                Text("Rust batch checksum for \"PHOTO\": \(rustChecksum)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .frame(minWidth: 640, minHeight: 420)
    }
}

#Preview {
    ContentView()
}
