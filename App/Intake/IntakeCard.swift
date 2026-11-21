import SwiftUI

/// Frame for a pending action: header, options, and a footer with Cancel (esc) and the primary action (⏎).
struct IntakeCard<Header: View, Content: View, Footer: View>: View {
    @ContentBuilder var header: Header
    @ContentBuilder var content: Content
    @ContentBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium + 2) {
            HStack(alignment: .center, spacing: Theme.Space.medium) {
                header
            }
            content
            HStack(spacing: Theme.Space.small) {
                footer
            }
            .padding(.top, Theme.Space.tight)
        }
        .padding(Theme.Space.large)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.hairline))
    }
}
