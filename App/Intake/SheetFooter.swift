import SwiftUI

/// Cancel (esc) and the primary action (⏎), in Liquid Glass button styles.
struct SheetFooter<Leading: View>: View {
    let primaryTitle: String
    var isPrimaryEnabled = true
    let onCancel: () -> Void
    let onPrimary: () -> Void
    @ContentBuilder var leading: Leading

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            leading
            Spacer()
            Button("Cancel", action: onCancel)
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isPrimaryEnabled)
        }
        .controlSize(.large)
        .padding(.horizontal, Theme.Space.wide)
        .padding(.bottom, Theme.Space.wide)
    }
}

extension SheetFooter where Leading == EmptyView {
    init(primaryTitle: String, isPrimaryEnabled: Bool = true, onCancel: @escaping () -> Void, onPrimary: @escaping () -> Void) {
        self.init(primaryTitle: primaryTitle, isPrimaryEnabled: isPrimaryEnabled, onCancel: onCancel, onPrimary: onPrimary) { EmptyView() }
    }
}
