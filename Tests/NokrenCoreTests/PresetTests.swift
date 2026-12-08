import Foundation
@testable import NokrenCore
import Testing

struct PresetTests {
    private var audio: MediaConversionOptions {
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        return options
    }

    private var video: MediaConversionOptions {
        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        return options
    }

    @Test func chainsOnlyWhereEachStepTakesTheOutputBefore() {
        #expect(OperationPreset(name: "a", steps: [.convertMedia(audio), .transcribe(TranscriptionOptions())]).isValid)
        #expect(OperationPreset(name: "b", steps: [.convertMedia(video), .convertMedia(audio)]).isValid)
        #expect(OperationPreset(name: "c", steps: [.convertImage(ImageConversionOptions()), .convertImage(ImageConversionOptions())]).isValid)
        // Text has nothing a later step takes, and audio never becomes video.
        #expect(!OperationPreset(name: "d", steps: [.transcribe(TranscriptionOptions()), .convertMedia(audio)]).isValid)
        #expect(!OperationPreset(name: "e", steps: [.convertMedia(audio), .convertMedia(video)]).isValid)
        #expect(!OperationPreset(name: "f", steps: []).isValid)
    }

    @Test func acceptsByFirstStep() {
        let chain = OperationPreset(name: "a", steps: [.convertMedia(audio), .transcribe(TranscriptionOptions())])
        #expect(chain.accepts(.video) && chain.accepts(.audio) && chain.acceptsLinks)
        #expect(!chain.accepts(.image) && !chain.accepts(.document))
        let videoOnly = OperationPreset(name: "b", steps: [.convertMedia(video)])
        #expect(videoOnly.accepts(.video) && !videoOnly.accepts(.audio))
        let markdown = OperationPreset(name: "c", steps: [.convertDocument(DocumentOptions(preset: .agent))])
        #expect(markdown.accepts(.document) && !markdown.acceptsLinks)
    }

    @Test func followersMatchTheLastStep() {
        let candidates: [OperationPreset.Step] = [.convertImage(ImageConversionOptions()), .convertMedia(audio), .convertMedia(video),
                                                  .transcribe(TranscriptionOptions()), .convertDocument(DocumentOptions())]
        #expect(OperationPreset.followers(of: [], among: candidates).count == 5)
        #expect(OperationPreset.followers(of: [.convertMedia(audio)], among: candidates) == [.convertMedia(audio), .transcribe(TranscriptionOptions())])
        #expect(OperationPreset.followers(of: [.transcribe(TranscriptionOptions())], among: candidates).isEmpty)
    }

    @Test func savedPresetsRoundTripAndABrokenOneIsDropped() throws {
        var settings = NokrenSettings()
        settings.presets = [OperationPreset(name: "Kirby 138", steps: [.convertImage(ImageConversionOptions(format: .png))])]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(NokrenSettings.self, from: data).presets == settings.presets)

        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let good = try #require((json["presets"] as? [Any])?.first)
        json["presets"] = [["id": UUID().uuidString, "name": "Broken", "steps": [["resize": [:]]]], good, 42]
        json["browserExtension"] = false
        let decoded = try JSONDecoder().decode(NokrenSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.presets.map(\.name) == ["Kirby 138"])
        #expect(decoded.browserExtension == false)
    }

    @Test func settingsWithoutPresetsGetTheDefaults() throws {
        let decoded = try JSONDecoder().decode(NokrenSettings.self, from: Data("{}".utf8))
        #expect(decoded.presets.count == OperationPreset.defaults.count)
        #expect(decoded.presets.allSatisfy { $0.isValid })
    }
}
