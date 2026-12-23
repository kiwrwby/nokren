import NokrenCore
import SwiftUI

struct MediaSheet: View {
    @Environment(AppModel.self) private var model
    @AppStorage("mediaSheetMode") private var mode = "audio"
    /// For these recordings only; never saved with the options.
    @State private var speakerNames = ""
    let files: [URL]
    var preferredMode: Mode?

    enum Mode: String, CaseIterable, Identifiable {
        case audio, video, transcribe

        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var store = model.settings

        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: subtitle) {
                Image(systemName: symbol)
                    .font(.system(size: 28))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
            }
            Form {
                Picker("Convert", selection: $mode) {
                    Text("Extract Audio").tag(Mode.audio.rawValue)
                    Text("Convert Video").tag(Mode.video.rawValue)
                    Text("Transcribe").tag(Mode.transcribe.rawValue)
                }
                .segmentedIfFits()
                .labelsHidden()

                switch Mode(rawValue: mode) ?? .audio {
                case .audio:
                    Section("Audio") {
                        AudioOptionsControls(options: $store.settings.media)
                    }
                case .video:
                    Section("Video") {
                        VideoOptionsControls(options: $store.settings.media)
                    }
                case .transcribe where model.transcriptionUnavailable != nil:
                    Section("Transcription") {
                        Label(model.transcriptionUnavailable?.localizedDescription ?? "", systemImage: "exclamationmark.triangle")
                    }
                case .transcribe:
                    Section("Transcription") {
                        TranscriptionModelPicker(name: $store.settings.transcription.model)
                        if let item = TranscriptionModel.catalog.first(where: { $0.name == store.settings.transcription.model }) {
                            LabeledContent("Notes", value: item.note)
                        }
                        if store.settings.transcription.model != TranscriptionModel.automatic {
                            ModelDownloadRow(name: store.settings.transcription.model)
                        }
                        LanguagePicker(code: $store.settings.transcription.language, multilingual: multilingual)
                        TranscriptionAdvancedOptions(options: $store.settings.transcription, multilingual: multilingual)
                    }
                    Section {
                        Toggle("Identify Speakers", isOn: $store.settings.transcription.identifiesSpeakers)
                        if store.settings.transcription.identifiesSpeakers {
                            SpeakerCountPicker(count: $store.settings.transcription.speakerCount)
                            ModelDownloadRow(name: SpeakerModel.name, title: String(localized: "Speaker Model"))
                            TextField("Speaker Names", text: $speakerNames, prompt: Text("Optional, in speaking order: Ana, Bob"))
                                .help("Names replace “Speaker 1”, “Speaker 2” and so on, in the order people first speak. They're used for these files only.")
                        }
                    } footer: {
                        if store.settings.transcription.identifiesSpeakers {
                            Text("Voices are told apart on this Mac, within each recording only. Nothing about a voice is kept or compared across recordings.")
                        }
                    }
                    Section {
                        LabeledContent("Formats") {
                            HStack(spacing: Theme.Space.medium) {
                                ForEach(TranscriptionExport.allCases) { format in
                                    Toggle(format.rawValue.uppercased(), isOn: exportBinding(format))
                                        .toggleStyle(.checkbox)
                                }
                            }
                        }
                        LabeledContent("Save To") {
                            FolderMenu(folder: store.settings.transcriptionOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                                store.settings.transcriptionOutputFolder = $0
                            }
                        }
                    } header: {
                        Text("Output")
                    } footer: {
                        Text("Transcription runs on this Mac with WhisperKit. Models are managed in Settings › Transcription.")
                    }
                }
                if model.toolchain.ffmpeg == nil, Mode(rawValue: mode) != .transcribe {
                    Section {
                        Label {
                            Text("ffmpeg Isn't Installed")
                            Text(Toolchain.homebrew == nil
                                 ? "Nokren doesn't bundle ffmpeg. Install Homebrew from brew.sh, then ffmpeg (brew install ffmpeg), to convert audio and video. Transcription works without it for the files macOS can read."
                                 : "Nokren doesn't bundle ffmpeg. Homebrew can install it in the background; Nokren picks it up as soon as it's done. Transcription works without it for the files macOS can read.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(Theme.failure)
                        }
                        FFmpegInstallButton()
                    }
                }
                if Mode(rawValue: mode) != .transcribe {
                    Section {
                        LabeledContent("Save To") {
                            FolderMenu(folder: store.settings.mediaOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                                store.settings.mediaOutputFolder = $0
                            }
                        }
                    } header: {
                        Text("Output")
                    } footer: {
                        Text("Originals are never modified. Existing files are never overwritten.")
                    }
                }
            }
            .formStyle(.grouped)
            // The sheet can't be taller than the window; the transcription options with Advanced open need more.
            .scrollBounceBehavior(.basedOnSize)

            SheetFooter(primaryTitle: primaryTitle,
                        isPrimaryEnabled: primaryEnabled,
                        onCancel: model.dismissIntake, onPrimary: start) {
                SheetPresetMenu(model: model, inputs: files)
            }
        }
        // One height for the three tabs, so the picker stays under the pointer.
        .frame(width: 520)
        .frame(idealHeight: 600, maxHeight: 600)
        .onChange(of: preferredMode, initial: true) { if let preferredMode { mode = preferredMode.rawValue } }
    }

    private var symbol: String {
        switch Mode(rawValue: mode) ?? .audio {
        case .audio: "waveform"
        case .video: "film"
        case .transcribe: "captions.bubble"
        }
    }

    private var primaryEnabled: Bool {
        if Mode(rawValue: mode) == .transcribe {
            if model.transcriptionUnavailable != nil { return false }
            let options = model.settings.settings.transcription
            let canDownload = model.settings.settings.transcriptionModels.policy == .automatic
            if options.identifiesSpeakers, !canDownload, !SpeakerModel.isDownloaded() { return false }
            if options.model == TranscriptionModel.automatic {
                return canDownload || TranscriptionModel.automaticChoice(language: options.language) != nil
            }
            return canDownload || TranscriptionModel.isDownloaded(options.model)
        }
        return model.toolchain.ffmpeg != nil
    }

    private var multilingual: Bool {
        let name = model.settings.settings.transcription.model
        return name == TranscriptionModel.automatic || TranscriptionModel.isMultilingual(name)
    }

    private func exportBinding(_ format: TranscriptionExport) -> Binding<Bool> {
        @Bindable var store = model.settings
        return Binding(
            get: { store.settings.transcription.exports.contains(format) },
            set: { on in
                if on {
                    store.settings.transcription.exports.insert(format)
                } else if store.settings.transcription.exports.count > 1 {
                    store.settings.transcription.exports.remove(format)
                }
            }
        )
    }

    private var title: String {
        files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) Files")
    }

    private var subtitle: String {
        let total = files.compactMap(OutputFile.size(of:)).reduce(0, +)
        let kinds = Set(files.map { $0.pathExtension.uppercased() }).sorted().prefix(4).joined(separator: ", ")
        return "\(Formatting.bytes(total)) · \(kinds)"
    }

    private var primaryTitle: String {
        switch Mode(rawValue: mode) ?? .audio {
        case .audio: files.count == 1 ? String(localized: "Extract") : String(localized: "Extract \(files.count)")
        case .video: files.count == 1 ? String(localized: "Convert") : String(localized: "Convert \(files.count)")
        case .transcribe: files.count == 1 ? String(localized: "Transcribe") : String(localized: "Transcribe \(files.count)")
        }
    }

    private func start() {
        switch Mode(rawValue: mode) ?? .audio {
        case .audio:
            model.settings.settings.media.purpose = .extractAudio
            model.startMediaJobs(files)
        case .video:
            model.settings.settings.media.purpose = .convertVideo
            model.startMediaJobs(files)
        case .transcribe:
            // Chinese, Japanese and Arabic keyboards type their own commas.
            let names = speakerNames.split { ",，、،".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
            model.startTranscriptions(files, speakerNames: names)
        }
    }
}

struct ModelDownloadRow: View {
    @Environment(AppModel.self) private var model
    let name: String
    var title = String(localized: "Model Files")

    var body: some View {
        let _ = model.modelStoreRevision
        LabeledContent {
            if name == SpeakerModel.name ? SpeakerModel.isDownloaded() : TranscriptionModel.isDownloaded(name) {
                Label("On this Mac", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else if let download = model.modelDownloads[name] {
                HStack(spacing: Theme.Space.small) {
                    ProgressView(value: download.fraction)
                        .frame(width: 120)
                        .accessibilityLabel("Downloading model")
                    Text(download.fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Cancel") { model.cancelModelDownload(name) }
                }
            } else if model.settings.settings.transcriptionModels.policy == .offline {
                Text("Downloads Are Off")
                    .foregroundStyle(.secondary)
                    .help("Settings › Transcription › Model Downloads is set to Offline Only.")
            } else {
                Button(sizeLabel.map { String(localized: "Download · ~\($0)") } ?? String(localized: "Download")) {
                    model.downloadTranscriptionModel(name)
                }
                .disabled(model.transcriptionUnavailable != nil)
            }
        } label: {
            Text(title)
            if let failure = model.modelDownloadFailures[name], model.modelDownloads[name] == nil, !TranscriptionModel.isDownloaded(name) {
                Text(failure)
                    .foregroundStyle(.red)
            }
        }
        .help(model.transcriptionUnavailable?.localizedDescription
              ?? String(localized: "WhisperKit Core ML models are fetched from Hugging Face on request; Settings › Transcription manages them."))
    }

    /// The separator stays in the localized string, not in the argument, so each language places it.
    private var sizeLabel: String? {
        let megabytes = name == SpeakerModel.name ? SpeakerModel.megabytes : TranscriptionModel.catalog.first { $0.name == name }?.megabytes
        return megabytes.map { Formatting.bytes(Int64($0) * 1_000_000) }
    }
}

/// Automatic, or exactly this many people. SpeakerKit takes an exact count only, not a range.
struct SpeakerCountPicker: View {
    @Binding var count: Int?

    var body: some View {
        Picker("Speakers", selection: $count) {
            Text("Automatic").tag(Int?.none)
            ForEach(1...10, id: \.self) { Text($0.formatted()).tag(Int?.some($0)) }
        }
        .help("Automatic finds how many people speak. A fixed number helps when you know it, for example two people in an interview.")
    }
}

extension MediaConversionOptions.VideoQuality {
    var displayName: String {
        switch self {
        case .high: String(localized: "High")
        case .balanced: String(localized: "Balanced")
        case .compact: String(localized: "Compact")
        }
    }
}

extension MediaConversionOptions.VideoCodec {
    var displayName: String {
        switch self {
        case .h264: String(localized: "H.264 · most compatible")
        case .hevc: String(localized: "HEVC · smaller files")
        case .vp9: String(localized: "VP9 · for WebM")
        }
    }
}
