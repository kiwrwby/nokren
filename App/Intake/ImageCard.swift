import NokrenCore
import SwiftUI

struct ImageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let images: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.image

        IntakeCard {
            ThumbnailStack(images: images)
            CardTitle(title: title, subtitle: subtitle)
            Spacer(minLength: Theme.Space.small)
            PresetMenu(options: $store.settings.image)
        } content: {
            Picker("Format", selection: $store.settings.image.format) {
                ForEach(ImageFormat.allCases.filter(\.isAvailable)) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .tint(Theme.control)

            if options.usesQualitySlider {
                HStack(spacing: Theme.Space.medium) {
                    Text("Quality")
                        .foregroundStyle(.secondary)
                    Slider(value: $store.settings.image.quality, in: 0.1...1, step: 0.01)
                        .tint(Theme.control)
                        .accessibilityLabel("Quality")
                        .accessibilityValue(Formatting.percent(options.quality))
                    Text(Formatting.percent(options.quality))
                        .font(Theme.metric)
                        .contentTransition(.numericText(value: options.quality))
                        .frame(width: 44, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .font(.callout)
                .transition(.opacity)
            }

            HStack(spacing: Theme.Space.small - 2) {
                SizeMenu(maxPixelSize: $store.settings.image.maxPixelSize)
                if options.format.hasLosslessOption {
                    Toggle("Lossless", isOn: $store.settings.image.lossless)
                }
                Toggle("Strip metadata", isOn: $store.settings.image.stripsMetadata)
                    .help("Removes location, camera and editing info. Color profile and orientation are kept.")
                Spacer(minLength: Theme.Space.small)
                FolderPill(folder: store.settings.imageOutputFolder, placeholder: "Next to originals", allowsPlaceholder: true) {
                    store.settings.imageOutputFolder = $0
                }
            }
            .toggleStyle(.pill)
        } footer: {
            Label("Originals stay untouched", systemImage: "lock")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            CardActions(primaryTitle: images.count == 1 ? "Convert" : "Convert \(images.count)", onCancel: model.dismissIntake, onPrimary: start)
        }
        .animation(Theme.quick(reduceMotion), value: options.usesQualitySlider)
        .animation(Theme.quick(reduceMotion), value: options.format)
    }

    private var title: String {
        images.count == 1 ? images[0].lastPathComponent : "\(images.count) images"
    }

    private var subtitle: String {
        let total = images.compactMap(OutputFile.size(of:)).reduce(0, +)
        let kinds = Set(images.map { $0.pathExtension.uppercased() }).sorted().prefix(4).joined(separator: ", ")
        return "\(Formatting.bytes(total)) · \(kinds)"
    }

    private func start() {
        model.startConversions(images)
    }
}
