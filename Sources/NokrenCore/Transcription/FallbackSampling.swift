import CoreML
import Foundation
import WhisperKit

/// WhisperKit's `TextDecoder` with temperature fallbacks sampled by `TopKSampler`. Everything else, temperature 0
/// included, goes to WhisperKit unchanged. `WhisperKitConfig(textDecoder:)` is the only way in: `decodeText` isn't
/// `open`, and `TranscribeTask` creates its `GreedyTokenSampler` itself.
final class FallbackSamplingDecoder: TextDecoding, WhisperMLModel {
    private let base = TextDecoder()

    var model: MLModel? {
        get { base.model }
        set { base.model = newValue }
    }

    func loadModel(at modelPath: URL, computeUnits: MLComputeUnits, prewarmMode: Bool) async throws {
        try await base.loadModel(at: modelPath, computeUnits: computeUnits, prewarmMode: prewarmMode)
    }

    func unloadModel() { base.unloadModel() }

    var tokenizer: WhisperTokenizer? {
        get { base.tokenizer }
        set { base.tokenizer = newValue }
    }

    var isModelMultilingual: Bool {
        get { base.isModelMultilingual }
        set { base.isModelMultilingual = newValue }
    }

    var logitsFilters: [any LogitsFiltering]? {
        get { base.logitsFilters }
        set { base.logitsFilters = newValue }
    }

    var supportsWordTimestamps: Bool { base.supportsWordTimestamps }
    var logitsSize: Int? { base.logitsSize }
    var kvCacheEmbedDim: Int? { base.kvCacheEmbedDim }
    var kvCacheMaxSequenceLength: Int? { base.kvCacheMaxSequenceLength }
    var windowSize: Int? { base.windowSize }
    var embedSize: Int? { base.embedSize }

    func predictLogits(_ inputs: any TextDecoderInputType) async throws -> TextDecoderOutputType? {
        try await base.predictLogits(inputs)
    }

    func prepareDecoderInputs(withPrompt initialPrompt: [Int]) throws -> any DecodingInputsType {
        try base.prepareDecoderInputs(withPrompt: initialPrompt)
    }

    func prefillDecoderInputs(_ decoderInputs: any DecodingInputsType, withOptions options: DecodingOptions?) async throws -> any DecodingInputsType {
        try await base.prefillDecoderInputs(decoderInputs, withOptions: options)
    }

    /// A sample's fallback check uses `sampledLogProb`, OpenAI Whisper's average. WhisperKit's also counts the forced
    /// prompt tokens at 0, so "[Музыка]" or one word ending 25 s of speech averaged −0.75 and was accepted. The last
    /// temperature is kept even when it fails, so it takes the most likely of `bestOf` samples (OpenAI Whisper's CLI
    /// and faster-whisper use `best_of=5` on every temperature); a single one was sometimes an empty window.
    func decodeText(from encoderOutput: any AudioEncoderOutputType, using decoderInputs: any DecodingInputsType, sampler tokenSampler: TokenSampling,
                    options decoderOptions: DecodingOptions, callback: TranscriptionCallback?) async throws -> DecodingResult {
        let (sampler, options) = Self.replacing(tokenSampler, options: decoderOptions)
        guard var topK = sampler as? TopKSampler else {
            return try await base.decodeText(from: encoderOutput, using: decoderInputs, sampler: sampler, options: options, callback: callback)
        }
        // OpenAI Whisper always suppresses the task and start tokens; WhisperKit's `SuppressTokensFilter` drops every
        // special id. A sample at 1.0 went `К<|transcribe|><|12.76|><|zh|><|transcribe|><|13.56|><|28.34|>`, passed the
        // checks, and the seek jumped past the rest of the chunk. Not in `detectLanguage`, which samples a language token.
        if let special = tokenizer?.specialTokens { topK.suppressed = special.specialTokenBegin..<special.timeTokenBegin }
        let forced = decoderInputs.initialPrompt.count - (decoderInputs.initialPrompt.firstIndex(of: tokenizer?.specialTokens.startOfTranscriptToken ?? -1) ?? 0)
        let last = decoderOptions.temperature + Float(decoderOptions.temperatureFallbackCount) * decoderOptions.temperatureIncrementOnFallback
        let draws = topK.temperature >= last - 0.01 ? Self.bestOf : 1
        var best: (result: DecodingResult, alignment: MLMultiArray?)?
        for draw in 0..<draws {
            if draw > 0 { decoderInputs.reset(maxTokenContext: Constants.maxTokenContext) }
            var result = try await base.decodeText(from: encoderOutput, using: decoderInputs, sampler: topK, options: options, callback: callback)
            result.avgLogProb = Self.sampledLogProb(result.tokenLogProbs, forced: forced)
            // Nokren turns the first-token check off (`firstTokenLogProbThreshold = nil`).
            result.fallback = DecodingFallback(options: options, isFirstTokenLogProbTooLow: false, noSpeechProb: result.noSpeechProb,
                                               compressionRatio: result.compressionRatio, avgLogProb: result.avgLogProb)
            if result.fallback?.needsFallback != true { return result }
            if best == nil || result.avgLogProb > best!.result.avgLogProb {
                // A later sample overwrites the decoder's alignment weights; word timestamps need this one's.
                best = (result, draws > 1 ? try result.cache?.alignmentWeights.map(Self.copy) : result.cache?.alignmentWeights)
            }
            try Task.checkCancellation()
        }
        var result = best!.result
        result.cache = DecodingCache(alignmentWeights: best!.alignment)
        return result
    }

    static let bestOf = 5

    /// Average log probability of the sampled tokens, as OpenAI Whisper's `avg_logprob`. The forced prompt tokens
    /// count 0 in WhisperKit's, and so does the final `<|endoftext|>`, whose log probability it doesn't record: an
    /// immediate end of text scored 0, above any transcript. Nothing sampled scores −∞.
    static func sampledLogProb(_ tokenLogProbs: [[Int: Float]], forced: Int) -> Float {
        let sampled = tokenLogProbs.dropFirst(forced).dropLast().flatMap(\.values)
        return sampled.isEmpty ? -.infinity : sampled.reduce(0, +) / Float(sampled.count)
    }

    /// Same strides, so the padded buffer copies byte for byte.
    private static func copy(_ array: MLMultiArray) throws -> MLMultiArray {
        let copy = try MLMultiArray(shape: array.shape.map(\.intValue), dataType: array.dataType, strides: array.strides.map(\.intValue))
        try array.withUnsafeBytes { source in
            try copy.withUnsafeMutableBytes { target, _ in
                guard target.count == source.count else { throw CocoaError(.coderInvalidValue) }
                target.copyMemory(from: source)
            }
        }
        return copy
    }

    func detectLanguage(from encoderOutput: any AudioEncoderOutputType, using decoderInputs: any DecodingInputsType, sampler tokenSampler: TokenSampling,
                        options: DecodingOptions, temperature: FloatType) async throws -> DecodingResult {
        let (sampler, options) = Self.replacing(tokenSampler, options: options)
        return try await base.detectLanguage(from: encoderOutput, using: decoderInputs, sampler: sampler, options: options, temperature: temperature)
    }

    static func updateKVCache(keyTensor: MLMultiArray, keySlice: MLMultiArray, valueTensor: MLMultiArray, valueSlice: MLMultiArray, insertAtIndex index: Int) {
        TextDecoder.updateKVCache(keyTensor: keyTensor, keySlice: keySlice, valueTensor: valueTensor, valueSlice: valueSlice, insertAtIndex: index)
    }

    /// The result's `temperature` comes from a `GreedyTokenSampler` or else from the options, so the options carry it.
    private static func replacing(_ sampler: TokenSampling, options: DecodingOptions) -> (TokenSampling, DecodingOptions) {
        guard let greedy = sampler as? GreedyTokenSampler, greedy.temperature > 0 else { return (sampler, options) }
        var options = options
        options.temperature = Float(greedy.temperature)
        return (TopKSampler(temperature: Float(greedy.temperature), eotToken: greedy.eotToken, topK: options.topK), options)
    }
}

/// Top-k sampling at a temperature above 0, as WhisperKit's `GreedyTokenSampler` means to do it. Its MLTensor path
/// (macOS 15+) finds the sampled index with `argsort` over cumulative sums; when the top token holds nearly all the
/// probability those sums round to the same Float32 value and `argsort` returns another top-k token: at temperature
/// 0.2 it picked tokens with a log probability of −20 to −37, and a fallback decode of 25 s of speech came back as
/// one word. The log probability reported is the chosen token's, from the scaled distribution, as WhisperKit's.
struct TopKSampler: TokenSampling {
    let temperature: Float
    let eotToken: Int
    let topK: Int
    /// Special tokens that can't be sampled, except `eotToken`. Timestamps are above the range and stay.
    var suppressed: Range<Int> = 0..<0

    func update(tokens: [Int], logits: MLMultiArray, logProbs: [Float]) async -> SamplingResult {
        let (token, logProb) = sample(Self.floats(logits), random: Float.random(in: 0..<1))
        return SamplingResult(tokens: tokens + [token], logProbs: logProbs + [logProb], completed: token == eotToken)
    }

    func finalize(tokens: [Int], logProbs: [Float]) -> SamplingResult {
        guard tokens.last != eotToken else { return SamplingResult(tokens: tokens, logProbs: logProbs, completed: true) }
        return SamplingResult(tokens: tokens + [eotToken], logProbs: logProbs + [0], completed: true)
    }

    /// `random` in 0..<1 picks within the top k, weighted by probability.
    func sample(_ logits: [Float], random: Float) -> (token: Int, logProb: Float) {
        var scaled = logits.map { $0 / temperature }
        for index in suppressed.clamped(to: scaled.indices) where index != eotToken { scaled[index] = -.infinity }
        let peak = scaled.max() ?? 0
        // Masked tokens are -inf; exp(-inf - peak) is 0.
        let weights = scaled.map { exp($0 - peak) }
        let total = weights.reduce(0, +)
        var top: [Int] = []
        for index in weights.indices where weights[index] > 0 {
            guard top.count < max(1, topK) || weights[index] > weights[top[top.count - 1]] else { continue }
            if top.count == max(1, topK) { top.removeLast() }
            top.insert(index, at: top.firstIndex { weights[$0] < weights[index] } ?? top.count)
        }
        // Nothing left after the filters and the mask: end the sample, scored so that it fails the checks.
        guard let first = top.first else { return (eotToken, -.infinity) }
        let target = top.reduce(Float(0)) { $0 + weights[$1] } * random
        var running: Float = 0
        var chosen = first
        for index in top {
            chosen = index
            running += weights[index]
            if target < running { break }
        }
        return (chosen, log(weights[chosen] / total))
    }

    /// Through `MLShapedArray`, which follows the strides: the decoder's logits buffer is longer than the vocabulary
    /// and the tail is not logits.
    private static func floats(_ array: MLMultiArray) -> [Float] {
        MLShapedArray<Float>(converting: array).scalars
    }
}
