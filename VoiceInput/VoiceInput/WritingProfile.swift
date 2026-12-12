import Foundation

enum WritingCleanupLevel: String, Codable, CaseIterable {
    case verbatim
    case light
    case natural
    case polished

    var displayName: String {
        switch self {
        case .verbatim: return L10n.tr("writing.cleanup.verbatim.name")
        case .light: return L10n.tr("writing.cleanup.light.name")
        case .natural: return L10n.tr("writing.cleanup.natural.name")
        case .polished: return L10n.tr("writing.cleanup.polished.name")
        }
    }

    var detail: String {
        switch self {
        case .verbatim: return L10n.tr("writing.cleanup.verbatim.detail")
        case .light: return L10n.tr("writing.cleanup.light.detail")
        case .natural: return L10n.tr("writing.cleanup.natural.detail")
        case .polished: return L10n.tr("writing.cleanup.polished.detail")
        }
    }
}

enum WritingScenario: String, Codable, CaseIterable {
    case general
    case personalMessage
    case workMessage
    case email
    case aiPrompt
    case code

    var displayName: String {
        switch self {
        case .general: return L10n.tr("writing.scenario.general.name")
        case .personalMessage: return L10n.tr("writing.scenario.personal_message.name")
        case .workMessage: return L10n.tr("writing.scenario.work_message.name")
        case .email: return L10n.tr("writing.scenario.email.name")
        case .aiPrompt: return "AI Prompt"
        case .code: return L10n.tr("writing.scenario.code.name")
        }
    }

    var refinementGuidance: String {
        switch self {
        case .general:
            return "使用自然、清晰的中文表达。"
        case .personalMessage:
            return "保持简短、自然的消息语气，不添加客套话。"
        case .workMessage:
            return "保持简洁、明确、适合工作协作的表达。"
        case .email:
            return "整理为清晰的邮件正文，但不虚构称呼、承诺或落款。"
        case .aiPrompt:
            return "保留用户意图，将明确的多个要求整理为易读结构；不要补充未说过的要求。"
        case .code:
            return "严格保留代码、命令、文件名、变量名、版本号和英文技术词的大小写。"
        }
    }
}

struct WritingProfile: Codable, Equatable {
    static let storageKey = "writingProfile"
    static let defaultProfile = WritingProfile(cleanupLevel: .natural, scenario: .general)

    var cleanupLevel: WritingCleanupLevel
    var scenario: WritingScenario

    init(cleanupLevel: WritingCleanupLevel = .natural, scenario: WritingScenario = .general) {
        self.cleanupLevel = cleanupLevel
        self.scenario = scenario
    }

    static func load(defaults: UserDefaults = .standard) -> WritingProfile {
        guard let data = defaults.data(forKey: storageKey),
              let profile = try? JSONDecoder().decode(WritingProfile.self, from: data) else {
            return defaultProfile
        }
        return profile
    }

    func save(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

struct WritingProcessingResult: Equatable {
    let text: String
    let processingNote: String
    let shouldAttemptLLMRefinement: Bool
}

enum WritingProcessor {
    static func process(dictionaryText: String, profile: WritingProfile) -> WritingProcessingResult {
        switch profile.cleanupLevel {
        case .verbatim:
            return WritingProcessingResult(
                text: dictionaryText,
                processingNote: L10n.tr("writing.note.verbatim"),
                shouldAttemptLLMRefinement: false
            )
        case .light:
            return WritingProcessingResult(
                text: applyLightCleanup(to: dictionaryText),
                processingNote: L10n.tr("writing.note.light_only"),
                shouldAttemptLLMRefinement: false
            )
        case .natural, .polished:
            return WritingProcessingResult(
                text: applyLightCleanup(to: dictionaryText),
                processingNote: L10n.tr("writing.note.light_auto_ai_ready"),
                shouldAttemptLLMRefinement: true
            )
        }
    }

    static func applyLightCleanup(to text: String) -> String {
        guard !text.isEmpty else { return text }

        // Only remove fillers when they appear as independent utterances. Keeping a
        // preceding boundary avoids changing meaningful syllables inside a word.
        var cleaned = text.replacingOccurrences(
            of: #"(^|[\s，。！？；、])(?:嗯+|啊+|呃+|唔+|额+)(?:[，、]\s*|\s+)?"#,
            with: "$1",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(
            of: #"[ \t]{2,}"#,
            with: " ",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(
            of: #"(^|\n)[，、]\s*"#,
            with: "$1",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

