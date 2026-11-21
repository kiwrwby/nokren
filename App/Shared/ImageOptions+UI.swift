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

extension ImageConversionOptions {
    /// The built-in preset these options match exactly, if any; setting one applies it.
    var preset: ImagePreset? {
        get { ImagePreset.builtIn.first { $0.options == self } }
        set { if let newValue { self = newValue.options } }
    }
}
