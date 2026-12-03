import NokrenCore
import SwiftUI

struct LinkCleaningCard: View {
    @Environment(AppModel.self) private var model
    let note: AppModel.LinkCleaningNote
    let dismiss: () -> Void

    private var result: LinkCleaning { note.result }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: symbol)
                    .font(.callout.weight(.medium))
                    .symbolRenderingMode(.hierarchical)
                Spacer(minLength: Theme.Space.small)
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
            }
            if result.status != .invalid {
                Text(result.cleaned)
                    .font(.caption.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if result.status != .invalid {
                HStack(spacing: Theme.Space.small) {
                    Button("Copy") { model.copyToClipboard(result.cleaned) }
                        .help("Copy the cleaned link")
                    if result.cleaned != result.original {
                        Button("Copy Original") { model.copyToClipboard(result.original) }
                    }
                    Spacer(minLength: 0)
                    Button("Download", systemImage: "arrow.down") { model.startQuickDownloads(result.cleaned) }
                        .help("Download with the saved settings")
                }
                .controlSize(.small)
                .padding(.top, Theme.Space.tight)
            }
        }
        .padding(Theme.Space.small)
        .background(.fill.quaternary, in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch result.status {
        case .cleaned: note.automatic ? String(localized: "Cleaned a copied link") : String(localized: "Cleaned and copied")
        case .clean: String(localized: "Already clean, copied")
        case .skipped: String(localized: "Kept as is, copied")
        case .invalid: String(localized: "No link to clean")
        }
    }

    private var symbol: String {
        switch result.status {
        case .cleaned: "wand.and.sparkles"
        case .clean: "checkmark.circle"
        case .skipped: "lock.shield"
        case .invalid: "questionmark.circle"
        }
    }

    private var detail: String? {
        var parts: [String] = []
        if !result.unwrapped.isEmpty {
            parts.append(String(localized: "Unwrapped a redirect from \(result.unwrapped.joined(separator: ", "))."))
        }
        if !result.removed.isEmpty {
            let names = result.removed.map { $0.count > 1 ? "\($0.name) ×\($0.count)" : $0.name }
            parts.append(String(localized: "Removed \(names.joined(separator: ", ")).", comment: "Tracking parameters removed from a link, e.g. Removed utm_source, fbclid."))
        }
        parts += result.warnings
        if result.status == .invalid {
            parts.append(String(localized: "Copy a single web link, then try again."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
