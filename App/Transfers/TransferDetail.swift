import NokrenCore
import SwiftUI

struct TransferDetail: View {
    @Environment(AppModel.self) private var model
    let transfer: Transfer
    let select: (Transfer.ID) -> Void

    var body: some View {
        Form {
            Section {
                VStack(spacing: Theme.Space.medium) {
                    TransferGlyph(transfer: transfer, size: 120)
                    Text(transfer.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    StatusCell(transfer: transfer)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.small)
            }

            if transfer.status == .active, let progress = transfer.progress {
                Section("Progress") {
                    ProgressCell(transfer: transfer)
                    LabeledContent("Transferred", value: Formatting.progress(progress))
                }
            }

            if let outcome = transfer.outcome {
                let files = transfer.status == .done ? model.resultFiles([transfer.id]) : []
                Section(files.count > 1 ? "Result · \(files.count) Files" : "Result") {
                    ForEach(files) { ResultFileRow(model: model, file: $0) }
                    if let input = outcome.inputBytes {
                        LabeledContent("Original", value: Formatting.bytes(input))
                    }
                    if let output = outcome.outputBytes {
                        LabeledContent("Size", value: Formatting.bytes(output))
                    }
                    if let change = transfer.change {
                        LabeledContent("Saved") { SavingsText(change: change) }
                    }
                    if let language = outcome.language {
                        LabeledContent("Language") {
                            if let confidence = outcome.languageConfidence {
                                Text("\(TranscriptionLanguages.name(of: language)), detected \(confidence.formatted(.percent.precision(.fractionLength(0))))")
                            } else {
                                Text(TranscriptionLanguages.name(of: language))
                            }
                        }
                    }
                    if let speakers = outcome.speakers {
                        LabeledContent("Speakers", value: speakers.formatted())
                    }
                    ForEach(outcome.notes, id: \.self) { note in
                        Label(note, systemImage: "info.circle").foregroundStyle(.secondary)
                    }
                }
            }

            if let package = model.resultFiles([transfer.id]).first(where: { $0.kind == .documentPackage && $0.isUsable }) {
                PackageSummary(url: package.url)
            }

            related

            Section("Source") {
                Text(transfer.source)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .truncationMode(.middle)
                OptionsSummary(spec: transfer.spec)
            }

            if let failure = transfer.failure {
                Section("Error") {
                    Text(failure.message)
                        .foregroundStyle(Theme.failure)
                        .textSelection(.enabled)
                    if !failure.log.isEmpty {
                        LogView(lines: failure.log)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }

    @ViewBuilder private var related: some View {
        let parent = transfer.origin.flatMap { model.transfers([$0]).first }
        let children = model.transfers.filter { $0.origin == transfer.id }
        if transfer.origin != nil || !children.isEmpty {
            Section("Related") {
                if let parent {
                    LabeledContent("Made From") {
                        Button(parent.title) { select(parent.id) }
                            .buttonStyle(.link)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else if transfer.origin != nil {
                    LabeledContent("Made From", value: String(localized: "Removed from List"))
                }
                ForEach(children) { child in
                    LabeledContent(child.id == children.first?.id ? "Used For" : "") {
                        Button(child.title) { select(child.id) }
                            .buttonStyle(.link)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
    }
}

struct ResultFileRow: View {
    let model: AppModel
    let file: ResultFile

    var body: some View {
        LabeledContent {
            Menu {
                ResultMenu(model: model, files: [file])
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .help("Actions for this file")
            .accessibilityLabel("Actions for \(file.recorded.lastPathComponent)")
        } label: {
            HStack(spacing: Theme.Space.small) {
                if file.isUsable {
                    Thumbnail(url: file.url, size: 28)
                } else {
                    Image(systemName: "questionmark.folder")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.url.lastPathComponent)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if let state {
                        Text(state)
                            .font(.caption)
                            .foregroundStyle(file.isUsable ? Color.secondary : Color.orange)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            }
            .help(file.url.path)
        }
        .contentShape(.rect)
        .contextMenu { ResultMenu(model: model, files: [file]) }
        .onTapGesture(count: 2) { model.open([file]) }
        .onDrag { (file.isUsable ? NSItemProvider.result(file.url) : nil) ?? NSItemProvider() }
        .accessibilityAction(named: "Open") { model.open([file]) }
        .accessibilityAction(named: "Quick Look") { model.quickLook([file]) }
    }

    private var state: String? {
        switch file.availability {
        case .available: nil
        case .moved: String(localized: "Moved to \((file.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)")
        case .missing: String(localized: "Missing: moved, renamed or deleted")
        case .volumeUnavailable(let volume): String(localized: "On “\(volume)”, which isn't connected")
        case .noPermission: String(localized: "No permission to read")
        }
    }
}

struct PackageSummary: View {
    let url: URL
    @State private var index: DocumentPackage.Index?
    @State private var failed = false

    var body: some View {
        Section("Agent-Ready Package") {
            if let index {
                LabeledContent("Pages", value: "\(index.source.pages)")
                LabeledContent("Chunks", value: "\(index.chunks.count)")
                LabeledContent("Figures", value: "\(index.assets.count)")
                LabeledContent("Tokens", value: "≈ \(index.documentTokens.formatted())")
                if !index.warnings.isEmpty {
                    LabeledContent("Warnings", value: "\(index.warnings.count)")
                }
            } else if failed {
                Text("index.json couldn't be read.")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            let url = url
            index = await Task.detached(priority: .userInitiated) { try? DocumentConverter.index(in: url) }.value
            failed = index == nil
        }
    }
}
