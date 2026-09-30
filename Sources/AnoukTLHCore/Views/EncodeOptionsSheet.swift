import SwiftUI

private enum EncodeFormatChoice: String, CaseIterable, Identifiable {
    case flac, ape, mp3
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
}

struct EncodeOptionsSheet: View {
    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool

    @State private var formatChoice: EncodeFormatChoice = .flac
    @State private var flacLevel: Int
    @State private var apeMode: ApeMode
    @State private var mp3Quality: Mp3Quality

    @State private var outputMode: OutputMode = .sameAsSource
    @State private var customDirectory: URL?
    @State private var overwriteExisting = false
    @State private var keepForeignMetadata = false

    @State private var testAfterEncode = false
    @State private var createChecksumAfter = false
    @State private var checksumFormatAfter: ChecksumFormat = .md5
    @State private var deleteSourceAfterEncode = false

    init(appState: AppState, isPresented: Binding<Bool>) {
        self.appState = appState
        self._isPresented = isPresented
        self._flacLevel = State(initialValue: appState.flacLevel)
        self._apeMode = State(initialValue: appState.apeMode)
        self._mp3Quality = State(initialValue: appState.mp3Quality)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Encode Files")
                .font(.headline)

            GroupBox("Encoding options") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Format", selection: $formatChoice) {
                        ForEach(EncodeFormatChoice.allCases) { Text($0.label).tag($0) }
                    }

                    switch formatChoice {
                    case .flac:
                        Picker("Level", selection: $flacLevel) {
                            ForEach(0...8, id: \.self) { Text("\($0)").tag($0) }
                        }
                        Toggle("Keep foreign metadata (flac only)", isOn: $keepForeignMetadata)
                    case .ape:
                        Picker("Mode", selection: $apeMode) {
                            ForEach(ApeMode.allCases) { Text($0.label).tag($0) }
                        }
                    case .mp3:
                        Picker("Quality", selection: $mp3Quality) {
                            ForEach(Mp3Quality.allCases) { Text($0.label).tag($0) }
                        }
                    }
                }
                .padding(8)
            }

            GroupBox("Output settings") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: Binding(
                        get: { outputMode == .sameAsSource ? 0 : 1 },
                        set: { outputMode = $0 == 0 ? .sameAsSource : .customDirectory(customDirectory ?? appState.selectedFiles.first?.url.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser) }
                    )) {
                        Text("Save encoded files to source directory").tag(0)
                        Text("Encode to this directory:").tag(1)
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

                    Toggle("Overwrite existing target files", isOn: $overwriteExisting)
                }
                .padding(8)
            }

            GroupBox("Post encoding tasks") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Test encoded files", isOn: $testAfterEncode)
                    HStack {
                        Toggle("Create checksum file", isOn: $createChecksumAfter)
                        Picker("", selection: $checksumFormatAfter) {
                            ForEach(ChecksumFormat.allCases) { Text($0.rawValue.uppercased()).tag($0) }
                        }
                        .frame(width: 90)
                        .disabled(!createChecksumAfter)
                    }
                    Toggle("Delete source files", isOn: $deleteSourceAfterEncode)
                }
                .padding(8)
            }

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Encode") {
                    if appState.encodeFiles(options: currentOptions()) {
                        isPresented = false
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func currentOptions() -> EncodeOptions {
        let target: EncodeTarget
        switch formatChoice {
        case .flac: target = .flac(compressionLevel: flacLevel)
        case .ape: target = .ape(mode: apeMode)
        case .mp3: target = .mp3(quality: mp3Quality)
        }
        return EncodeOptions(
            target: target,
            outputMode: outputMode,
            overwriteExisting: overwriteExisting,
            keepForeignMetadata: keepForeignMetadata,
            testAfterEncode: testAfterEncode,
            createChecksumAfter: createChecksumAfter,
            checksumFormatAfter: checksumFormatAfter,
            deleteSourceAfterEncode: deleteSourceAfterEncode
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
