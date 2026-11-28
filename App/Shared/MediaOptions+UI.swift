import NokrenCore

extension MediaConversionOptions {
    /// Sliders are Double-only.
    var audioKilobitsPerSecond: Double {
        get {
            if case .kilobitsPerSecond(let kbps) = audioQuality { return Double(kbps) }
            return 192
        }
        set { audioQuality = .kilobitsPerSecond(min(320, max(48, Int(newValue.rounded())))) }
    }
}
