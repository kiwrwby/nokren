import SwiftUI

struct ToolRow<Action: View>: View {
    let name: String
    let path: URL?
    let detail: String?
    @ViewBuilder var action: Action

    var body: some View {
        LabeledContent {
            HStack(spacing: Theme.Space.medium) {
                VStack(alignment: .trailing, spacing: 2) {
                    Label(path == nil ? String(localized: "Not found") : (detail ?? String(localized: "Ready")), systemImage: path == nil ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(path == nil ? Color.orange : .secondary)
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
                action
            }
        } label: {
            Text(name)
        }
    }
}

extension ToolRow where Action == EmptyView {
    init(name: String, path: URL?, detail: String?) {
        self.init(name: name, path: path, detail: detail) {}
    }
}
