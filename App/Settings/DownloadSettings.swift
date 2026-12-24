import NokrenCore
import SwiftUI

struct DownloadSettings: View {
    @Environment(AppModel.self) private var model
    /// Chosen here but not yet different from an offered template or a plain list of languages.
    @State private var editsTemplate = false
    @State private var editsLanguages = false

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section {
                Picker("File name", selection: naming) {
                    ForEach(FileNaming.allCases, id: \.self) { Text(Self.title(of: $0)).tag(FileNaming?.some($0)) }
                    Divider()
                    Text("Custom").tag(FileNaming?.none)
                }
                if naming.wrappedValue == nil {
                    TextField("File name", text: $store.settings.download.filenameTemplate, prompt: Text(DownloadOptions.defaultTemplate))
                        .font(.body.monospaced())
                        .labelsHidden()
                }
            } footer: {
                if naming.wrappedValue == nil {
                    Text("File names use yt-dlp templates. “/” creates subfolders, e.g. \("%(uploader)s/%(title)s.%(ext)s")")
                }
            }
            Section {
                LabeledContent("Subtitle languages") {
                    Menu(languagesTitle) {
                        ForEach(menuCodes, id: \.self) { code in
                            Toggle(TranscriptionLanguages.name(of: code), isOn: Binding(get: { languages.contains(code) }, set: { _ in toggle(code) }))
                        }
                        Divider()
                        Toggle("Custom", isOn: $editsLanguages)
                            .disabled(languages.codes == nil)
                    }
                    .fixedSize()
                    .accessibilityLabel("Subtitle languages")
                    .accessibilityValue(languagesTitle)
                }
                if showsLanguageCodes {
                    TextField("Subtitle languages", text: $store.settings.download.subtitleLanguages, prompt: Text(DownloadOptions().subtitleLanguages))
                        .font(.body.monospaced())
                        .labelsHidden()
                }
            }
        }
    }

    // MARK: File name

    /// nil is Custom.
    private var naming: Binding<FileNaming?> {
        Binding {
            editsTemplate ? nil : FileNaming.allCases.first { $0.template == model.settings.settings.download.filenameTemplate }
        } set: { choice in
            editsTemplate = choice == nil
            if let choice { model.settings.settings.download.filenameTemplate = choice.template }
        }
    }

    private static func title(of naming: FileNaming) -> LocalizedStringKey {
        switch naming {
        case .titleAndID: "Title and ID"
        case .title: "Title"
        case .channelFolder: "Folder per Channel"
        }
    }

    // MARK: Subtitle languages

    private var languages: SubtitleLanguages { SubtitleLanguages(model.settings.settings.download.subtitleLanguages) }
    private var showsLanguageCodes: Bool { editsLanguages || languages.codes == nil }

    private var languagesTitle: String {
        guard let codes = languages.codes, !codes.isEmpty else { return String(localized: "Custom") }
        let names = codes.prefix(3).map { TranscriptionLanguages.name(of: $0) }.joined(separator: ", ")
        return codes.count > 3 ? "\(names) +\(codes.count - 3)" : names
    }

    /// The languages Nokren itself speaks, plus the chosen ones. Any other goes in as a code.
    private var menuCodes: [String] {
        let own = Bundle.main.localizations.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return Set(own + (languages.codes ?? []))
            .sorted { TranscriptionLanguages.name(of: $0).localizedStandardCompare(TranscriptionLanguages.name(of: $1)) == .orderedAscending }
    }

    private func toggle(_ code: String) {
        var languages = languages
        languages.toggle(code)
        model.settings.settings.download.subtitleLanguages = languages.text
    }
}
