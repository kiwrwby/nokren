import SwiftUI

struct UnsupportedSheet: View {
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        VStack(spacing: Theme.Space.large) {
            ContentUnavailableView {
                Label("Nothing to Do with These Yet", systemImage: "questionmark.folder")
            } description: {
                Text("Nokren converts images and downloads links for now. Video and audio conversion is next.\n\n\(files.map(\.lastPathComponent).prefix(4).joined(separator: ", "))")
            }
            Button("OK", action: model.dismissIntake)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(Theme.Space.wide)
        .frame(width: 420)
    }
}
