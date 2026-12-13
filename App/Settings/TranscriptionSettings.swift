import AppKit
import NokrenCore
import SwiftUI

/// The model store: download policy, folder, the catalog with what's installed, and custom models.
struct TranscriptionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: TranscriptionModel.Installed?
    @State private var deletingSpeakers = false
    @State private var addsFromHub = false

    var body: some View {
        @Bindable var store = model.settings
        let _ = model.modelStoreRevision
        let folder = TranscriptionModel.modelsDirectory
        let installed = TranscriptionModel.installed(store: folder)
        Form {
            if let reason = model.transcriptionUnavailable {
                Section {
                    Label(reason.localizedDescription, systemImage: "exclamationmark.triangle")
                }
            }
            Section {
                Picker("Model Downloads", selection: $store.settings.transcriptionModels.policy) {
                    Text("Always Ask").tag(ModelDownloadPolicy.ask)
                    Text("Automatic").tag(ModelDownloadPolicy.automatic)
                    Text("Offline Only").tag(ModelDownloadPolicy.offline)
                }
                LabeledContent("Folder") {
                    FolderMenu(folder: store.settings.transcriptionModels.folder, placeholder: "Application Support", allowsPlaceholder: true) {
                        store.settings.transcriptionModels.folder = $0
                    }
                    .disabled(model.modelStoreBusy)
                    .help(model.modelStoreBusy ? String(localized: "Available when no transcription, model download or import is in progress.") : "")
                }
                LabeledContent("On Disk", value: Formatting.bytes(installed.reduce(SpeakerModel.diskUsage(store: folder)) { $0 + $1.bytes }))
            } footer: {
                Text(policyExplanation(store.settings.transcriptionModels.policy)
                     + " " + String(localized: "Changing the folder doesn't move models already downloaded."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Models") {
                ForEach(TranscriptionModel.catalog) { item in
                    let local = installed.first { $0.name == item.name }
                    ModelRow(title: item.displayName, detail: item.multilingual ? item.note : String(localized: "English only"),
                             size: local?.bytes ?? Int64(item.megabytes) * 1_000_000, installed: local != nil) {
                        if let local {
                            deleteButton(local)
                        } else {
                            ModelDownloadRow(name: item.name, title: "")
                                .labelsHidden()
                        }
                    }
                }
                ForEach(installed.filter { $0.catalogItem == nil }) { local in
                    ModelRow(title: local.name, detail: local.multilingual ? String(localized: "Imported") : String(localized: "Imported, English only"),
                             size: local.bytes, installed: true) { deleteButton(local) }
                }
            }

            Section {
                let speakers = SpeakerModel.isDownloaded(store: folder)
                ModelRow(title: SpeakerModel.displayName, detail: String(localized: "Identify Speakers in the Transcribe options"),
                         size: speakers ? SpeakerModel.diskUsage(store: folder) : Int64(SpeakerModel.megabytes) * 1_000_000, installed: speakers) {
                    if speakers {
                        Button("Delete…") { deletingSpeakers = true }
                            .disabled(model.modelInUse(SpeakerModel.name))
                            .help(model.modelInUse(SpeakerModel.name) ? String(localized: "A queued or running job needs this model.") : "")
                    } else {
                        ModelDownloadRow(name: SpeakerModel.name, title: "")
                            .labelsHidden()
                    }
                }
            } header: {
                Text("Speaker Identification")
            } footer: {
                Text("Pyannote models from SpeakerKit (CC BY 4.0), used only when a transcription asks for speaker labels. Voices are compared within one recording; nothing about a voice is stored.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    if model.isImportingModel {
                        ProgressView().controlSize(.small)
                        Text("Checking the model…").foregroundStyle(.secondary)
                    } else if let failure = model.modelImportFailure {
                        Text(failure).font(.caption).foregroundStyle(Theme.failure)
                    }
                    Spacer()
                    Button("Import Model Folder…", action: importModel)
                        .disabled(model.isImportingModel)
                    Button("Add from Hugging Face…") { addsFromHub = true }
                        .disabled(store.settings.transcriptionModels.policy == .offline)
                }
            } footer: {
                Text("Nokren runs WhisperKit Core ML models: a folder with AudioEncoder, TextDecoder and MelSpectrogram .mlmodelc, config.json and the tokenizer. GGUF, PyTorch and safetensors models don't run here. A model is loaded once before it's installed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(deleting.map { String(localized: "Delete \($0.catalogItem?.displayName ?? $0.name)?") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { local in
            Button("Delete", role: .destructive) { model.deleteTranscriptionModel(local.name) }
            // Ours, not the system's: AppKit has no Kazakh, Uzbek, Bengali or Urdu and would show "Cancel".
            Button("Cancel", role: .cancel) {}
        } message: { local in
            Text("This frees \(Formatting.bytes(local.bytes)). Catalog models can be downloaded again; an imported model needs its folder again.")
        }
        .confirmationDialog("Delete the speaker model?", isPresented: $deletingSpeakers, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteTranscriptionModel(SpeakerModel.name) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transcriptions with speaker labels need it again; it can be downloaded again.")
        }
        .sheet(isPresented: $addsFromHub) { HubModelSheet() }
    }

    private func deleteButton(_ local: TranscriptionModel.Installed) -> some View {
        Button("Delete…") { deleting = local }
            .disabled(model.modelInUse(local.name))
            .help(model.modelInUse(local.name) ? String(localized: "A queued or running job needs this model.") : "")
    }

    private func policyExplanation(_ policy: ModelDownloadPolicy) -> String {
        switch policy {
        case .ask: String(localized: "Models download only when you press Download, or when you or an agent you asked passes --download-model or allow_model_download.")
        case .automatic: String(localized: "A transcription that needs a missing model downloads it first, from the app, Finder, Shortcuts, the command line or an agent.")
        case .offline: String(localized: "Nothing is downloaded, not even when an agent asks. Transcription uses the models already here.")
        }
    }

    private func importModel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Choose a WhisperKit model folder. Nokren checks it and copies it into its model folder.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.importTranscriptionModel(from: url)
    }
}

private struct ModelRow<Actions: View>: View {
    let title: String
    let detail: String
    let size: Int64
    let installed: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        LabeledContent {
            actions()
        } label: {
            Text(title)
            Text(installed ? "\(detail) · \(Formatting.bytes(size))" : "\(detail) · ~\(Formatting.bytes(size))")
        }
    }
}

/// A WhisperKit model from any Hugging Face repository, pinned to a revision when wanted.
private struct HubModelSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var folder = ""
    @State private var revision = "main"
    @State private var tokenizer = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Repository", text: $repository, prompt: Text("argmaxinc/whisperkit-coreml"))
                    TextField("Model Folder", text: $folder, prompt: Text("distil-whisper_distil-large-v3"))
                    TextField("Revision", text: $revision, prompt: Text("main, a tag or a commit"))
                    TextField("Tokenizer Repository", text: $tokenizer, prompt: Text("Only if the folder has no tokenizer"))
                } footer: {
                    if let problem {
                        Text(problem).font(.caption).foregroundStyle(Theme.failure)
                    } else {
                        Text("Only the model's Core ML files and its JSON configuration are downloaded; nothing from the repository is run. The model is checked and loaded once before it's installed. Progress shows in the model list.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download", action: download)
                    .keyboardShortcut(.defaultAction)
                    .disabled(repository.isEmpty || folder.isEmpty)
            }
            .padding(Theme.Space.large)
        }
        .frame(width: 460)
    }

    private func download() {
        do {
            let trimmed = tokenizer.trimmingCharacters(in: .whitespaces)
            let source = try TranscriptionModel.Source(repo: repository.trimmingCharacters(in: .whitespaces),
                                                       folder: folder.trimmingCharacters(in: .whitespaces),
                                                       revision: revision.trimmingCharacters(in: .whitespaces),
                                                       tokenizerRepo: trimmed.isEmpty ? nil : trimmed)
            model.downloadTranscriptionModel(source)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
