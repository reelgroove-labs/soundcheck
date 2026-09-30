import SwiftUI

struct SettingsView: View {
    @State private var overrides: [ExternalTool: String] = [:]
    @State private var availability: [ExternalTool: Bool] = [:]

    var body: some View {
        Form {
            Section("Tool Paths") {
                ForEach(ExternalTool.allCases) { tool in
                    ToolPathRow(
                        tool: tool,
                        detectedPath: ToolLocator.shared.path(for: tool),
                        isAvailable: availability[tool] ?? false,
                        text: Binding(
                            get: { overrides[tool] ?? "" },
                            set: { overrides[tool] = $0 }
                        ),
                        onSubmit: {
                            ToolLocator.shared.setOverride(overrides[tool], for: tool)
                            refresh()
                        }
                    )
                }
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 480)
        .onAppear(perform: refresh)
    }

    /// Re-read after every change: `ToolLocator` isn't observable, so the
    /// availability markers would otherwise keep showing the state at launch.
    private func refresh() {
        for tool in ExternalTool.allCases {
            // Only a stored override belongs in the field. Prefilling the
            // detected path would pin it as an override on the next submit,
            // leaving the app on a stale binary if Homebrew ever moves.
            overrides[tool] = ToolLocator.shared.override(for: tool) ?? ""
            availability[tool] = ToolLocator.shared.isAvailable(tool)
        }
    }
}

private struct ToolPathRow: View {
    let tool: ExternalTool
    let detectedPath: String?
    let isAvailable: Bool
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        HStack {
            Image(systemName: isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isAvailable ? .green : .orange)

            VStack(alignment: .leading) {
                Text(tool.rawValue).bold()
                Text(detectedPath ?? "Not found. Install with: \(ToolLocator.shared.installHint(for: tool))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            // The title of a TextField in a macOS Form becomes a separate label
            // column, so keep it out of view and show the path as the prompt.
            TextField("Path override", text: $text, prompt: Text(detectedPath ?? "Path"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit(onSubmit)
        }
    }
}
