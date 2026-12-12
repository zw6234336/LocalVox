import Speech
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "SpeechRecognizer")

@MainActor
final class SpeechRecognizer {
    var onPartialText: ((String) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let requestLock = NSLock()
    nonisolated(unsafe) private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var lastPartialText = ""
    private var continuation: CheckedContinuation<String, Error>?
    private var generation: UInt64 = 0  // Tracks current session, ignores stale callbacks

    private var warmedRecognizer: SFSpeechRecognizer?

    /// Pre-instantiate a recognizer for the given locale so the first recording
    /// starts without paying the framework-load cost.
    func prewarm(localeIdentifier: String) {
        guard warmedRecognizer == nil else { return }
        let locale = Locale(identifier: localeIdentifier)
        warmedRecognizer = SFSpeechRecognizer(locale: locale)
        logger.info("SpeechRecognizer prewarmed for locale: \(localeIdentifier)")
    }

    func start(
        localeIdentifier: String,
        contextualStrings: [String] = [],
        requireOnDevice: Bool = true
    ) throws {
        // Cancel old task first
        task?.cancel()
        continuation?.resume(returning: "")
        continuation = nil
        cleanup()

        generation &+= 1
        let currentGen = generation
        lastPartialText = ""
        onPartialText = nil

        let locale = Locale(identifier: localeIdentifier)

        // Use prewarmed recognizer if it matches the requested locale
        var available = false
        if let warmed = warmedRecognizer, warmed.locale.identifier == localeIdentifier {
            recognizer = warmed
            warmedRecognizer = nil
            available = recognizer?.isAvailable ?? false
            logger.info("Using prewarmed SFSpeechRecognizer for locale: \(localeIdentifier)")
        }

        // Framework availability can change asynchronously. Avoid blocking the hotkey
        // path with Thread.sleep retries; cloud mode can continue without Apple Speech.
        if !available {
            recognizer = SFSpeechRecognizer(locale: locale)
            available = recognizer?.isAvailable ?? false
        }

        guard let recognizer = recognizer, available else {
            logger.error("Speech recognizer unavailable (locale: \(localeIdentifier))")
            throw SpeechError.recognizerUnavailable
        }

        if requireOnDevice && !recognizer.supportsOnDeviceRecognition {
            logger.warning("On-device speech recognition unavailable (locale: \(localeIdentifier))")
            throw SpeechError.onDeviceRecognitionUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        if requireOnDevice {
            request.requiresOnDeviceRecognition = true
            logger.info("[SPEECH_ON_DEVICE_ENFORCED] locale=\(localeIdentifier, privacy: .public)")
        }
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = contextualStrings
        if #available(macOS 13, *) {
            request.addsPunctuation = true
        }
        self.request = request
        setActiveRequest(request)

        if !contextualStrings.isEmpty {
            logger.info("[SPEECH_CONTEXT_APPLIED] phraseCount=\(contextualStrings.count, privacy: .public)")
        }

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGen else { return }

                if let result {
                    let text = result.bestTranscription.formattedString
                    self.lastPartialText = text
                    self.onPartialText?(text)

                    if result.isFinal {
                        self.continuation?.resume(returning: text)
                        self.continuation = nil
                        self.cleanup()
                    }
                }

                if let error {
                    let nsError = error as NSError
                    logger.error("[SPEECH_RECOGNITION_FAILED] domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)")
                    if !self.lastPartialText.isEmpty {
                        self.continuation?.resume(returning: self.lastPartialText)
                    } else {
                        self.continuation?.resume(throwing: error)
                    }
                    self.continuation = nil
                    self.cleanup()
                }
            }
        }
    }

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        requestLock.lock()
        let current = activeRequest
        requestLock.unlock()
        current?.append(buffer)
    }

    func finish() async throws -> String {
        request?.endAudio()

        return try await withCheckedThrowingContinuation { continuation in
            if task == nil || task?.state == .completed {
                continuation.resume(returning: lastPartialText)
                cleanup()
                return
            }
            self.continuation = continuation

            let currentGen = generation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self,
                      self.generation == currentGen,
                      let cont = self.continuation else { return }
                cont.resume(returning: self.lastPartialText)
                self.continuation = nil
                self.cleanup()
            }
        }
    }

    func cancel() {
        task?.cancel()
        generation &+= 1  // Invalidate any pending callbacks
        continuation?.resume(returning: "")
        continuation = nil
        lastPartialText = ""
        cleanup()
    }

    private func cleanup() {
        setActiveRequest(nil)
        request = nil
        task = nil
    }

    private func setActiveRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        requestLock.lock()
        activeRequest = newRequest
        requestLock.unlock()
    }

    enum SpeechError: LocalizedError {
        case recognizerUnavailable
        case onDeviceRecognitionUnavailable

        var errorDescription: String? {
            switch self {
            case .recognizerUnavailable:
                return L10n.tr("speech.error.unavailable")
            case .onDeviceRecognitionUnavailable:
                return L10n.tr("speech.error.offline_model_missing")
            }
        }
    }
}

enum SpeechPrivacyPolicy {
    static func shouldStartAppleSpeech(
        isExternalPrimaryMode: Bool,
        hasExternalASRConfig: Bool,
        disableAppleSpeechPreview: Bool
    ) -> Bool {
        !(disableAppleSpeechPreview && isExternalPrimaryMode && hasExternalASRConfig)
    }
}
