import NokrenCore
import SwiftUI

struct TransferDetail: View {
    @Environment(AppModel.self) private var model
    let transfer: Transfer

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
                Section("Result") {
                    ForEach(outcome.outputs, id: \.self) { output in
                        LabeledContent {
                            Button("Show", systemImage: "folder") { model.reveal([output]) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        } label: {
                            Text(output.lastPathComponent)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                    }
                    if let input = outcome.inputBytes {
                        LabeledContent("Original", value: Formatting.bytes(input))
                    }
                    if let output = outcome.outputBytes {
                        LabeledContent("Size", value: Formatting.bytes(output))
                    }
                    if let change = transfer.change {
                        LabeledContent("Saved") { SavingsText(change: change) }
                    }
                    ForEach(outcome.notes, id: \.self) { note in
                        Label(note, systemImage: "info.circle").foregroundStyle(.orange)
                    }
                }
            }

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
}
