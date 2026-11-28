import SwiftUI

/// Status as symbol + word, so it never depends on color alone.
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
            .accessibilityLabel(transfer.resultIsMissing || transfer.resultIsPartlyMissing ? "Done, \(transfer.resultIsMissing ? "file missing" : "some files missing")" : title)
    }

    private var title: String {
        switch transfer.status {
        case .waiting: "Waiting"
        case .active: transfer.progress?.phase ?? (transfer.isDownload ? "Downloading" : transfer.spec.isTranscription ? "Transcribing" : transfer.spec.isDocumentConversion ? "Converting" : transfer.isAudioExtraction ? "Extracting" : "Converting")
        case .done: transfer.resultIsMissing ? "Missing" : transfer.resultIsPartlyMissing ? "Some Missing" : "Done"
        case .failed: "Failed"
        case .cancelled: "Stopped"
        }
    }

    private var help: String {
        if transfer.resultIsMissing { return "Finished successfully, but the result was moved, deleted or is on a disconnected drive." }
        if transfer.resultIsPartlyMissing { return "Finished successfully, but some of its files are no longer where they were saved." }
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
