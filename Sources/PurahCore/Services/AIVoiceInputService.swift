// Sources/PurahCore/Services/AIVoiceInputService.swift
import Foundation
import Observation
import os
@preconcurrency import AVFoundation
@preconcurrency import Speech

public struct AIVoiceWhisperEndpoint: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String?
    public let model: String

    public init(baseURL: String, apiKey: String?, model: String = "whisper-1") {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }
}

public enum AIVoiceInputError: LocalizedError, Sendable, Equatable {
    case microphoneDenied
    case noAudioInput
    case speechUnavailable
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Microphone permission is required for voice input."
        case .noAudioInput:
            return "No active audio input device is available."
        case .speechUnavailable:
            return "Speech recognition is unavailable and no Whisper fallback is configured."
        case .transcriptionFailed(let detail):
            return "Voice transcription failed: \(detail)"
        }
    }

    @MainActor
    public var localizedMessage: String {
        switch self {
        case .microphoneDenied:
            return "ai.voice.error.microphoneDenied".localized
        case .noAudioInput:
            return "ai.voice.error.noAudioInput".localized
        case .speechUnavailable:
            return "ai.voice.error.speechUnavailable".localized
        case .transcriptionFailed(let detail):
            return String(format: "ai.voice.error.transcriptionFailed".localized, detail)
        }
    }
}

@MainActor
public protocol AIVoiceBackend: AnyObject {
    func startRecording(
        onPartialTranscript: @escaping @MainActor (String) -> Void,
        onAudioLevel: @escaping @MainActor (Float) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws

    func stopRecording(whisperEndpoint: AIVoiceWhisperEndpoint?) async throws -> String

    func cancelRecording() async
}

@Observable
@MainActor
public final class AIVoiceInputService {
    public enum State: Sendable, Equatable {
        case idle
        case recording(startedAt: Date, liveTranscript: String, audioLevel: Float)
        case transcribing
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var priorInputText: String = ""

    private let backend: any AIVoiceBackend
    private var liveUpdateHandler: (@MainActor (String) -> Void)?
    private var recordingSessionId: UUID?

    public init(backend: (any AIVoiceBackend)? = nil) {
        self.backend = backend ?? ProductionAIVoiceBackend()
    }

    public var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    public var isTranscribing: Bool {
        if case .transcribing = state { return true }
        return false
    }

    public func dismissError() {
        if case .failed = state {
            state = .idle
        }
    }

    @discardableResult
    public func startRecording(
        priorInput: String = "",
        onLiveText: (@MainActor (String) -> Void)? = nil
    ) async -> Bool {
        if case .recording = state { return true }
        if case .transcribing = state { return false }

        let sessionId = UUID()
        recordingSessionId = sessionId
        priorInputText = priorInput
        liveUpdateHandler = onLiveText

        let startedAt = Date()
        state = .recording(startedAt: startedAt, liveTranscript: "", audioLevel: 0.0)

        do {
            try await backend.startRecording(
                onPartialTranscript: { [weak self] partial in
                    guard let self, self.recordingSessionId == sessionId else { return }
                    guard case .recording(let start, _, let level) = self.state else { return }
                    self.state = .recording(startedAt: start, liveTranscript: partial, audioLevel: level)
                    self.liveUpdateHandler?(Self.mergeTranscript(prior: self.priorInputText, spoken: partial))
                },
                onAudioLevel: { [weak self] level in
                    guard let self, self.recordingSessionId == sessionId else { return }
                    guard case .recording(let start, let transcript, _) = self.state else { return }
                    let clamped = min(max(level, 0.0), 1.0)
                    self.state = .recording(startedAt: start, liveTranscript: transcript, audioLevel: clamped)
                },
                onError: { [weak self] message in
                    guard let self, self.recordingSessionId == sessionId else { return }
                    self.recordingSessionId = nil
                    self.liveUpdateHandler = nil
                    self.state = .failed(message)
                }
            )
            return true
        } catch let voiceError as AIVoiceInputError {
            recordingSessionId = nil
            liveUpdateHandler = nil
            state = .failed(voiceError.localizedMessage)
            return false
        } catch {
            recordingSessionId = nil
            liveUpdateHandler = nil
            state = .failed(error.localizedDescription)
            return false
        }
    }

    public func stopAndFinalize(whisperEndpoint: AIVoiceWhisperEndpoint? = nil) async -> String? {
        guard case .recording(_, let liveTranscript, _) = state else {
            return nil
        }

        let activeSessionId = recordingSessionId
        recordingSessionId = nil
        state = .transcribing

        do {
            let raw = try await backend.stopRecording(whisperEndpoint: whisperEndpoint)
            let chosen = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? liveTranscript : raw
            let cleaned = Self.cleanSpokenTranscript(chosen)
            let merged = Self.mergeTranscript(prior: priorInputText, spoken: cleaned)
            liveUpdateHandler?(merged)
            liveUpdateHandler = nil
            priorInputText = ""
            state = .idle
            return merged
        } catch let voiceError as AIVoiceInputError {
            if activeSessionId != nil {
                liveUpdateHandler?(priorInputText)
            }
            liveUpdateHandler = nil
            priorInputText = ""
            state = .failed(voiceError.localizedMessage)
            return nil
        } catch {
            if activeSessionId != nil {
                liveUpdateHandler?(priorInputText)
            }
            liveUpdateHandler = nil
            priorInputText = ""
            state = .failed(error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    public func cancel() async -> String {
        let restored = priorInputText
        recordingSessionId = nil
        await backend.cancelRecording()
        liveUpdateHandler?(restored)
        liveUpdateHandler = nil
        priorInputText = ""
        state = .idle
        return restored
    }

    public static func mergeTranscript(prior: String, spoken: String) -> String {
        let trimmedSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSpoken.isEmpty else { return prior }
        let trimmedPrior = prior.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrior.isEmpty else { return trimmedSpoken }
        if prior.hasSuffix(" ") || prior.hasSuffix("\n") || prior.hasSuffix("\t") {
            return prior + trimmedSpoken
        }
        return trimmedPrior + " " + trimmedSpoken
    }

    /// Cleans leading/repeated spoken filler stutters (`嗯…`, `呃…`, `那个那个`, `就是说`, `um`, `uh`)
    /// and normalizes whitespace/punctuation without altering real words or technical terms.
    public static func cleanSpokenTranscript(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return "" }

        // 1. Remove repeated Chinese stutter fillers anywhere (e.g. "那个那个", "嗯嗯", "呃呃")
        let repeatedPatterns = [
            #"(?:那个){2,}[，,、\s]*"#,
            #"(?:就是说){2,}[，,、\s]*"#,
            #"[嗯呃额]{2,}[…\.，,、\s]*"#,
            #"[嗯呃额](?:…|\.\.\.)+[，,、\s]*"#
        ]
        for pattern in repeatedPatterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }

        // 2. Remove standalone English vocal fillers (case-insensitive, strict word boundaries
        //    so technical terms like "enum", "umbrella", "sum", "uhci" are untouched).
        let englishFillerRegex = #"(?:^|(?<=[\s,，。\.!?;；:：]))(?:um+|uh+|erm+|hmm+)(?=$|[\s,，。\.!?;；:：…])"#
        text = text.replacingOccurrences(
            of: englishFillerRegex,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        // 3. Remove leading CJK spoken hesitation chains ("嗯 那个 …", "呃，就是说 …", "那个，…")
        let leadingCJKFillerPatterns = [
            #"^(?:[嗯呃额啊]+)[…\.，,、\s]*"#,
            #"^(?:就是说)[…\.，,、\s]*"#,
            #"^(?:那个)(?=[…\.，,、\s]+)"#
        ]
        var didStripLeading = true
        while didStripLeading {
            didStripLeading = false
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for pattern in leadingCJKFillerPatterns {
                if let range = text.range(of: pattern, options: .regularExpression) {
                    text.removeSubrange(range)
                    didStripLeading = true
                    break
                }
            }
            if let leadingPunctRange = text.range(of: #"^[，,、；;…\.\s]+"#, options: .regularExpression) {
                text.removeSubrange(leadingPunctRange)
                didStripLeading = true
            }
        }

        // 4. Remove mid-sentence pause fillers preceded by pause punctuation ("，呃 " / ", uh ")
        let midCJKFiller = #"(?<=[，,、。\.])\s*(?:[嗯呃额]+|就是说)(?=$|[，,、\s…\.])"#
        text = text.replacingOccurrences(of: midCJKFiller, with: "", options: .regularExpression)

        // 5. Collapse redundant whitespace & stray punctuation sequences
        text = text.replacingOccurrences(of: #"\s*([，,、。！？\?!;；:：])\s*"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"([,;:!?])(?=[A-Za-z0-9])"#, with: "$1 ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[，,、；;…\.\s]+"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Production AVAudioEngine + SFSpeechRecognizer + Whisper Multipart Fallback

private final class AudioRecorderTapContext: @unchecked Sendable {
    private let lock = NSLock()
    private let audioFile: AVAudioFile
    private let converter: AVAudioConverter?
    private let targetFormat: AVAudioFormat
    private let speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private let onLevel: @Sendable (Float) -> Void
    private var lastLevelDispatchTime: TimeInterval = 0

    init(
        audioFile: AVAudioFile,
        converter: AVAudioConverter?,
        targetFormat: AVAudioFormat,
        speechRequest: SFSpeechAudioBufferRecognitionRequest?,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.audioFile = audioFile
        self.converter = converter
        self.targetFormat = targetFormat
        self.speechRequest = speechRequest
        self.onLevel = onLevel
    }

    func process(buffer: AVAudioPCMBuffer) {
        speechRequest?.append(buffer)

        lock.lock()
        defer { lock.unlock() }

        if let converter {
            let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
            let capacity = AVAudioFrameCount(max(ceil(Double(buffer.frameLength) * ratio), 64))
            if let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) {
                var error: NSError?
                let didSupplyInput = OSAllocatedUnfairLock(initialState: false)
                converter.convert(to: converted, error: &error) { _, outStatus in
                    let shouldSupply = didSupplyInput.withLock { alreadySupplied -> Bool in
                        if alreadySupplied {
                            return false
                        }
                        alreadySupplied = true
                        return true
                    }
                    guard shouldSupply else {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return buffer
                }
                if error == nil && converted.frameLength > 0 {
                    try? audioFile.write(from: converted)
                }
            }
        } else {
            try? audioFile.write(from: buffer)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLevelDispatchTime >= 0.06 {
            lastLevelDispatchTime = now
            let rms = Self.computeRMS(buffer: buffer)
            let scaled = min(max(rms * 4.5, 0.0), 1.0)
            onLevel(scaled)
        }
    }

    private static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else {
            return 0
        }
        let samples = channelData[0]
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count {
            let s = samples[i]
            sum += s * s
        }
        return sqrt(sum / Float(count))
    }
}

@MainActor
private final class ProductionAIVoiceBackend: AIVoiceBackend {
    private var audioEngine: AVAudioEngine?
    private var tapContext: AudioRecorderTapContext?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var tempAudioURL: URL?
    private var latestTranscript: String = ""
    private var didFinishSpeech: Bool = false
    private var speechUsed: Bool = false
    private var speechCompletionWaiter: CheckedContinuation<Void, Never>?

    deinit {
        if let url = tempAudioURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func startRecording(
        onPartialTranscript: @escaping @MainActor (String) -> Void,
        onAudioLevel: @escaping @MainActor (Float) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws {
        await cancelRecording()

        let micGranted = await PermissionManager.shared.requestMicrophoneAccess()
        guard micGranted else {
            throw AIVoiceInputError.microphoneDenied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0 && inputFormat.sampleRate > 0 else {
            throw AIVoiceInputError.noAudioInput
        }

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-voice-\(UUID().uuidString.lowercased()).m4a")
        tempAudioURL = fileURL

        guard let pcm16kFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            cleanupTempFile()
            throw AIVoiceInputError.noAudioInput
        }

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(
                forWriting: fileURL,
                settings: aacSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            cleanupTempFile()
            throw AIVoiceInputError.transcriptionFailed(error.localizedDescription)
        }

        let converter = AVAudioConverter(from: inputFormat, to: pcm16kFormat)

        latestTranscript = ""
        didFinishSpeech = false
        speechUsed = false

        let speechAuth = await requestSpeechAuthorizationIfNeeded()
        var activeSpeechRequest: SFSpeechAudioBufferRecognitionRequest?
        if speechAuth == .authorized,
           let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
           recognizer.isAvailable {
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if #available(macOS 13.0, *) {
                req.addsPunctuation = true
            }
            activeSpeechRequest = req
            speechRequest = req
            speechUsed = true

            recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let errDesc = error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let text {
                        self.latestTranscript = text
                        onPartialTranscript(text)
                    }
                    if isFinal || errDesc != nil {
                        self.didFinishSpeech = true
                        self.speechCompletionWaiter?.resume()
                        self.speechCompletionWaiter = nil
                    }
                }
            }
        }

        let context = AudioRecorderTapContext(
            audioFile: audioFile,
            converter: converter,
            targetFormat: pcm16kFormat,
            speechRequest: activeSpeechRequest,
            onLevel: { level in
                Task { @MainActor in
                    onAudioLevel(level)
                }
            }
        )
        tapContext = context

        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat) { buffer, _ in
            context.process(buffer: buffer)
        }

        do {
            engine.prepare()
            try engine.start()
            audioEngine = engine
        } catch {
            inputNode.removeTap(onBus: 0)
            tapContext = nil
            recognitionTask?.cancel()
            recognitionTask = nil
            speechRequest = nil
            cleanupTempFile()
            onError(error.localizedDescription)
            throw AIVoiceInputError.transcriptionFailed(error.localizedDescription)
        }
    }

    func stopRecording(whisperEndpoint: AIVoiceWhisperEndpoint?) async throws -> String {
        defer { cleanupTempFile() }

        let recordedFileURL = tempAudioURL
        stopEngineAndTap()
        speechRequest?.endAudio()

        if speechUsed && !didFinishSpeech {
            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self else { return }
                self.speechCompletionWaiter?.resume()
                self.speechCompletionWaiter = nil
            }
            if !didFinishSpeech {
                await withCheckedContinuation { continuation in
                    self.speechCompletionWaiter = continuation
                }
            }
            timeoutTask.cancel()
        }

        recognitionTask?.cancel()
        recognitionTask = nil
        speechRequest = nil

        let trimmedSpeech = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSpeech.isEmpty {
            return trimmedSpeech
        }

        if let whisperEndpoint,
           let fileURL = recordedFileURL,
           FileManager.default.fileExists(atPath: fileURL.path),
           Self.canUseWhisperEndpoint(whisperEndpoint) {
            return try await uploadAudioToWhisper(fileURL: fileURL, endpoint: whisperEndpoint)
        }

        if !speechUsed {
            throw AIVoiceInputError.speechUnavailable
        }
        return ""
    }

    func cancelRecording() async {
        stopEngineAndTap()
        speechCompletionWaiter?.resume()
        speechCompletionWaiter = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRequest?.endAudio()
        speechRequest = nil
        latestTranscript = ""
        didFinishSpeech = false
        speechUsed = false
        cleanupTempFile()
    }

    private func stopEngineAndTap() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        tapContext = nil
    }

    private func cleanupTempFile() {
        if let url = tempAudioURL {
            try? FileManager.default.removeItem(at: url)
            tempAudioURL = nil
        }
    }

    private func requestSpeechAuthorizationIfNeeded() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private static func canUseWhisperEndpoint(_ endpoint: AIVoiceWhisperEndpoint) -> Bool {
        let trimmedBase = endpoint.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else { return false }
        let hasKey = !(endpoint.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasKey || AIProviderCapabilities.isLoopbackURL(trimmedBase)
    }

    private func uploadAudioToWhisper(
        fileURL: URL,
        endpoint: AIVoiceWhisperEndpoint
    ) async throws -> String {
        guard let url = Self.whisperTranscriptionsURL(from: endpoint.baseURL) else {
            throw AIVoiceInputError.transcriptionFailed("Invalid OpenAI base URL")
        }
        let audioData = try Data(contentsOf: fileURL)
        guard !audioData.isEmpty else { return "" }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendString(_ str: String) {
            if let data = str.data(using: .utf8) {
                body.append(data)
            }
        }

        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        appendString("\(endpoint.model)\r\n")

        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"\r\n")
        appendString("Content-Type: audio/m4a\r\n\r\n")
        body.append(audioData)
        appendString("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let key = endpoint.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIVoiceInputError.transcriptionFailed("Invalid HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw AIVoiceInputError.transcriptionFailed(msg)
        }

        struct WhisperResponse: Decodable {
            let text: String?
        }
        let decoded = try JSONDecoder().decode(WhisperResponse.self, from: data)
        return decoded.text ?? ""
    }

    private static func whisperTranscriptionsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/audio/transcriptions") {
            return URL(string: trimmed)
        }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        }
        if trimmed.hasSuffix("/v1") {
            return URL(string: "\(trimmed)/audio/transcriptions")
        }
        return URL(string: "\(trimmed)/v1/audio/transcriptions")
    }
}
