import NokrenCore
import SwiftUI

struct DocumentSettings: View {
    @Environment(AppModel.self) private var model
    @State private var cacheBytes: Int64 = -1
    @State private var cachePackages = 0
    @State private var confirmClearCache = false

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section {
                LabeledContent("Cache") {
                    HStack(spacing: Theme.Space.medium) {
                        Text(cacheLabel)
                        Button("Clear Now", role: .destructive) { confirmClearCache = true }
                            .disabled(cachePackages == 0)
                            .confirmationDialog("Clear the converted document cache? Originals and converted files are never touched.", isPresented: $confirmClearCache, titleVisibility: .visible) {
                                Button("Clear Cache", role: .destructive) { Task { await clearCache() } }
                                Button("Cancel", role: .cancel) {}
                            }
                    }
                }
                Picker("Keep At Most", selection: $store.settings.documentCache.limitBytes) {
                    Text("500 MB").tag(500_000_000)
                    Text("1 GB").tag(1_000_000_000)
                    Text("2 GB").tag(2_000_000_000)
                    Text("5 GB").tag(5_000_000_000)
                    Text("Unlimited").tag(0)
                }
                Picker("Remove Unused After", selection: $store.settings.documentCache.maxAgeDays) {
                    Text("1 Week").tag(7)
                    Text("30 Days").tag(30)
                    Text("90 Days").tag(90)
                    Text("Never").tag(0)
                }
            } footer: {
                Text("PDF to Markdown runs on this Mac. Converted packages are cached in ~/Library/Caches/Nokren/documents. The least recently used are removed to stay under the limit; documents in use are never removed.")
            }
        }
        .task { await refreshCache() }
        // A lower limit takes effect now, not after the next conversion.
        .onChange(of: store.settings.documentCache) { _, policy in
            Task {
                _ = await Task.detached(priority: .utility) { DocumentCache.applyPolicy(policy) }.value
                await refreshCache()
            }
        }
    }

    private var cacheLabel: String {
        if cacheBytes < 0 { return "…" }
        let size = Formatting.bytes(cacheBytes)
        return switch cachePackages {
        case 0: String(localized: "Empty")
        case 1: String(localized: "\(size) · 1 document")
        default: String(localized: "\(size) · \(cachePackages) documents")
        }
    }

    private func refreshCache() async {
        let entries = await Task.detached { DocumentCache.entries() }.value
        cacheBytes = entries.reduce(0) { $0 + $1.bytes }
        cachePackages = entries.count
    }

    private func clearCache() async {
        _ = await Task.detached { DocumentCache.clear() }.value
        await refreshCache()
    }
}
