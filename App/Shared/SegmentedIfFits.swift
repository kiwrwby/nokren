import SwiftUI

extension View {
    /// Segments when they fit the sheet, else a pop-up menu: doubled pseudo strings and long translations made the
    /// segments wider than the 520 pt sheets, and the whole form spilled out of both sides.
    func segmentedIfFits() -> some View {
        ViewThatFits(in: .horizontal) {
            pickerStyle(.segmented)
            pickerStyle(.menu)
        }
    }
}
