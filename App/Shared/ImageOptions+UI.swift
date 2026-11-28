import NokrenCore

extension ImageConversionOptions {
    var stripsMetadata: Bool {
        get { metadata == .strip }
        set { metadata = newValue ? .strip : .keep }
    }

    var usesQualitySlider: Bool {
        !format.isAlwaysLossless && !(lossless && format.hasLosslessOption)
    }
}

extension ImageConversionOptions {
    var preset: ImagePreset? {
        get { ImagePreset.builtIn.first { $0.options == self } }
        set { if let newValue { self = newValue.options } }
    }
}
