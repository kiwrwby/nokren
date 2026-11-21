import NokrenCore
import SwiftUI

struct PresetMenu: View {
    @Binding var options: ImageConversionOptions

    var body: some View {
        PillMenu(ImagePreset.builtIn.first { $0.options == options }?.name ?? "Custom", systemImage: "slider.horizontal.3") {
            ForEach(ImagePreset.builtIn) { preset in
                Button(Self.describe(preset)) { options = preset.options }
            }
        }
        .accessibilityLabel("Preset")
    }

    static func describe(_ preset: ImagePreset) -> String {
        let o = preset.options
        var parts = [o.format.displayName]
        if !o.format.isAlwaysLossless { parts.append(Formatting.percent(o.quality)) }
        if let size = o.maxPixelSize { parts.append("\(size) px") }
        return "\(preset.name) — \(parts.joined(separator: ", "))"
    }
}
