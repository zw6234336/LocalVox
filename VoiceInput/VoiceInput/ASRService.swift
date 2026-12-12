import Foundation
import AVFoundation
import Darwin
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "ASR")

// MARK: - API Endpoint Policy

enum APIEndpointPolicy {

    static func validatedURL(_ rawValue: String) throws -> URL {
        guard let url = URL(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              isAllowed(url) else {
            throw APIEndpointError.invalidOrInsecureURL
        }
        return url
    }

    static func validatedComponents(_ rawValue: String) throws -> URLComponents {
        guard let components = URLComponents(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              let url = components.url,
              isAllowed(url) else {
            throw APIEndpointError.invalidOrInsecureURL
        }
        return components
    }

    static func isAllowed(_ rawValue: String) -> Bool {
        guard let url = URL(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return isAllowed(url)
    }

    private static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }

        if scheme == "https" {
            return true
        }

        if scheme == "http" {
            return isLocalOrPrivateHost(host)
        }

        return false
    }

    static func shouldBypassProxy(for url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return isLocalOrPrivateHost(host)
    }

    private static func isLocalOrPrivateHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" || host == "0.0.0.0" || host == "host.docker.internal" {
            return true
        }

        if host.hasSuffix(".local") || (!host.contains(".") && !host.contains(":")) {
            return true
        }

        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return withUnsafeBytes(of: ipv6) { bytes in
                (bytes[0] & 0xfe) == 0xfc ||
                (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80)
            }
        }
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = components.compactMap { Int($0) }
        guard components.count == 4, parts.count == 4 else { return false }
        guard parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }

        let first = parts[0]
        let second = parts[1]
        return first == 10 ||
               first == 127 ||
               // Tailscale assigns devices from the CGNAT range 100.64.0.0/10.
               // These addresses are only reachable through the user's private tailnet.
               (first == 100 && (64...127).contains(second)) ||
               (first == 172 && (16...31).contains(second)) ||
               (first == 192 && second == 168) ||
               (first == 169 && second == 254)
    }
}

enum APIEndpointError: LocalizedError {
    case invalidOrInsecureURL

    var errorDescription: String? {
        switch self {
        case .invalidOrInsecureURL:
            return L10n.tr("asr.error.insecure_endpoint")
        }
    }
}

// MARK: - ASR Provider

enum ASRProvider: String, Codable, CaseIterable, Sendable {
    static let defaultProvider: ASRProvider = .cohereTranscribe
    static let senseVoiceDGXSparkURL = "http://100.64.0.1:8000/v1/audio/transcriptions"
    static let cohereTranscribeLocalURL = "http://127.0.0.1:8000/v1/audio/transcriptions"
    static let cohereTranscribeDefaultModel = "CohereLabs/cohere-transcribe-2.0"

    case openai          // OpenAI Whisper
    case gemini          // Google Gemini
    case alibaba         // 阿里云 DashScope
    case bytedance       // 字节跳动 豆包
    case glm             // 智谱 GLM
    case groq            // Groq
    case senseVoice      // FunASR SenseVoice self-hosted service
    case cohereTranscribe // Local Cohere Transcribe 2.0 (MLX)
    case custom          // 自定义

    var displayName: String {
        switch self {
        case .openai:           return "OpenAI Whisper"
        case .gemini:           return "Google Gemini"
        case .alibaba:          return L10n.tr("asr.provider.alibaba")
        case .bytedance:        return L10n.tr("asr.provider.bytedance")
        case .glm:              return L10n.tr("asr.provider.glm")
        case .groq:             return "Groq"
        case .senseVoice:       return L10n.tr("asr.provider.sense_voice")
        case .cohereTranscribe: return L10n.tr("asr.provider.cohere_transcribe")
        case .custom:           return L10n.tr("asr.provider.custom")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openai:           return "https://api.openai.com/v1/audio/transcriptions"
        case .gemini:           return "https://generativelanguage.googleapis.com/v1beta"
        case .alibaba:          return "https://dashscope.aliyuncs.com/compatible-mode/v1/audio/transcriptions"
        case .bytedance:        return "https://ark.cn-beijing.volces.com/api/v3/audio/transcriptions"
        case .glm:              return "https://open.bigmodel.cn/api/paas/v4/audio/transcriptions"
        case .groq:             return "https://api.groq.com/openai/v1/audio/transcriptions"
        case .senseVoice:       return Self.senseVoiceDGXSparkURL
        case .cohereTranscribe: return Self.cohereTranscribeLocalURL
        case .custom:           return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .openai:           return "whisper-1"
        case .gemini:           return "gemini-2.0-flash"
        case .alibaba:          return "sensevoice-v1"
        case .bytedance:        return "doubao-seed-asr"
        case .glm:              return "glm-asr-2512"
        case .groq:             return "whisper-large-v3-turbo"
        case .senseVoice:       return "sensevoice"
        case .cohereTranscribe: return Self.cohereTranscribeDefaultModel
        case .custom:           return ""
        }
    }

    /// Self-hosted OpenAI-compatible endpoints do not require authentication.
    var allowsEmptyAPIKey: Bool {
        self == .senseVoice || self == .cohereTranscribe
    }

    /// The API format used by this provider
    var apiFormat: ASRAPIFormat {
        switch self {
        case .gemini: return .gemini
        default:      return .openaiCompatible
        }
    }
}

/// Defines how the ASR request/response is formatted
enum ASRAPIFormat: Sendable {
    /// Standard OpenAI Whisper multipart/form-data format (used by OpenAI, Groq, Alibaba compatible-mode, ByteDance, GLM, etc.)
    case openaiCompatible
    /// Google Gemini JSON format with base64-encoded audio
    case gemini
}

// MARK: - ASR Config

struct ASRConfig: Codable, Sendable {
    var provider: ASRProvider
    var baseURL: String
    var apiKey: String
    var model: String

    private static let providerKey = "asrProvider"
    private static let baseURLKey = "asrBaseURL"
    private static let apiKeyKey = "asrAPIKey"
    private static let modelKey = "asrModel"

    static func load(
        defaults: UserDefaults = .standard,
        keychainLoader: (String) -> String? = { KeychainHelper.load(key: $0) }
    ) -> ASRConfig? {
        let provider: ASRProvider
        if let providerRaw = defaults.string(forKey: providerKey) {
            provider = ASRProvider(rawValue: providerRaw) ?? .custom
        } else {
            provider = ASRProvider.defaultProvider
        }
        let baseURL = defaults.string(forKey: baseURLKey) ?? provider.defaultBaseURL
        let model = defaults.string(forKey: modelKey) ?? provider.defaultModel
        guard !baseURL.isEmpty, !model.isEmpty else {
            return nil
        }
        // Load API key from Keychain (fall back to UserDefaults for migration)
        let apiKey = keychainLoader(apiKeyKey)
                     ?? defaults.string(forKey: apiKeyKey)
                     ?? ""
        guard provider.allowsEmptyAPIKey || !apiKey.isEmpty else { return nil }
        return ASRConfig(provider: provider, baseURL: baseURL, apiKey: apiKey, model: model)
    }

    func save() throws {
        let defaults = UserDefaults.standard
        if apiKey.isEmpty {
            guard KeychainHelper.delete(key: Self.apiKeyKey) else {
                throw ASRConfigError.keychainSaveFailed
            }
        } else {
            guard KeychainHelper.save(key: Self.apiKeyKey, value: apiKey) else {
                throw ASRConfigError.keychainSaveFailed
            }
        }
        defaults.set(provider.rawValue, forKey: Self.providerKey)
        defaults.set(baseURL, forKey: Self.baseURLKey)
        defaults.set(model, forKey: Self.modelKey)
        defaults.removeObject(forKey: Self.apiKeyKey)
    }
}

enum ASRConfigError: LocalizedError {
    case keychainSaveFailed

    var errorDescription: String? {
        switch self {
        case .keychainSaveFailed:
            return L10n.tr("asr.error.keychain_save_failed")
        }
    }
}

// MARK: - ASR Service

final class ASRService {

    private let session: URLSession
    private let directSession: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        config.httpMaximumConnectionsPerHost = 2
        config.httpShouldUsePipelining = true
        session = URLSession(configuration: config)
        // Private model endpoints must stay on the local/Tailscale route. A system
        // HTTP proxy may otherwise return 503 after several seconds without ever
        // contacting the model. Public providers retain the user's system proxy.
        let directConfig = config.copy() as! URLSessionConfiguration
        directConfig.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        directSession = URLSession(configuration: directConfig)
    }

    deinit {
        session.invalidateAndCancel()
        directSession.invalidateAndCancel()
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let bypassProxy = request.url.map { APIEndpointPolicy.shouldBypassProxy(for: $0) } ?? false
        let startedAt = ProcessInfo.processInfo.systemUptime
        let selectedSession = bypassProxy ? directSession : session
        let result = try await selectedSession.data(for: request)
        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        logger.info("[ASR_HTTP_COMPLETED] route=\(bypassProxy ? "direct" : "system", privacy: .public) status=\(status, privacy: .public) elapsedMs=\(elapsedMs, privacy: .public)")
        return result
    }

    private static let maxRetries = 2
    private static let retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504]

    static func normalizedLanguageCode(from localeIdentifier: String?) -> String? {
        guard let raw = localeIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-"),
              !raw.isEmpty else {
            return nil
        }
        if raw == "auto" { return "auto" }
        let prefix = raw.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return prefix.isEmpty ? nil : prefix
    }

    /// Transcribe an audio file using the cloud ASR API. Interactive balanced mode can
    /// disable retries so its deadline is spent on useful work instead of backoff sleeps.
    func transcribe(
        audioFileURL: URL,
        config: ASRConfig,
        language: String? = nil,
        recognitionHints: [String] = [],
        allowsRetry: Bool = true
    ) async throws -> String {
        logger.info("Using ASR provider: \(config.provider.displayName)")
        var lastError: Error?
        let maximumAttempts = allowsRetry ? Self.maxRetries + 1 : 1

        for attempt in 1...maximumAttempts {
            try Task.checkCancellation()
            if attempt > 1 {
                let delay = UInt64(1 << (attempt - 2)) * 1_000_000_000 // 1s, 2s exponential backoff
                logger.info("Retrying ASR request (attempt \(attempt)/\(maximumAttempts))")
                try await Task.sleep(nanoseconds: delay)
            }
            do {
                switch config.provider.apiFormat {
                case .openaiCompatible:
                    return try await transcribeOpenAICompatible(
                        audioFileURL: audioFileURL,
                        config: config,
                        language: language,
                        recognitionHints: recognitionHints
                    )
                case .gemini:
                    return try await transcribeGemini(
                        audioFileURL: audioFileURL,
                        config: config,
                        recognitionHints: recognitionHints
                    )
                }
            } catch let error as ASRError {
                if case .httpError(let code, _) = error, Self.retryableStatusCodes.contains(code) {
                    lastError = error
                    continue
                }
                throw error
            } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
                lastError = error
                continue
            } catch {
                throw error
            }
        }

        throw lastError ?? ASRError.invalidResponse
    }

    /// Test connection (dispatches to provider-specific method)
    func testConnection(config: ASRConfig) async throws -> String {
        switch config.provider.apiFormat {
        case .openaiCompatible:
            return try await testConnectionOpenAI(config: config)
        case .gemini:
            return try await testConnectionGemini(config: config)
        }
    }

    // MARK: - OpenAI-Compatible Format (OpenAI, Groq, Alibaba, ByteDance, GLM, Custom)

    private func transcribeOpenAICompatible(
        audioFileURL: URL,
        config: ASRConfig,
        language: String?,
        recognitionHints: [String]
    ) async throws -> String {
        let url = try APIEndpointPolicy.validatedURL(config.baseURL)
        let boundary = "Boundary-\(UUID().uuidString)"
        let recognitionPrompt = RecognitionHintPolicy.prompt(from: recognitionHints)
        let normalizedLanguage = Self.normalizedLanguageCode(from: language)
        let prepared = try await Task.detached(priority: .userInitiated) {
            try Self.prepareOpenAIRequest(
                url: url,
                boundary: boundary,
                audioFileURL: audioFileURL,
                apiKey: config.apiKey,
                model: config.model,
                language: normalizedLanguage,
                recognitionPrompt: recognitionPrompt
            )
        }.value

        logger.info("[ASR_REQUEST_SENT] audioBytes=\(prepared.audioByteCount, privacy: .public) recognitionHintCount=\(recognitionHints.count, privacy: .public)")

        let (data, response) = try await send(prepared.request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ASRError.invalidResponse
        }

        logger.info("ASR API response status: \(httpResponse.statusCode)")

        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "unknown"
            logger.error("ASR API error body: \(body, privacy: .private)")
            throw ASRError.httpError(httpResponse.statusCode, body)
        }

        // Parse response - try multiple formats
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // Maybe plain text response
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            throw ASRError.invalidResponse
        }

        logger.debug("ASR API response received")

        // OpenAI Whisper format: {"text": "..."}
        if let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // GLM format: might have result/data/choices
        if let result = json["result"] as? String {
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let data = json["data"] as? [String: Any], let text = data["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        throw ASRError.invalidResponse
    }

    private func testConnectionOpenAI(config: ASRConfig) async throws -> String {
        let url = try APIEndpointPolicy.validatedURL(config.baseURL)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        body.append("\(config.model)\r\n")
        body.append("--\(boundary)--\r\n")
        request.httpBody = body

        let (data, response) = try await send(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let responseBody = String(data: data, encoding: .utf8) ?? ""

        if statusCode == 200 {
            return L10n.tr("asr.test.ok_200")
        } else if (statusCode == 400 || statusCode == 422) && Self.looksLikeMissingFileError(responseBody) {
            return L10n.tr("asr.test.auth_ok_missing_audio")
        } else if statusCode == 401 || statusCode == 403 {
            throw ASRError.httpError(statusCode, "Authentication failed")
        } else {
            throw ASRError.httpError(statusCode, String(responseBody.prefix(200)))
        }
    }

    // MARK: - Google Gemini Format

    private func geminiGenerateContentURL(config: ASRConfig) throws -> URL {
        var urlString = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !urlString.hasSuffix("/") { urlString += "/" }
        urlString += "models/\(config.model):generateContent"
        return try APIEndpointPolicy.validatedURL(urlString)
    }

    private func transcribeGemini(
        audioFileURL: URL,
        config: ASRConfig,
        recognitionHints: [String]
    ) async throws -> String {
        let url = try geminiGenerateContentURL(config: config)

        let prepared = try await Task.detached(priority: .userInitiated) {
            try Self.prepareGeminiBody(audioFileURL: audioFileURL, recognitionHints: recognitionHints)
        }.value

        logger.info("Sending audio to Gemini API, model: \(config.model), file size: \(prepared.audioByteCount) bytes")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        }
        request.httpBody = prepared.body

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ASRError.invalidResponse
        }

        logger.info("Gemini API response status: \(httpResponse.statusCode)")

        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "unknown"
            logger.error("Gemini API error body: \(body, privacy: .private)")
            throw ASRError.httpError(httpResponse.statusCode, body)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ASRError.invalidResponse
        }

        logger.debug("Gemini API response received")

        // Gemini response: {"candidates": [{"content": {"parts": [{"text": "..."}]}}]}
        if let candidates = json["candidates"] as? [[String: Any]],
           let firstCandidate = candidates.first,
           let content = firstCandidate["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]],
           let firstPart = parts.first,
           let text = firstPart["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        throw ASRError.invalidResponse
    }

    private func testConnectionGemini(config: ASRConfig) async throws -> String {
        let url = try geminiGenerateContentURL(config: config)

        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": "Hello"]
                    ]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        }
        request.timeoutInterval = 10
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await send(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let responseBody = String(data: data, encoding: .utf8) ?? ""

        if statusCode == 200 {
            return L10n.fmt("asr.test.gemini_ok", config.model)
        }
        throw ASRError.httpError(statusCode, String(responseBody.prefix(200)))
    }

    enum ASRError: LocalizedError {
        case invalidURL
        case httpError(Int, String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .invalidURL: return L10n.tr("asr.error.invalid_url")
            case .httpError(let code, let msg): return "HTTP \(code): \(msg)"
            case .invalidResponse: return L10n.tr("asr.error.invalid_response")
            }
        }
    }

    private static func looksLikeMissingFileError(_ body: String) -> Bool {
        let lowercased = body.lowercased()
        let mentionsMissingFile = lowercased.contains("file") ||
                                  lowercased.contains("audio") ||
                                  lowercased.contains("multipart")
        let mentionsCredentialOrModel = lowercased.contains("api key") ||
                                        lowercased.contains("apikey") ||
                                        lowercased.contains("token") ||
                                        lowercased.contains("model")
        return mentionsMissingFile && !mentionsCredentialOrModel
    }

    private struct PreparedRequest: Sendable {
        let request: URLRequest
        let audioByteCount: Int
    }

    private struct PreparedBody: Sendable {
        let body: Data
        let audioByteCount: Int
    }

    private static func prepareOpenAIRequest(
        url: URL,
        boundary: String,
        audioFileURL: URL,
        apiKey: String,
        model: String,
        language: String?,
        recognitionPrompt: String
    ) throws -> PreparedRequest {
        let audioData = try Data(contentsOf: audioFileURL, options: .mappedIfSafe)
        let filename = audioFileURL.lastPathComponent
        let mimeType = audioFileURL.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "audio/wav"

        var body = Data()
        body.reserveCapacity(audioData.count + 1_024)
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        body.append("\(model)\r\n")
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"stream\"\r\n\r\n")
        body.append("false\r\n")
        if let language, !language.isEmpty {
            body.append("--\(boundary)\r\n")
            body.append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            body.append("\(language)\r\n")
        }
        if !recognitionPrompt.isEmpty {
            body.append("--\(boundary)\r\n")
            body.append("Content-Disposition: form-data; name=\"prompt\"\r\n\r\n")
            body.append("\(recognitionPrompt)\r\n")
        }
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        body.append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(audioData)
        body.append("\r\n")
        body.append("--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return PreparedRequest(request: request, audioByteCount: audioData.count)
    }

    private static func prepareGeminiBody(audioFileURL: URL, recognitionHints: [String]) throws -> PreparedBody {
        let audioData = try Data(contentsOf: audioFileURL, options: .mappedIfSafe)
        let base64Audio = audioData.base64EncodedString()
        let mimeType = audioFileURL.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "audio/wav"
        let recognitionPrompt = RecognitionHintPolicy.prompt(from: recognitionHints)
        let instruction = recognitionPrompt.isEmpty
            ? "Transcribe the following audio accurately. Return only the transcribed text, nothing else. Do not add any explanations or formatting."
            : "Transcribe the following audio accurately. Return only the transcribed text, nothing else. Do not add any explanations or formatting. \(recognitionPrompt)"
        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": instruction],
                        ["inlineData": ["mimeType": mimeType, "data": base64Audio]]
                    ]
                ]
            ]
        ]
        return PreparedBody(
            body: try JSONSerialization.data(withJSONObject: body),
            audioByteCount: audioData.count
        )
    }
}

// MARK: - Interactive Pipeline Policies

enum AudioUploadPolicy {
    static let directUploadByteLimit = 4 * 1_024 * 1_024

    static func shouldCompress(fileByteCount: Int) -> Bool {
        fileByteCount > directUploadByteLimit
    }
}

enum LongSessionBudgetPolicy {
    static func asrDeadlineNanoseconds(forAudioDuration duration: TimeInterval?) -> UInt64 {
        let seconds = max(20.0, min(120.0, 15.0 + max(duration ?? 0, 0) * 0.4))
        return UInt64(seconds * 1_000_000_000)
    }

    static func autoRefineTimeoutNanoseconds(forCharacterCount count: Int) -> UInt64 {
        let extraChars = max(0, count - 120)
        let seconds = max(6.0, min(35.0, 6.0 + Double(extraChars) * 0.02))
        return UInt64(seconds * 1_000_000_000)
    }
}

enum CloudDeadlinePolicy {
    static func deadlineSeconds(audioDuration: TimeInterval, recentLatency: TimeInterval?) -> TimeInterval {
        let durationAllowance = min(max(audioDuration, 0) * 0.04, 1.0)
        let baseline = 2.0 + durationAllowance
        guard let recentLatency, recentLatency > 0 else { return baseline }
        return min(4.0, max(baseline, recentLatency * 1.35 + 0.25))
    }
}

enum TranscriptionSelector {
    static func choose(cloud: String, apple: String, audioDuration: TimeInterval?) -> String {
        let cloudText = cloud.trimmingCharacters(in: .whitespacesAndNewlines)
        let appleText = apple.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cloudText.isEmpty else { return appleText }
        guard !appleText.isEmpty else { return cloudText }

        if isSuspicious(cloudText, comparedWith: appleText, audioDuration: audioDuration),
           !isSuspicious(appleText, comparedWith: cloudText, audioDuration: audioDuration) {
            return appleText
        }
        return cloudText
    }

    static func isSuspicious(
        _ text: String,
        comparedWith alternative: String = "",
        audioDuration: TimeInterval? = nil
    ) -> Bool {
        let compact = text.filter { !$0.isWhitespace && !$0.isPunctuation }
        guard !compact.isEmpty else { return true }

        if let audioDuration, audioDuration >= 0.5,
           compact.count > 30,
           Double(compact.count) / audioDuration > 20 {
            return true
        }

        let alternativeCount = alternative.filter { !$0.isWhitespace && !$0.isPunctuation }.count
        if alternativeCount >= 4, compact.count > max(alternativeCount * 4, alternativeCount + 80) {
            return true
        }

        return containsRunawayRepetition(in: compact)
    }

    private static func containsRunawayRepetition(in text: String) -> Bool {
        // Keep the quality guard bounded even if a broken endpoint returns a huge body.
        let characters = Array(text.prefix(1_024))
        guard characters.count >= 6 else { return false }

        for unitLength in 1...min(16, characters.count / 3) {
            var start = 0
            while start + unitLength * 3 <= characters.count {
                let unit = Array(characters[start..<(start + unitLength)])
                var repetitions = 1
                var cursor = start + unitLength
                while cursor + unitLength <= characters.count,
                      Array(characters[cursor..<(cursor + unitLength)]) == unit {
                    repetitions += 1
                    cursor += unitLength
                }
                if repetitions >= 3, repetitions * unitLength >= 6 {
                    return true
                }
                start += 1
            }
        }
        return false
    }
}

enum CloudValidationStatus: String, Codable, Equatable {
    case verified
    case differs
    case unavailable

    var displayName: String {
        switch self {
        case .verified: return L10n.tr("asr.cloud_validation.verified")
        case .differs: return L10n.tr("asr.cloud_validation.differs")
        case .unavailable: return L10n.tr("asr.cloud_validation.unavailable")
        }
    }
}

enum CloudValidationPolicy {
    static func status(local: String, cloud: String) -> CloudValidationStatus {
        let localText = normalized(local)
        let cloudText = normalized(cloud)
        guard !localText.isEmpty, !cloudText.isEmpty else { return .unavailable }
        return localText == cloudText ? .verified : .differs
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }
}

// MARK: - Data extension for multipart

private extension Data {
    mutating func append(_ string: String) {
        if let data = string.data(using: .utf8) {
            append(data)
        }
    }
}
