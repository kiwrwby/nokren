import NokrenCore
import SwiftUI

/// Opens the support page in the person's browser, or says why it didn't.
struct SupportButton: View {
    @Environment(AppModel.self) private var model
    let url: URL
    var alignment = HorizontalAlignment.leading
    @State private var failure: String?

    var body: some View {
        VStack(alignment: alignment, spacing: Theme.Space.tight) {
            Button(action: open) {
                HStack(spacing: Theme.Space.tight) {
                    if SupportDestination.isGitHubSponsors(url) { Text(verbatim: "GitHub Sponsors") } else { Text("Support Development") }
                    Image(systemName: "arrow.up.forward")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
            }
            .help("Opens in your browser")
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(Theme.failure)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func open() {
        Task {
            do {
                try await model.supportDevelopment()
                failure = nil
            } catch {
                let message = String(localized: "Couldn't open “\(url.absoluteString)”: \(error.localizedDescription)")
                failure = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }
}
