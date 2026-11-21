import SwiftUI

struct EmptyQueue: View {
    var body: some View {
        ContentUnavailableView {
            Label("Nothing here yet", systemImage: "square.stack.3d.down.right")
        } description: {
            Text("Paste a video link, or drop images to convert them. Everything runs on this Mac.")
        } actions: {
            HStack(spacing: Theme.Space.large) {
                ShortcutHint(key: "⌘V", action: "paste")
                ShortcutHint(key: "⌘O", action: "open")
                ShortcutHint(key: "⌘,", action: "settings")
            }
        }
    }
}
