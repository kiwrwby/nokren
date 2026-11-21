import SwiftUI

struct SheetHeader<Leading: View>: View {
    let title: String
    let subtitle: String
    @ContentBuilder var leading: Leading

    var body: some View {
        HStack(spacing: Theme.Space.medium) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3)
                    .bold()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.wide)
        .padding(.top, Theme.Space.wide)
    }
}
