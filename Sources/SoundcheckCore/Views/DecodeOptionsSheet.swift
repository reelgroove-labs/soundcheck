import SwiftUI

struct DecodeOptionsSheet: View {
    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool

    @State private var decodeThroughErrors = false
    @State private var keepForeignMetadata = false

    @State private var outputMode: OutputMode = .sameAsSource
    @State private var customDirectory: URL?

    @State private var testDecodedForMpegSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Decode Files")
                .font(.headline)

            GroupBox("Decoding options") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Decode through errors (flac only)", isOn: $decodeThroughErrors)
                    Toggle("Keep foreign metadata (flac only)", isOn: $keepForeignMetadata)
                }
                .padding(8)
            }

            GroupBox("Output location") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: Binding(
                        get: { outputMode == .sameAsSource ? 0 : 1 },
                        set: { outputMode = $0 == 0 ? .sameAsSource : .customDirectory(customDirectory ?? appState.selectedFiles.first?.url.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser) }
                    )) {
                        Text("Save in Soundcheck Output beside each source").tag(0)
                        Text("Decode to this directory:").tag(1)
                    }
                    .pickerStyle(.radioGroup)

                    if case .customDirectory = outputMode {
                        HStack {
                            Text(customDirectory?.path ?? "No directory chosen")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Choose…") { chooseDirectory() }
                        }
                    }

                }
                .padding(8)
            }

            GroupBox("Post decoding tasks") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Test decoded files for MPEG (lossy-source detection)", isOn: $testDecodedForMpegSource)
                }
                .padding(8)
            }

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Decode") {
                    if appState.decodeFiles(options: currentOptions()) {
                        isPresented = false
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func currentOptions() -> DecodeOptions {
        DecodeOptions(
            outputMode: outputMode,
            decodeThroughErrors: decodeThroughErrors,
            keepForeignMetadata: keepForeignMetadata,
            testDecodedForMpegSource: testDecodedForMpegSource
        )
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            customDirectory = url
            outputMode = .customDirectory(url)
        }
    }
}
