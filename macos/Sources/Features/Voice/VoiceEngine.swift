#if os(macOS)
import AVFoundation
import FluidAudio
import Foundation

/// Speech to text on this Mac: NVIDIA's Parakeet (English, v2) through
/// FluidAudio, with a word list that fixes names it mishears. The models
/// download once (to Application Support/FluidAudio) on the first
/// dictation and stay loaded after it.
actor VoiceEngine {
    static let shared = VoiceEngine()
    /// Names Parakeet hears as other words without help.
    static let words = ["Lostty", "Claude", "Codex", "Gemini", "backtick", "worktree", "tmux", "Ghostty", "GitHub"]
    /// Under half a second of sound has no words yet.
    static let shortest = 8000

    private struct Loaded {
        let models: AsrModels
        let manager: AsrManager
        let words: VocabularyBoostingSession?
    }

    private var loading: Task<Loaded, Error>?

    /// Loads the models, downloading them the first time.
    func prepare() async throws {
        _ = try await loaded()
    }

    /// The words in `samples` (16 kHz mono).
    func text(of samples: [Float]) async throws -> String {
        guard samples.count >= Self.shortest else { return "" }
        let loaded = try await loaded()
        // FluidAudio's manager lets go of its models after each pass.
        try await loaded.manager.loadModels(loaded.models)
        var state = TdtDecoderState.make(decoderLayers: await loaded.manager.decoderLayerCount)
        let result = try await loaded.manager.transcribe(samples, decoderState: &state)
        guard let words = loaded.words, let timings = result.tokenTimings else { return result.text }
        return await words.rescore(text: result.text, tokenTimings: timings, audioSamples: samples)?.text ?? result.text
    }

    private func loaded() async throws -> Loaded {
        if loading == nil { loading = Task { try await Self.load() } }
        do {
            return try await loading!.value
        } catch {
            loading = nil
            throw error
        }
    }

    private static func load() async throws -> Loaded {
        let models = try await AsrModels.downloadAndLoad(version: .v2)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        // Without the word list dictation still works, with names misheard.
        let list = try? await VocabularyBoostingSession(
            vocabulary: CustomVocabularyContext(terms: words.map { CustomVocabularyTerm(text: $0) }),
            ctcModels: try await CtcModels.downloadAndLoad(),
            // FluidAudio's settings for dictation, where a wrong word costs more than a miss:
            // `.default` favours recall and turned "testing" into "Gemini".
            thresholds: .init(cbw: 0, minSimilarity: 0.7))
        return Loaded(models: models, manager: manager, words: list)
    }
}

/// The mic, as 16 kHz mono samples kept from `start` on, and how loud it
/// was last.
final class VoiceRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var rms: Float = 0

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: format, to: self.format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.take(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    var heard: (samples: [Float], level: Int) {
        lock.withLock { (samples, VoiceLevel.of(rms)) }
    }

    /// The last loudness (RMS), without copying the samples.
    var level: Float {
        lock.withLock { rms }
    }

    private func take(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: data, count: Int(out.frameLength))
        let rms = (chunk.reduce(Float(0)) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot()
        lock.withLock {
            samples.append(contentsOf: chunk)
            self.rms = rms
        }
    }
}
#endif
