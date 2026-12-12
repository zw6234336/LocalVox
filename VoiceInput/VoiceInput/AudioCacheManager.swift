import Foundation
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "AudioCache")

/// Retains the most recent cloud-ASR failure for a short, manual retry window.
/// Audio is stored in the user's Caches directory and is never used as an archive.
final class AudioCacheManager: @unchecked Sendable {
    static let shared = AudioCacheManager()

    static let retryRetention: TimeInterval = 60 * 60

    private static let latestRetryKey = "latestRetryableCloudAudio"

    private struct RetryableAudio: Codable {
        let fileName: String
        let createdAt: Date
        let recordID: UUID?

        private enum CodingKeys: String, CodingKey {
            case fileName, createdAt, recordID
        }

        init(fileName: String, createdAt: Date, recordID: UUID?) {
            self.fileName = fileName
            self.createdAt = createdAt
            self.recordID = recordID
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fileName = try container.decode(String.self, forKey: .fileName)
            createdAt = try container.decode(Date.self, forKey: .createdAt)
            recordID = try container.decodeIfPresent(UUID.self, forKey: .recordID)
        }
    }

    private let cacheURL: URL
    private let defaults: UserDefaults
    private let ioQueue = DispatchQueue(label: "com.voiceinput.audio-cache", qos: .utility)
    private let retention: TimeInterval

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheURL = caches.appendingPathComponent("VoiceInput/AudioCache")
        self.defaults = .standard
        self.retention = Self.retryRetention
        try? FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
    }

    init(cacheURL: URL, defaults: UserDefaults = .standard, retention: TimeInterval = AudioCacheManager.retryRetention) {
        self.cacheURL = cacheURL
        self.defaults = defaults
        self.retention = retention
        try? FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
    }

    /// Copy an audio file into the one-item retry cache. The operation finishes before
    /// the caller is allowed to delete the original temporary recording.
    func retainForManualRetry(from sourceURL: URL, recordID: UUID? = nil) async -> Bool {
        await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: self.retainSynchronously(from: sourceURL, recordID: recordID))
            }
        }
    }

    func hasRetryableAudio() -> Bool {
        ioQueue.sync {
            latestRetryableAudioURLSynchronously() != nil
        }
    }

    func latestRetryableAudioURL() -> URL? {
        ioQueue.sync {
            latestRetryableAudioURLSynchronously()
        }
    }

    /// Returns the journal record associated with the retry clip, if it was created
    /// by a newer version of VoiceInput. Old retry files intentionally remain valid.
    func latestRetryableRecordID() -> UUID? {
        ioQueue.sync {
            latestRetryableAudioSynchronously()?.recordID
        }
    }

    /// Discard the retry copy after a successful retry or an explicit user action.
    func discardLatestRetryableAudio() {
        ioQueue.sync {
            discardLatestRetryableAudioSynchronously()
        }
    }

    private func retainSynchronously(from sourceURL: URL, recordID: UUID?) -> Bool {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            logger.warning("Retry cache skipped because source audio no longer exists.")
            return false
        }

        let extensionName = sourceURL.pathExtension.isEmpty ? "wav" : sourceURL.pathExtension.lowercased()
        let destination = cacheURL.appendingPathComponent("retry-\(UUID().uuidString).\(extensionName)")
        do {
            try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
            let previousAudioURL = latestRetryableAudioURLSynchronously()
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            let record = RetryableAudio(
                fileName: destination.lastPathComponent,
                createdAt: Date(),
                recordID: recordID
            )
            defaults.set(try JSONEncoder().encode(record), forKey: Self.latestRetryKey)
            if let previousAudioURL, previousAudioURL != destination {
                try? FileManager.default.removeItem(at: previousAudioURL)
            }
            logger.info("Cached failed cloud-ASR audio for manual retry.")
            return true
        } catch {
            try? FileManager.default.removeItem(at: destination)
            logger.error("Unable to cache failed cloud-ASR audio: \(error.localizedDescription)")
            return false
        }
    }

    private func latestRetryableAudioURLSynchronously() -> URL? {
        latestRetryableAudioSynchronously()?.url
    }

    private func latestRetryableAudioSynchronously() -> (url: URL, recordID: UUID?)? {
        guard let data = defaults.data(forKey: Self.latestRetryKey) else {
            return nil
        }
        guard let record = try? JSONDecoder().decode(RetryableAudio.self, from: data),
              Date().timeIntervalSince(record.createdAt) <= retention,
              !record.fileName.contains("/"),
              !record.fileName.contains("\\") else {
            discardLatestRetryableAudioSynchronously()
            return nil
        }

        let audioURL = cacheURL.appendingPathComponent(record.fileName)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            defaults.removeObject(forKey: Self.latestRetryKey)
            return nil
        }
        return (audioURL, record.recordID)
    }

    private func discardLatestRetryableAudioSynchronously() {
        if let data = defaults.data(forKey: Self.latestRetryKey),
           let record = try? JSONDecoder().decode(RetryableAudio.self, from: data),
           !record.fileName.contains("/"),
           !record.fileName.contains("\\") {
            let audioURL = cacheURL.appendingPathComponent(record.fileName)
            try? FileManager.default.removeItem(at: audioURL)
        }
        defaults.removeObject(forKey: Self.latestRetryKey)
    }
}
