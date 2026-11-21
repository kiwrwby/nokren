import NokrenCore
import SwiftUI

struct MediaSheet: View {
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.media

        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: subtitle) {
                Image(systemName: options.purpose == .extractAudio ? "waveform" : "film")
                    .font(.system(size: 28))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
            }
            Form {
                Picker("Convert", selection: $store.settings.media.purpose) {
                    Text("Extract Audio").tag(MediaConversionOptions.Purpose.extractAudio)
                    Text("Convert Video").tag(MediaConversionOptions.Purpose.convertVideo)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch options.purpose {
                case .extractAudio:
                    Section("Audio") {
                        Picker("Format", selection: $store.settings.media.audioFormat) {
                            ForEach(MediaConversionOptions.AudioFormat.allCases) { Text($0.fileExtension.uppercased()).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        if !options.audioFormat.isLossless {
                            LabeledContent("Quality") {
                                HStack {
                                    Slider(value: $store.settings.media.audioKilobitsPerSecond, in: 96...320, step: 32)
                                        .accessibilityValue("\(Int(options.audioKilobitsPerSecond)) kb/s")
                                    Text("\(Int(options.audioKilobitsPerSecond)) kb/s")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 64, alignment: .trailing)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        Toggle("Copy Without Re-encoding", isOn: $store.settings.media.copyAudioWhenPossible)
                    }
                case .convertVideo:
                    Section("Video") {
                        Picker("Container", selection: $store.settings.media.container) {
                            ForEach(MediaConversionOptions.VideoContainer.allCases) { Text($0.rawValue.uppercased()).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Picker("Codec", selection: $store.settings.media.codec) {
                            ForEach(codecChoices, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        Picker("Quality", selection: $store.settings.media.videoQuality) {
                            Text("High").tag(MediaConversionOptions.VideoQuality.high)
                            Text("Balanced").tag(MediaConversionOptions.VideoQuality.balanced)
                            Text("Compact").tag(MediaConversionOptions.VideoQuality.compact)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Picker("Size", selection: $store.settings.media.maxHeight) {
                            Text("Original").tag(Int?.none)
                            ForEach([2160, 1440, 1080, 720, 480], id: \.self) { Text("\($0)p").tag(Int?.some($0)) }
                        }
                        Toggle("Copy Video Without Re-encoding", isOn: $store.settings.media.copyVideoWhenPossible)
                            .disabled(options.maxHeight != nil)
                    }
                }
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
            .formStyle(.grouped)
            .scrollDisabled(true)

            SheetFooter(primaryTitle: primaryTitle,
                        isPrimaryEnabled: model.toolchain.ffmpeg != nil,
                        onCancel: model.dismissIntake, onPrimary: start)
        }
        .frame(width: 520)
    }

    /// WebM only carries VP8/VP9/AV1, so the codec picker follows the container.
    private var codecChoices: [MediaConversionOptions.VideoCodec] {
        MediaConversionOptions.VideoCodec.allCases.filter { $0.containers.contains(model.settings.settings.media.container) }
    }

    private var title: String {
        files.count == 1 ? files[0].lastPathComponent : "\(files.count) Files"
    }

    private var subtitle: String {
        let total = files.compactMap(OutputFile.size(of:)).reduce(0, +)
        let kinds = Set(files.map { $0.pathExtension.uppercased() }).sorted().prefix(4).joined(separator: ", ")
        return "\(Formatting.bytes(total)) · \(kinds)"
    }

    private var primaryTitle: String {
        let verb = model.settings.settings.media.purpose == .extractAudio ? "Extract" : "Convert"
        return files.count == 1 ? verb : "\(verb) \(files.count)"
    }

    private func start() {
        model.startMediaJobs(files)
    }
}

extension MediaConversionOptions.VideoCodec {
    var displayName: String {
        switch self {
        case .h264: "H.264 · most compatible"
        case .hevc: "HEVC · smaller files"
        case .vp9: "VP9 · for WebM"
        }
    }
}
