import SwiftUI

struct UnsupportedCard: View {
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        IntakeCard {
            Image(systemName: "questionmark.folder")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: Theme.Size.glyph, height: Theme.Size.glyph)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .accessibilityHidden(true)
            CardTitle(title: "Nothing to do with these yet", subtitle: files.map(\.lastPathComponent).prefix(4).joined(separator: ", "))
            Spacer(minLength: 0)
        } content: {
            Text("Nokren converts images and downloads links for now. Video and audio conversion is next.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } footer: {
            Spacer()
            Button("OK", action: model.dismissIntake)
                .buttonStyle(.pill)
                .keyboardShortcut(.defaultAction)
        }
    }
}
