import NokrenCore
import SwiftUI

struct AudioFormatMenu: View {
    @Binding var format: DownloadOptions.AudioFormat

    var body: some View {
        PillMenu(Self.title(format)) {
            Picker("Format", selection: $format) {
                Text("Original — no re-encoding").tag(DownloadOptions.AudioFormat.original)
                Divider()
                ForEach([DownloadOptions.AudioFormat.m4a, .mp3, .opus, .flac], id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityLabel("Audio format")
    }

    static func title(_ format: DownloadOptions.AudioFormat) -> String {
        switch format {
        case .original: "Original audio"
        case .m4a: "M4A (AAC)"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .flac: "FLAC"
        }
    }
}
