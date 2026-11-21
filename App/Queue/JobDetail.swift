import NokrenCore
import SwiftUI

/// Second line of a job row: progress while running, the result or the reason afterwards.
struct JobDetail: View {
    let state: JobState
    @State private var showsLog = false

    var body: some View {
        switch state {
        case .queued:
            Text("Waiting")
                .font(Theme.detail)
                .foregroundStyle(.tertiary)
        case .running(let progress):
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                ProgressLine(fraction: progress.fraction)
                HStack {
                    Text(Formatting.progress(progress))
                    Spacer()
                    if let fraction = progress.fraction, progress.phase == nil {
                        Text(Formatting.percent(fraction))
                            .contentTransition(.numericText(value: fraction))
                    }
                }
                .font(Theme.detail)
                .foregroundStyle(.secondary)
            }
        case .succeeded(let outcome):
            VStack(alignment: .leading, spacing: Theme.Space.hair) {
                HStack(spacing: Theme.Space.small - 2) {
                    Text(Formatting.outcome(outcome))
                    if let change = Formatting.change(outcome) {
                        SavingsBadge(change: change)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                ForEach(outcome.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .foregroundStyle(.orange)
                }
            }
            .font(Theme.detail)
            .foregroundStyle(.secondary)
        case .failed(let failure):
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.small - 2) {
                Text(failure.message)
                    .foregroundStyle(Theme.failure)
                    .lineLimit(2)
                if !failure.log.isEmpty {
                    Button("Details") { showsLog = true }
                        .buttonStyle(.link)
                        .popover(isPresented: $showsLog) { LogView(lines: failure.log) }
                }
            }
            .font(.caption)
        case .cancelled:
            Text("Cancelled")
                .font(Theme.detail)
                .foregroundStyle(.tertiary)
        }
    }
}
