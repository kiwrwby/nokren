import SwiftUI

struct NameCell: View {
    let transfer: Transfer

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            TransferGlyph(transfer: transfer, size: 18)
            Text(transfer.title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(transfer.source)
    }
}
