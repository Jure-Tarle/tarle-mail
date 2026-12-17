@preconcurrency import AVFAudio
import Foundation
import Observation
import Synchronization
import TMServerAPI

/// Records speech and turns it into text (`POST /api/v1/agent/transcribe`). Audio stays in memory and is dropped after
/// the upload; nothing is written to disk. Recording stops by itself after ``WAVEncoder/maxDuration``.
@Observable
@MainActor
public final class DictationModel {
    public enum State: Equatable, Sendable {
        case idle
        case recording
        case transcribing
        /// The user refused microphone access; it is turned on again in the system settings.
        case microphoneDenied
        case failed(String)
    }

    public private(set) var state: State = .idle

    @ObservationIgnored private let transcribe: @Sendable (Data) async throws -> String
    @ObservationIgnored private var recorder: SpeechRecorder?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var onText: ((String) -> Void)?

    public init(api: AgentAPI, language: String = DictationModel.interfaceLanguage) {
        transcribe = { try await api.transcribe(audio: $0, language: language) }
    }

    init(transcribe: @escaping @Sendable (Data) async throws -> String) {
        self.transcribe = transcribe
    }

    /// `de` or `en`, after the app's language.
    public nonisolated static var interfaceLanguage: String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true ? "de" : "en"
    }

    /// Starts recording; `onText` gets the transcript once ``stop()`` finished.
    public func start(onText: @escaping (String) -> Void) async {
        guard state != .recording, state != .transcribing else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            state = .microphoneDenied
            return
        }
        do {
            let recorder = try SpeechRecorder()
            try recorder.start()
            self.recorder = recorder
            self.onText = onText
            state = .recording
            limitTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(WAVEncoder.maxDuration))
                guard !Task.isCancelled else { return }
                await self?.stop()
            }
        } catch {
            state = .failed(String(localized: "The microphone could not be started."))
        }
    }

    /// Stops recording and transcribes what was said.
    public func stop() async {
        guard state == .recording, let recorder else { return }
        limitTask?.cancel()
        let samples = recorder.stop()
        self.recorder = nil
        await finish(samples: samples)
    }

    /// Drops the recording without uploading it.
    public func cancel() {
        limitTask?.cancel()
        _ = recorder?.stop()
        recorder = nil
        onText = nil
        state = .idle
    }

    func finishForTesting(samples: [Float], onText: @escaping (String) -> Void) async {
        self.onText = onText
        await finish(samples: samples)
    }

    func finish(samples: [Float]) async {
        // Less than half a second is a slip of the finger.
        guard samples.count >= WAVEncoder.sampleRate / 2 else {
            state = .idle
            onText = nil
            return
        }
        state = .transcribing
        do {
            let text = try await transcribe(WAVEncoder.encode(samples: samples)).trimmingCharacters(in: .whitespacesAndNewlines)
            state = .idle
            if !text.isEmpty { onText?(text) }
        } catch {
            state = .failed(AgentChatModel.message(for: error))
        }
        onText = nil
    }
}

/// Microphone input converted to 16 kHz mono floats, collected in memory.
final class SpeechRecorder: Sendable {
    private let engine = AVAudioEngine()
    private let samples = SampleBuffer()

    init() throws {}

    func start() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(WAVEncoder.sampleRate), channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: inputFormat, to: target)
        else { throw CocoaError(.featureUnsupported) }
        let limit = WAVEncoder.sampleRate * Int(WAVEncoder.maxDuration)
        let samples = samples
        // The throwing tap has no Swift refinement in the SDK yet; its imported form is called directly.
        try input.__installTap(onBus: 0, bufferSize: 4096, format: inputFormat, error: ()) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / inputFormat.sampleRate) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var supplied = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let channel = output.floatChannelData?[0] else { return }
            let chunk = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
            samples.storage.withLock { all in
                guard all.count < limit else { return }
                all.append(contentsOf: chunk.prefix(limit - all.count))
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        return samples.storage.withLock { all in
            defer { all = [] }
            return all
        }
    }
}

/// The recorded samples, shared between the audio thread and ``SpeechRecorder/stop()``.
final class SampleBuffer: Sendable {
    let storage = Mutex<[Float]>([])
}
