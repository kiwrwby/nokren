import SwiftUI

/// Menu drawn as an option chip, matching `PillToggleStyle`.
struct PillMenu<Content: View>: View {
    let title: String
    let systemImage: String?
    @ContentBuilder var content: Content
    @State private var hovering = false

    init(_ title: String, systemImage: String? = nil, @ContentBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: Theme.Space.tight) {
                if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .font(.callout)
        .tint(.primary)
        .padding(.horizontal, Theme.Space.medium - 2)
        .padding(.vertical, Theme.Space.tight)
        .background(hovering ? Theme.surfaceHover : Theme.fill, in: Capsule())
        .onHover { hovering = $0 }
    }
}
