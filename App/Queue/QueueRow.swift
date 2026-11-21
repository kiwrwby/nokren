import SwiftUI

/// Shared row layout for live jobs and history: glyph, title, detail line, trailing actions.
/// `actions` receives the hover state so secondary buttons can stay out of the way until needed.
struct QueueRow<Glyph: View, Detail: View, Actions: View>: View {
    let title: String
    @ContentBuilder var glyph: Glyph
    @ContentBuilder var detail: Detail
    @ContentBuilder var actions: (Bool) -> Actions
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: Theme.Space.medium) {
            glyph
            VStack(alignment: .leading, spacing: Theme.Space.tight + 1) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
            }
            Spacer(minLength: Theme.Space.small)
            actions(isHovering)
        }
        .padding(.horizontal, Theme.Space.small)
        .padding(.vertical, Theme.Space.small - 1)
        .background(isHovering ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}
