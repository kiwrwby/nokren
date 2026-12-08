import Foundation

/// A named operation with its options, saved with the settings and shared by the window, the menu bar, Finder
/// (through Shortcuts) and the intake sheets. Several steps make a chain: each step runs on the outputs of the step
/// before, as an ordinary job whose origin is that step's job. A link is downloaded first with the saved download
/// settings, so "download, extract audio, transcribe" is a link given to a preset of the last two steps.
public struct OperationPreset: Codable, Sendable, Hashable, Identifiable {
    public enum Step: Codable, Sendable, Hashable {
        case convertImage(ImageConversionOptions)
        case convertMedia(MediaConversionOptions)
        case transcribe(TranscriptionOptions)
        case convertDocument(DocumentOptions)

        public func accepts(_ kind: FileKind) -> Bool {
            switch self {
            case .convertImage: kind == .image
            case .convertMedia(let options): kind == .video || (kind == .audio && options.purpose == .extractAudio)
            case .transcribe: kind == .video || kind == .audio
            case .convertDocument: kind == .document
            }
        }

        /// What the step writes that a later step could take; nil for text (transcripts, Markdown).
        public var produces: FileKind? {
            switch self {
            case .convertImage: .image
            case .convertMedia(let options): options.purpose == .extractAudio ? .audio : .video
            case .transcribe, .convertDocument: nil
            }
        }
    }

    public var id: UUID
    public var name: String
    public var steps: [Step]

    public init(id: UUID = UUID(), name: String, steps: [Step]) {
        self.id = id
        self.name = name
        self.steps = steps
    }

    /// Every step takes what the one before it writes.
    public var isValid: Bool {
        !steps.isEmpty && zip(steps, steps.dropFirst()).allSatisfy { previous, next in previous.produces.map(next.accepts) ?? false }
    }

    public func accepts(_ kind: FileKind) -> Bool {
        isValid && steps[0].accepts(kind)
    }

    /// Links are downloaded first, and downloads are video or audio.
    public var acceptsLinks: Bool { accepts(.video) }

    /// The steps that may follow `steps`; any step when there are none yet.
    public static func followers(of steps: [Step], among candidates: [Step]) -> [Step] {
        guard let last = steps.last else { return candidates }
        guard let kind = last.produces else { return [] }
        return candidates.filter { $0.accepts(kind) }
    }

    /// Seeded into new settings; the user edits or deletes them like their own.
    public static var defaults: [OperationPreset] {
        var audio = MediaConversionOptions()
        audio.purpose = .extractAudio
        var transcription = TranscriptionOptions()
        transcription.model = TranscriptionModel.automatic
        return [
            OperationPreset(name: String(localized: "Compress for Web"),
                            steps: [.convertImage(ImageConversionOptions(format: .webp, quality: 0.82, maxPixelSize: 2560))]),
            OperationPreset(name: String(localized: "Audio and Transcript"),
                            steps: [.convertMedia(audio), .transcribe(transcription)]),
            OperationPreset(name: String(localized: "Agent-Ready Markdown"),
                            steps: [.convertDocument(DocumentOptions(preset: .agent))]),
        ]
    }
}

/// One preset that no longer decodes (a renamed option after an update) is dropped instead of resetting every setting.
struct LossyPresets: Decodable {
    let presets: [OperationPreset]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var presets: [OperationPreset] = []
        while !container.isAtEnd {
            if let preset = try? container.decode(OperationPreset.self) {
                presets.append(preset)
            } else if (try? container.decode(Skipped.self)) == nil {
                break
            }
        }
        self.presets = presets
    }

    private struct Skipped: Decodable {}
}
