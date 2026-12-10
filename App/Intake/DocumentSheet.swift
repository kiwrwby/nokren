import NokrenCore
import SwiftUI

struct DocumentSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let files: [URL]
    /// Password-protected files nobody has unlocked yet. The field asks for the first one's password and tries it on all.
    @State private var locked: [URL] = []
    @State private var password = ""
    @State private var problem: String?
    @State private var isUnlocking = false

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.document

        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: subtitle) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Form {
                if let first = locked.first {
                    Section {
                        VStack(alignment: .leading) {
                            Text("Password for “\(first.lastPathComponent)”")
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .accessibilityHidden(true)
                            HStack {
                                SecureField("Password for “\(first.lastPathComponent)”", text: $password, prompt: Text(verbatim: ""))
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)
                                Button("Unlock") { Task { await unlock() } }
                                    .fixedSize()
                                    .disabled(password.isEmpty || isUnlocking)
                            }
                        }
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    } footer: {
                        Text("The password is never saved. Nokren forgets it when the conversion ends.")
                    }
                }
                Section {
                    DocumentOptionsControls(options: $store.settings.document)
                } header: {
                    Text("Markdown")
                }
                Section {
                    LabeledContent("Save To") {
                        FolderMenu(folder: store.settings.documentOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                            store.settings.documentOutputFolder = $0
                        }
                    }
                } header: {
                    Text("Output")
                } footer: {
                    Text("Converted on this Mac. Originals are never modified and existing files are never overwritten. Pages that couldn't be read are listed, never guessed.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            SheetFooter(primaryTitle: files.count == 1 ? String(localized: "Convert") : String(localized: "Convert \(files.count)"),
                        isPrimaryEnabled: !isUnlocking, onCancel: model.dismissIntake, onPrimary: convert) {
                SheetPresetMenu(model: model, inputs: files)
            }
        }
        .frame(width: 520)
        .animation(Theme.motion(reduceMotion), value: options.preset)
        .task(id: files) {
            let found = await DocumentPasswords.locked(files.filter { model.documentPasswords.password(for: $0) == nil })
            if !Task.isCancelled { locked = found }
        }
    }

    /// A password that was typed counts without pressing Unlock. Left empty, locked files fail on their own and say why.
    private func convert() {
        guard !locked.isEmpty, !password.isEmpty else { return model.startDocumentConversions(files) }
        Task {
            await unlock()
            // Cancel works while the files are being opened.
            if locked.isEmpty, case .documents(let files) = model.intake { model.startDocumentConversions(files) }
        }
    }

    private func unlock() async {
        guard let first = locked.first, !isUnlocking else { return }
        isUnlocking = true
        defer { isUnlocking = false }
        let (tried, typed) = (locked, password)
        let remaining = await DocumentPasswords.locked(tried, password: typed)
        let opened = tried.filter { !remaining.contains($0) }
        model.documentPasswords.add(typed, for: opened)
        locked.removeAll(where: opened.contains)
        password = ""
        problem = remaining.first == first ? DocumentError.wrongPassword(first.lastPathComponent).localizedDescription : nil
        if let problem { AccessibilityNotification.Announcement(problem).post() }
    }

    private var title: String {
        files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) PDF Documents")
    }

    private var subtitle: String {
        Formatting.bytes(files.compactMap(OutputFile.size(of:)).reduce(0, +))
    }
}
