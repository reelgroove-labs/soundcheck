import SwiftUI

private enum EncodeFormatChoice: String, CaseIterable, Identifiable {
    case flac, ape, mp3
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
}

struct EncodeOptionsSheet: View {
    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool

    @State private var presetName = ""
    @State private var showSavePreset = false
    @State private var formatChoice: EncodeFormatChoice = .flac
    @State private var flacLevel: Int
    @State private var apeMode: ApeMode
    @State private var mp3Quality: Mp3Quality

    @State private var outputMode: OutputMode = .sameAsSource
    @State private var customDirectory: URL?
    @State private var keepForeignMetadata = false

    @State private var testAfterEncode = false
    @State private var createChecksumAfter = false
    @State private var checksumFormatAfter: ChecksumFormat = .md5

    init(appState: AppState, isPresented: Binding<Bool>) {
        self.appState = appState
        self._isPresented = isPresented
        self._flacLevel = State(initialValue: appState.flacLevel)
        self._apeMode = State(initialValue: appState.apeMode)
        self._mp3Quality = State(initialValue: appState.mp3Quality)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Encode Files").font(.headline)
                Spacer()
                Menu("Presets") {
                    Button(EncodePreset.archive.name) { apply(EncodePreset.archive.options) }
                    ForEach(appState.encodePresets) { preset in
                        Button(preset.name) { apply(preset.options) }
                    }
                    Divider()
                    Button("Save as preset…") {
                        presetName = ""
                        showSavePreset = true
                    }
                }
                .fixedSize()
            }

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
                        get: {
                            switch outputMode {
                            case .sameAsSource: return 0
                            case .customDirectory: return 1
                            case .archiveFolder: return 2
                            }
                        },
                        set: {
                            switch $0 {
                            case 0: outputMode = .sameAsSource
                            case 2: outputMode = .archiveFolder
                            default:
                                outputMode = .customDirectory(customDirectory ?? appState.selectedFiles.first?.url.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser)
                            }
                        }
                    )) {
                        Text("Save in Soundcheck Output beside each source").tag(0)
                        Text("Encode to this directory:").tag(1)
                        Text("Save to FLAC Archive beside each source").tag(2)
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
        .alert("Save encoding preset", isPresented: $showSavePreset) {
            TextField("Preset name", text: $presetName)
            Button("Save") { appState.saveEncodePreset(name: presetName, options: currentOptions()) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saving with the same name updates that preset.")
        }
    }

    private func apply(_ options: EncodeOptions) {
        switch options.target {
        case .flac(let level):
            formatChoice = .flac
            flacLevel = level
        case .ape(let mode):
            formatChoice = .ape
            apeMode = mode
        case .mp3(let quality):
            formatChoice = .mp3
            mp3Quality = quality
        }
        outputMode = options.outputMode
        if case .customDirectory(let directory) = options.outputMode { customDirectory = directory }
        keepForeignMetadata = options.keepForeignMetadata
        testAfterEncode = options.testAfterEncode
        createChecksumAfter = options.createChecksumAfter
        checksumFormatAfter = options.checksumFormatAfter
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
            keepForeignMetadata: keepForeignMetadata,
            testAfterEncode: testAfterEncode,
            createChecksumAfter: createChecksumAfter,
            checksumFormatAfter: checksumFormatAfter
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
