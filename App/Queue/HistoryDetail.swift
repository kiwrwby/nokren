import NokrenCore
import SwiftUI

struct HistoryDetail: View {
    let entry: HistoryEntry
    let isMissing: Bool

    var body: some View {
        if let failure = entry.failure {
            Text(failure)
                .font(.caption)
                .foregroundStyle(Theme.failure)
                .lineLimit(1)
        } else {
            HStack(spacing: Theme.Space.small - 2) {
                Text(entry.finishedAt, format: .relative(presentation: .named))
                if let bytes = entry.outputBytes {
                    Text("·")
                    Text(Formatting.bytes(bytes))
                }
                if isMissing {
                    Text("· moved or deleted")
                }
            }
            .font(Theme.detail)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
    }
}
