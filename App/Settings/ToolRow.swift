import SwiftUI

struct ToolRow: View {
    let name: String
    let path: URL?
    let detail: String?

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: Theme.Space.hair) {
                Label(path == nil ? "Not found" : (detail ?? "Ready"), systemImage: path == nil ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(path == nil ? Theme.accent : .secondary)
                    .monospacedDigit()
                if let path {
                    Text(path.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        } label: {
            Text(name)
        }
    }
}
