import SwiftUI

struct SizeMenu: View {
    @Binding var maxPixelSize: Int?
    static let sizes = [4096, 2560, 2048, 1600, 1080, 640]

    var body: some View {
        PillMenu(maxPixelSize.map { "≤ \($0) px" } ?? "Original size", systemImage: "arrow.up.left.and.arrow.down.right") {
            Picker("Size", selection: $maxPixelSize) {
                Text("Original size").tag(Int?.none)
                ForEach(Self.sizes, id: \.self) { Text("Longest side \($0) px").tag(Int?.some($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityLabel("Size")
    }
}
