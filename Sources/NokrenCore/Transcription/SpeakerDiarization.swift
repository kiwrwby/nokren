import Foundation
import WhisperKit

/// SpeakerKit's pyannote models (segmenter, embedder, PLDA): MIT framework, CC BY 4.0 weights (segmentation-3.0 MIT,
/// WeSpeaker VoxCeleb CC BY 4.0, VBx PLDA Apache-2.0). Installed next to the transcription models, under the same
/// download policy, from one pinned commit of argmaxinc/speakerkit-coreml.
public enum SpeakerModel {
    /// The folder in the models store; reserved, so a transcription model can't take or delete it.
    public static let name = "speakerkit-pyannote-v3"
    public static let displayName = "Pyannote 3 (SpeakerKit)"
    /// Measured: the three model folders at `revision` hold 11.25 MB.
    public static let megabytes = 12
    public static let maxSpeakerCount = 20
    static let repo = "argmaxinc/speakerkit-coreml"
    /// A commit, not a branch: what installs is exactly what was checked, and every file's hash comes from its listing.
    static let revision = "556fc52a13327837688f02289457cded017802e9"
    /// The variants SpeakerKit picks on macOS 15 and later, and the compiled models each folder must hold.
    static let parts: [(folder: String, models: [String])] = [
        ("speaker_segmenter/pyannote-v3/W8A16", ["SpeakerSegmenter"]),
        ("speaker_embedder/pyannote-v3/W8A16", ["SpeakerEmbedder", "SpeakerEmbedderPreprocessor"]),
        ("speaker_clusterer/pyannote-v4/W32A32", ["PldaProjector"]),
    ]

    public static func folder(store: URL = TranscriptionModel.modelsDirectory) -> URL {
        store.appending(path: name, directoryHint: .isDirectory)
    }

    public static func isDownloaded(store: URL = TranscriptionModel.modelsDirectory) -> Bool {
        let root = folder(store: store)
        return parts.allSatisfy { part in
            part.models.allSatisfy { FileManager.default.fileExists(atPath: root.appending(path: "\(part.folder)/\($0).mlmodelc/coremldata.bin").path) }
        }
    }

    public static func diskUsage(store: URL = TranscriptionModel.modelsDirectory) -> Int64 {
        isDownloaded(store: store) ? TranscriptionModel.diskUsage(of: folder(store: store)) : 0
    }

    static func plan() async throws -> TranscriptionModel.DownloadPlan {
        var files: [TranscriptionModel.DownloadPlan.File] = []
        for part in parts { files += try await TranscriptionModel.listing(repo: repo, folder: part.folder, revision: revision) }
        guard parts.allSatisfy({ part in part.models.allSatisfy { model in files.contains { $0.path.hasPrefix("\(part.folder)/\(model).mlmodelc/") } } }) else {
            throw TranscriptionError.speakerModelDownloadFailed(String(localized: "\(repo) no longer has the speaker models Nokren expects"))
        }
        return TranscriptionModel.DownloadPlan(files: files)
    }

    /// Like `TranscriptionModel.download`: never under the offline policy, size and free space checked before any
    /// byte moves, every file checked against its hash, the finished folder swapped in with one rename.
    @discardableResult
    public static func download(store: URL = TranscriptionModel.modelsDirectory,
                                policy: ModelDownloadPolicy = TranscriptionModelSettings.current.policy,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard policy != .offline else { throw TranscriptionError.downloadsOff }
        let fileManager = FileManager.default
        do {
            let plan = try await plan()
            try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
            try TranscriptionModel.check(plan, name: displayName, maxBytes: nil, availableBytes: TranscriptionModel.availableBytes(at: store))
            let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: store, create: true)
            defer { try? fileManager.removeItem(at: staging) }
            let hub = try await TranscriptionModel.fetch(plan, revision: { _ in revision }, into: staging, progress: progress)
            let downloaded = hub.localRepoLocation(HubApiWrapper.Repo(id: repo))
            // Only the three model folders; the Hub client's own cache folder stays behind.
            let model = staging.appending(path: name, directoryHint: .isDirectory)
            for top in Set(parts.map { String($0.folder.split(separator: "/")[0]) }) {
                try fileManager.createDirectory(at: model, withIntermediateDirectories: true)
                try fileManager.moveItem(at: downloaded.appending(path: top), to: model.appending(path: top))
            }
            try Task.checkCancellation()
            let target = folder(store: store)
            do {
                try fileManager.moveItem(at: model, to: target)
            } catch {
                guard fileManager.fileExists(atPath: target.path) else { throw error }
                _ = try fileManager.replaceItemAt(target, withItemAt: model)
            }
            progress?(1)
            return target
        } catch TranscriptionError.modelDownloadFailed(let reason) {
            // The shared listing and fetch name the transcription model; this is the speaker model.
            throw TranscriptionError.speakerModelDownloadFailed(reason)
        } catch let error as TranscriptionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.speakerModelDownloadFailed(TranscriptionModel.unreachable(error))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.speakerModelDownloadFailed(error.localizedDescription)
        }
    }

    /// A model loaded by a running transcription stays in memory until it's unloaded.
    public static func delete(store: URL = TranscriptionModel.modelsDirectory) throws {
        let target = folder(store: store)
        guard FileManager.default.fileExists(atPath: target.path) else { throw TranscriptionError.speakerModelMissing }
        try FileManager.default.removeItem(at: target)
    }

    /// "Speaker 2", or the name given for the second person to speak.
    public static func label(_ speaker: Int, names: [String]) -> String {
        let given = names.indices.contains(speaker - 1) ? cleaned(names[speaker - 1]) : ""
        return given.isEmpty ? String(localized: "Speaker \(speaker)") : given
    }

    /// One line, no control characters, at most 60 characters: names end up in subtitle cues and JSON.
    static func cleaned(_ name: String) -> String {
        let flat = name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        return String(flat.trimmingCharacters(in: .whitespaces).prefix(60))
    }
}

/// One stretch of one speaker's voice, as SpeakerKit found it. `speaker` is SpeakerKit's cluster id.
struct SpeakerTurn: Equatable, Sendable {
    var speaker: Int
    var start: Double
    var end: Double
}

/// Puts speaker labels on Whisper's segments by word timing. A segment whose words change speaker is split there;
/// a segment without word timings takes the speaker it overlaps most. No text is ever dropped.
enum SpeakerAlignment {
    struct Word: Equatable {
        var start: Double
        var end: Double
        var text: String
    }

    struct Line: Equatable {
        var start: Double
        var end: Double
        var text: String
        var language: String?
        var words: [Word]
    }

    /// Within this distance a word outside every turn (a pause, a breath) still takes the nearest speaker.
    static let reach = 1.0

    static func label(_ lines: [Line], turns: [SpeakerTurn]) -> [TranscriptionSegment] {
        let turns = turns.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var ordinals: [Int: Int] = [:]
        func ordinal(_ cluster: Int?) -> Int? {
            guard let cluster else { return nil }
            if let known = ordinals[cluster] { return known }
            ordinals[cluster] = ordinals.count + 1
            return ordinals[cluster]
        }
        var output: [TranscriptionSegment] = []
        var previous: Int?
        for line in lines {
            guard line.words.count > 1 else {
                let speaker = speaker(from: line.start, to: line.end, in: turns) ?? previous
                output.append(TranscriptionSegment(start: line.start, end: line.end, text: line.text, language: line.language, speaker: ordinal(speaker)))
                previous = speaker
                continue
            }
            var speakers = line.words.map { speaker(from: $0.start, to: $0.end, in: turns) }
            // A word nothing matched belongs with its neighbours: the previous one, else the next one found.
            for index in speakers.indices where speakers[index] == nil {
                speakers[index] = index > 0 ? speakers[index - 1] : speakers.compactMap { $0 }.first ?? previous
            }
            var runs: [(speaker: Int?, words: ArraySlice<Word>)] = []
            var start = 0
            for index in 1...speakers.count where index == speakers.count || speakers[index] != speakers[start] {
                runs.append((speakers[start], line.words[start..<index]))
                start = index
            }
            if runs.count == 1 {
                output.append(TranscriptionSegment(start: line.start, end: line.end, text: line.text, language: line.language, speaker: ordinal(runs[0].speaker)))
            } else {
                for (index, run) in runs.enumerated() {
                    let text = run.words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    output.append(TranscriptionSegment(start: index == 0 ? line.start : run.words.first!.start,
                                                       end: index == runs.count - 1 ? line.end : run.words.last!.end,
                                                       text: text, language: line.language, speaker: ordinal(run.speaker)))
                }
            }
            previous = speakers.last.flatMap { $0 } ?? previous
        }
        return output
    }

    /// The speaker with the most overlap, else the nearest within `reach`.
    static func speaker(from start: Double, to end: Double, in turns: [SpeakerTurn]) -> Int? {
        var overlap: [Int: Double] = [:]
        for turn in turns where turn.end > start && turn.start < end {
            overlap[turn.speaker, default: 0] += min(end, turn.end) - max(start, turn.start)
        }
        if let best = overlap.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }), best.value > 0 { return best.key }
        let nearest = turns.map { (speaker: $0.speaker, gap: max($0.start - end, start - $0.end, 0)) }.min { $0.gap < $1.gap }
        return nearest.flatMap { $0.gap <= reach ? $0.speaker : nil }
    }
}
