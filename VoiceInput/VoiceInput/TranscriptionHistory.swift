import Foundation
import os.log

private let historyLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app",
    category: "TranscriptionHistory"
)

// MARK: - Transcription Record

enum TranscriptionDeliveryStatus: String, Codable {
    case inserted
    case copied
    case pendingRecovery
    case failed
    case cancelled

    var displayName: String {
        switch self {
        case .inserted: return L10n.tr("history.status.inserted")
        case .copied: return L10n.tr("history.status.copied")
        case .pendingRecovery: return L10n.tr("history.status.pending_recovery")
        case .failed: return L10n.tr("history.status.failed")
        case .cancelled: return L10n.tr("history.status.cancelled")
        }
    }
}

struct TranscriptionRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var timestamp: Date
    var rawText: String
    var dictionaryText: String
    var finalText: String
    var language: String
    var cleanupLevel: WritingCleanupLevel
    var scenario: WritingScenario
    var deliveryStatus: TranscriptionDeliveryStatus
    var targetApplication: String?
    var targetApplicationBundleID: String?
    var usedContext: Bool
    var processingNote: String?
    var failureDescription: String?
    var hasRetryableAudio: Bool
    var stageDurations: [String: Int]
    var cloudValidationStatus: CloudValidationStatus?
    var cloudValidatedText: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        rawText: String,
        dictionaryText: String? = nil,
        finalText: String,
        language: String,
        cleanupLevel: WritingCleanupLevel = .natural,
        scenario: WritingScenario = .general,
        deliveryStatus: TranscriptionDeliveryStatus = .inserted,
        targetApplication: String? = nil,
        targetApplicationBundleID: String? = nil,
        usedContext: Bool = false,
        processingNote: String? = nil,
        failureDescription: String? = nil,
        hasRetryableAudio: Bool = false,
        stageDurations: [String: Int] = [:],
        cloudValidationStatus: CloudValidationStatus? = nil,
        cloudValidatedText: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawText = rawText
        self.dictionaryText = dictionaryText ?? finalText
        self.finalText = finalText
        self.language = language
        self.cleanupLevel = cleanupLevel
        self.scenario = scenario
        self.deliveryStatus = deliveryStatus
        self.targetApplication = targetApplication
        self.targetApplicationBundleID = targetApplicationBundleID
        self.usedContext = usedContext
        self.processingNote = processingNote
        self.failureDescription = failureDescription
        self.hasRetryableAudio = hasRetryableAudio
        self.stageDurations = stageDurations
        self.cloudValidationStatus = cloudValidationStatus
        self.cloudValidatedText = cloudValidatedText
    }

    private enum CodingKeys: String, CodingKey {
        case id, timestamp, rawText, dictionaryText, finalText, language
        case cleanupLevel, scenario, deliveryStatus, targetApplication, targetApplicationBundleID
        case usedContext, processingNote, failureDescription, hasRetryableAudio, stageDurations
        case cloudValidationStatus, cloudValidatedText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        rawText = try container.decode(String.self, forKey: .rawText)
        finalText = try container.decode(String.self, forKey: .finalText)
        language = try container.decode(String.self, forKey: .language)
        dictionaryText = try container.decodeIfPresent(String.self, forKey: .dictionaryText) ?? finalText
        cleanupLevel = try container.decodeIfPresent(WritingCleanupLevel.self, forKey: .cleanupLevel) ?? .natural
        scenario = try container.decodeIfPresent(WritingScenario.self, forKey: .scenario) ?? .general
        deliveryStatus = try container.decodeIfPresent(TranscriptionDeliveryStatus.self, forKey: .deliveryStatus) ?? .inserted
        targetApplication = try container.decodeIfPresent(String.self, forKey: .targetApplication)
        targetApplicationBundleID = try container.decodeIfPresent(String.self, forKey: .targetApplicationBundleID)
        usedContext = try container.decodeIfPresent(Bool.self, forKey: .usedContext) ?? false
        processingNote = try container.decodeIfPresent(String.self, forKey: .processingNote)
        failureDescription = try container.decodeIfPresent(String.self, forKey: .failureDescription)
        hasRetryableAudio = try container.decodeIfPresent(Bool.self, forKey: .hasRetryableAudio) ?? false
        stageDurations = try container.decodeIfPresent([String: Int].self, forKey: .stageDurations) ?? [:]
        cloudValidationStatus = try container.decodeIfPresent(CloudValidationStatus.self, forKey: .cloudValidationStatus)
        cloudValidatedText = try container.decodeIfPresent(String.self, forKey: .cloudValidatedText)
    }
}

// MARK: - Transcription History

final class TranscriptionHistory {

    static let shared = TranscriptionHistory()

    private static let storageKey = "transcriptionHistory"
    private static let maxRecords = 200

    private(set) var records: [TranscriptionRecord] = []

    private init() {
        load()
    }

    // MARK: - Persistence

    func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([TranscriptionRecord].self, from: data) else {
            records = []
            return
        }
        records = decoded
    }

    func save() {
        if records.count > Self.maxRecords {
            records = Array(records.prefix(Self.maxRecords))
        }
        do {
            let data = try JSONEncoder().encode(records)
            UserDefaults.standard.set(data, forKey: Self.storageKey)
            historyLogger.debug("[TRANSCRIPTION_HISTORY_SAVED] Local history persisted recordCount=\(self.records.count, privacy: .public)")
        } catch {
            historyLogger.error("[TRANSCRIPTION_HISTORY_SAVE_FAILED] Local history could not be persisted errorType=\(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: - Operations

    func add(_ record: TranscriptionRecord) {
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        save()
        NotificationCenter.default.post(name: .transcriptionHistoryUpdated, object: nil)
    }

    func update(_ record: TranscriptionRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else {
            add(record)
            return
        }
        records[index] = record
        save()
        NotificationCenter.default.post(name: .transcriptionHistoryUpdated, object: nil)
    }

    func remove(id: UUID) {
        records.removeAll { $0.id == id }
        save()
        NotificationCenter.default.post(name: .transcriptionHistoryUpdated, object: nil)
    }

    func clear() {
        records.removeAll()
        save()
        NotificationCenter.default.post(name: .transcriptionHistoryUpdated, object: nil)
    }
}

// MARK: - Conversation Context Builder

enum ConversationContextBuilder {

    private static let termRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])[A-Za-z][A-Za-z0-9.+#_-]*(?: [A-Z][A-Za-z0-9.+#_-]*){0,2}(?![A-Za-z0-9_])"#
    )

    private static let genericTokens: Set<String> = [
        "the", "and", "for", "with", "from", "this", "that", "have", "will", "your",
        "http", "https", "www", "com", "org", "net", "ok", "yes", "no",
        "app", "mac", "file", "code", "text", "line"
    ]

    /// Collects recent successful utterances in the same foreground application,
    /// returned chronologically (oldest to newest) within strict age and length budgets.
    static func recentUtterances(
        from records: [TranscriptionRecord],
        bundleIdentifier: String?,
        now: Date = Date(),
        maxAge: TimeInterval = 1200,
        maxCount: Int = 4,
        maxCharactersPerUtterance: Int = 180,
        maxTotalCharacters: Int = 520
    ) -> [String] {
        guard let normalizedBundleID = bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !normalizedBundleID.isEmpty,
            maxCount > 0,
            maxTotalCharacters > 0 else {
            return []
        }

        var collected: [String] = []
        var totalCharacters = 0

        for record in records {
            guard record.targetApplicationBundleID?.lowercased() == normalizedBundleID else {
                continue
            }
            let age = now.timeIntervalSince(record.timestamp)
            guard age >= -5 && age <= maxAge else {
                continue
            }
            guard record.deliveryStatus == .inserted || record.deliveryStatus == .copied else {
                continue
            }

            let trimmed = record.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let snippet: String
            if trimmed.count > maxCharactersPerUtterance {
                snippet = String(trimmed.prefix(maxCharactersPerUtterance)) + "…"
            } else {
                snippet = trimmed
            }

            if collected.last == snippet {
                continue
            }

            let nextTotal = totalCharacters + snippet.count
            if !collected.isEmpty && nextTotal > maxTotalCharacters {
                break
            }

            collected.append(snippet)
            totalCharacters = nextTotal

            if collected.count >= maxCount {
                break
            }
        }

        return collected.reversed()
    }

    /// Extracts recurring or multi-word Latin product/technical topic terms from
    /// recent utterances, cursor surroundings, and an optional active window title.
    static func extractTopicTerms(
        from utterances: [String],
        windowTitle: String? = nil,
        cursorText: String? = nil,
        excludedAppName: String? = nil,
        maxCount: Int = 8
    ) -> [String] {
        guard maxCount > 0 else { return [] }

        struct CandidateStats {
            var display: String
            var score: Int
            var lastRecency: Int
            var isMultiWord: Bool
        }

        let normalizedExcludedApp = excludedAppName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var statsByKey: [String: CandidateStats] = [:]
        var seenInContent = Set<String>()

        func recordMatches(in text: String, weight: Int, recency: Int, isWindowTitle: Bool) {
            guard let termRegex, !text.isEmpty else { return }
            let nsRange = NSRange(text.startIndex..., in: text)
            let matches = termRegex.matches(in: text, range: nsRange)
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let candidate = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard candidate.count >= 2 && candidate.count <= 40 else { continue }

                let lowercased = candidate.lowercased()
                guard !genericTokens.contains(lowercased) else { continue }
                if isWindowTitle,
                   let normalizedExcludedApp,
                   !normalizedExcludedApp.isEmpty,
                   lowercased == normalizedExcludedApp,
                   !seenInContent.contains(lowercased) {
                    continue
                }

                if !isWindowTitle {
                    seenInContent.insert(lowercased)
                }

                let isMultiWord = candidate.contains(" ")
                let termWeight = weight + (isMultiWord ? 1 : 0)

                if var existing = statsByKey[lowercased] {
                    existing.score += termWeight
                    existing.display = candidate
                    existing.lastRecency = max(existing.lastRecency, recency)
                    statsByKey[lowercased] = existing
                } else {
                    statsByKey[lowercased] = CandidateStats(
                        display: candidate,
                        score: termWeight,
                        lastRecency: recency,
                        isMultiWord: isMultiWord
                    )
                }
            }
        }

        for (index, utterance) in utterances.enumerated() {
            recordMatches(in: utterance, weight: 2, recency: index + 1, isWindowTitle: false)
        }

        if let cursorText = cursorText?.trimmingCharacters(in: .whitespacesAndNewlines), !cursorText.isEmpty {
            recordMatches(in: cursorText, weight: 2, recency: utterances.count + 1, isWindowTitle: false)
        }

        if let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            recordMatches(in: title, weight: 1, recency: 0, isWindowTitle: true)
        }

        let sorted = statsByKey.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.isMultiWord != rhs.isMultiWord { return lhs.isMultiWord }
            if lhs.lastRecency != rhs.lastRecency { return lhs.lastRecency > rhs.lastRecency }
            return lhs.display.count > rhs.display.count
        }

        var selected: [CandidateStats] = []
        for item in sorted {
            if !item.isMultiWord {
                let tokenLower = item.display.lowercased()
                let coveredBySelectedPhrase = selected.contains { chosen in
                    chosen.isMultiWord &&
                    chosen.score >= item.score &&
                    chosen.display
                        .lowercased()
                        .split(separator: " ")
                        .contains(Substring(tokenLower))
                }
                if coveredBySelectedPhrase {
                    continue
                }
            }
            selected.append(item)
            if selected.count >= maxCount {
                break
            }
        }

        return selected.map(\.display)
    }
}

// MARK: - Notification

extension Notification.Name {
    static let transcriptionHistoryUpdated = Notification.Name("transcriptionHistoryUpdated")
}
