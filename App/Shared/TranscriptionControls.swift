import NokrenCore
import SwiftUI

/// Every language WhisperKit decodes, searchable by its name in the current language, its English name or its code.
struct LanguagePicker: View {
    @Binding var code: String
    /// An English-only model offers Detect and English.
    let multilingual: Bool
    @State private var showsList = false
    @State private var query = ""

    var body: some View {
        LabeledContent("Language") {
            Button(title) { showsList = true }
                .popover(isPresented: $showsList, arrowEdge: .trailing) { list }
                .accessibilityHint("Opens a searchable list of languages")
        }
    }

    private var title: String {
        code == TranscriptionLanguages.automatic ? String(localized: "Detect") : TranscriptionLanguages.name(of: code)
    }

    private var matches: [String] {
        let codes = TranscriptionLanguages.supported(multilingual: multilingual)
            .sorted { TranscriptionLanguages.name(of: $0).localizedStandardCompare(TranscriptionLanguages.name(of: $1)) == .orderedAscending }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return codes }
        let english = Locale(identifier: "en")
        return codes.filter { code in
            [TranscriptionLanguages.name(of: code), TranscriptionLanguages.name(of: code, locale: english), code]
                .contains { $0.localizedStandardContains(needle) }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Search Languages", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(Theme.Space.medium)
            List {
                if query.isEmpty {
                    row(TranscriptionLanguages.automatic, title: String(localized: "Detect"), detail: String(localized: "Whisper picks the language"))
                }
                ForEach(matches, id: \.self) { row($0, title: TranscriptionLanguages.name(of: $0), detail: $0) }
            }
            .listStyle(.plain)
        }
        .frame(width: 280, height: 340)
    }

    private func row(_ value: String, title: String, detail: String) -> some View {
        Button {
            code = value
            showsList = false
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text(detail).foregroundStyle(.secondary)
                if value == code {
                    Image(systemName: "checkmark").accessibilityLabel("Selected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Automatic, the catalog and models the user imported or downloaded from elsewhere.
struct TranscriptionModelPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var name: String

    var body: some View {
        let _ = model.modelStoreRevision
        let custom = TranscriptionModel.installed().filter { $0.catalogItem == nil }
        Picker("Model", selection: $name) {
            Text("Automatic (Best Installed)").tag(TranscriptionModel.automatic)
            Divider()
            ForEach(TranscriptionModel.catalog) { item in
                Text("\(item.displayName) — ~\(item.megabytes) MB").tag(item.name)
            }
            if !custom.isEmpty {
                Divider()
                ForEach(custom) { Text($0.name).tag($0.name) }
            }
        }
    }
}

/// Translate and vocabulary, behind a disclosure so the default sheet stays short.
struct TranscriptionAdvancedOptions: View {
    @Binding var options: TranscriptionOptions
    let multilingual: Bool
    @AppStorage("showsAdvancedTranscription") private var expanded = false

    /// A button, not a DisclosureGroup: in a grouped Form the group's triangle ignores AXPress, so VoiceOver couldn't open it.
    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            Label("Advanced", systemImage: expanded ? "chevron.down" : "chevron.right")
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        if expanded {
            Toggle("Translate to English", isOn: $options.translatesToEnglish)
                .disabled(!multilingual)
                .help("Whisper's translate task: speech in any supported language, English text out. English-only models can't translate.")
            TextField("Vocabulary", text: $options.vocabulary, prompt: Text("Names and terms to expect"))
                .help("Spellings Whisper should prefer, such as names and product terms, in the speech's language.")
        }
    }
}
