import SwiftUI

extension View {
    /// Segments when they fit the sheet, else a pop-up menu: long translations push segments past the 520 pt sheets.
    func segmentedIfFits() -> some View {
        ViewThatFits(in: .horizontal) {
            pickerStyle(.segmented)
            pickerStyle(.menu)
        }
    }
}
