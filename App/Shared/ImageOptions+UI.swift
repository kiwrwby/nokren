import NokrenCore

extension ImageConversionOptions {
    /// Toggle-friendly view of `metadata`.
    var stripsMetadata: Bool {
        get { metadata == .strip }
        set { metadata = newValue ? .strip : .keep }
    }

    var usesQualitySlider: Bool {
        !format.isAlwaysLossless && !(lossless && format.hasLosslessOption)
    }
}
