import SwiftUI

struct QualityMenu: View {
    @Binding var maxHeight: Int?
    static let heights = [2160, 1440, 1080, 720, 480]

    var body: some View {
        PillMenu(maxHeight.map { "≤ \($0)p" } ?? "Best quality") {
            Picker("Quality", selection: $maxHeight) {
                Text("Best available").tag(Int?.none)
                ForEach(Self.heights, id: \.self) { Text("Up to \($0)p").tag(Int?.some($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityLabel("Quality")
    }
}
