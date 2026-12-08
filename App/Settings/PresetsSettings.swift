import NokrenCore
import SwiftUI

/// The presets the menu bar, Finder (through Shortcuts), the intake sheets and result menus offer.
struct PresetsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: OperationPreset.ID?
    @State private var deleting: OperationPreset?

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section {
                if store.settings.presets.isEmpty {
                    Text("No presets.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.settings.presets) { preset in
                    row(preset)
                }
                .onMove { store.settings.presets.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("A preset runs its steps in order, each on the files the step before wrote; links are downloaded first. Every step writes a new file and keeps the ones before it.")
            }
            Section {
                Menu("Add Preset", systemImage: "plus") {
                    ForEach(templates, id: \.self) { steps in
                        Button(steps.map(\.title).joined(separator: " › ")) { add(steps) }
                    }
                }
                .fixedSize()
            }
        }
        .formStyle(.grouped)
        .sheet(item: editedPreset) { _ in
            if let index = store.settings.presets.firstIndex(where: { $0.id == editing }) {
                PresetEditor(preset: $store.settings.presets[index]) { editing = nil }
            }
        }
        .confirmationDialog(deleting.map { String(localized: "Delete \($0.name)?") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { preset in
            Button("Delete", role: .destructive) { store.settings.presets.removeAll { $0.id == preset.id } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Files made with it stay where they are.")
        }
    }

    private func row(_ preset: OperationPreset) -> some View {
        HStack(spacing: Theme.Space.medium) {
            Image(systemName: preset.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name.isEmpty ? String(localized: "Untitled") : preset.name)
                Text(preset.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Edit…") { editing = preset.id }
            Menu {
                Button("Duplicate") { duplicate(preset) }
                Button("Delete…", role: .destructive) { deleting = preset }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .accessibilityElement(children: .contain)
    }

    private var editedPreset: Binding<OperationPreset?> {
        Binding(get: { model.settings.settings.presets.first { $0.id == editing } }, set: { if $0 == nil { editing = nil } })
    }

    /// Each operation alone with its saved options, and the audio-then-transcript chain.
    private var templates: [[OperationPreset.Step]] {
        let single = ResultOperation.allCases.map { [model.savedStep($0)] }
        return single + [[model.savedStep(.extractAudio), model.savedStep(.transcribe)]]
    }

    private func add(_ steps: [OperationPreset.Step]) {
        let preset = OperationPreset(name: steps.map(\.title).joined(separator: " › "), steps: steps)
        model.settings.settings.presets.append(preset)
        editing = preset.id
    }

    private func duplicate(_ preset: OperationPreset) {
        guard let index = model.settings.settings.presets.firstIndex(of: preset) else { return }
        let copy = OperationPreset(name: String(localized: "\(preset.name) Copy"), steps: preset.steps)
        model.settings.settings.presets.insert(copy, at: index + 1)
    }
}

struct PresetEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var preset: OperationPreset
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $preset.name)
                }
                ForEach(preset.steps.indices, id: \.self) { index in
                    Section {
                        StepControls(step: $preset.steps[index])
                    } header: {
                        HStack {
                            Label(preset.steps[index].title, systemImage: preset.steps[index].symbol)
                            Spacer()
                            if preset.steps.count > 1 {
                                Button("Remove Step", systemImage: "minus.circle") { preset.steps.remove(at: index) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Remove Step")
                            }
                        }
                    }
                }
                if !preset.isValid {
                    Text("Each step must take the files the step before it writes.")
                        .foregroundStyle(Theme.failure)
                }
                let next = OperationPreset.followers(of: preset.steps, among: ResultOperation.allCases.map(model.savedStep))
                if !next.isEmpty {
                    Section {
                        Menu("Add Step", systemImage: "plus") {
                            ForEach(next, id: \.self) { step in
                                Button(step.title, systemImage: step.symbol) { preset.steps.append(step) }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(Theme.Space.wide)
        }
        .frame(width: 500, height: 560)
    }
}

/// The controls of one step, bound through the step's options.
private struct StepControls: View {
    @Binding var step: OperationPreset.Step

    var body: some View {
        switch step {
        case .convertImage(let options):
            ImageFormatControls(options: bind(options) { .convertImage($0) })
            ImageSizeControls(options: bind(options) { .convertImage($0) })
        case .convertMedia(let options):
            if options.purpose == .extractAudio {
                AudioOptionsControls(options: bind(options) { .convertMedia($0) })
            } else {
                VideoOptionsControls(options: bind(options) { .convertMedia($0) })
            }
        case .transcribe(let options):
            TranscriptionOptionsControls(options: bind(options) { .transcribe($0) })
        case .convertDocument(let options):
            DocumentOptionsControls(options: bind(options) { .convertDocument($0) })
        }
    }

    private func bind<Options>(_ current: Options, _ wrap: @escaping (Options) -> OperationPreset.Step) -> Binding<Options> {
        Binding(get: { current }, set: { step = wrap($0) })
    }
}
