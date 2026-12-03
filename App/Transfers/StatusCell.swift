import SwiftUI

struct StatusCell: View {
    let transfer: Transfer

    var body: some View {
        // Color on the symbol only: neutral text stays legible on a selected (accent-filled) row.
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .symbolRenderingMode(.hierarchical)
        }
            .lineLimit(1)
            .help(transfer.failure?.message ?? help)
            .accessibilityLabel(transfer.resultIsMissing ? String(localized: "Done, file missing") : transfer.resultIsPartlyMissing ? String(localized: "Done, some files missing") : title)
    }

    private var title: String {
        switch transfer.status {
        case .waiting: String(localized: "Waiting")
        case .active: transfer.progress?.phase.map(Formatting.phase) ?? (transfer.isDownload ? String(localized: "Downloading") : transfer.spec.isTranscription ? String(localized: "Transcribing") : transfer.spec.isDocumentConversion ? String(localized: "Converting") : transfer.isAudioExtraction ? String(localized: "Extracting") : String(localized: "Converting"))
        case .done: transfer.resultIsMissing ? String(localized: "Missing") : transfer.resultIsPartlyMissing ? String(localized: "Some Missing") : String(localized: "Done")
        case .failed: String(localized: "Failed")
        // Its own key: the sidebar filter's "Stopped" names a group of transfers, and many languages inflect the two differently.
        case .cancelled: String(localized: "transfer.status.stopped", defaultValue: "Stopped", comment: "Status of one stopped transfer")
        }
    }

    private var help: String {
        if transfer.resultIsMissing { return String(localized: "Finished successfully, but the result was moved, deleted or is on a disconnected drive.") }
        if transfer.resultIsPartlyMissing { return String(localized: "Finished successfully, but some of its files are no longer where they were saved.") }
        return title
    }

    private var symbol: String {
        switch transfer.status {
        case .waiting: "clock"
        case .active: transfer.isDownload ? "arrow.down.circle" : transfer.isAudioExtraction ? "waveform" : "gearshape.2"
        case .done: transfer.resultIsMissing || transfer.resultIsPartlyMissing ? "questionmark.folder.fill" : "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "stop.circle"
        }
    }

    private var color: Color {
        switch transfer.status {
        case .waiting, .cancelled: .secondary
        case .active: .accentColor
        case .done: transfer.resultIsMissing || transfer.resultIsPartlyMissing ? .orange : .green
        case .failed: Theme.failure
        }
    }
}
