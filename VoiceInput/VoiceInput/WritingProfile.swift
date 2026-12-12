import Foundation

enum WritingCleanupLevel: String, Codable, CaseIterable {
    case verbatim
    case light
    case natural
    case polished

    var displayName: String {
        switch self {
        case .verbatim: return "逐字"
        case .light: return "轻度"
        case .natural: return "自然"
        case .polished: return "成稿"
        }
    }

    var detail: String {
        switch self {
        case .verbatim: return "保留识别文本，仅应用个人词典"
        case .light: return "去除独立口头语与明显空白"
        case .natural: return "整理口语表达，保留原意"
        case .polished: return "按场景生成可发送文本，可随时回看原文"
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
        case .general: return "通用"
        case .personalMessage: return "消息"
        case .workMessage: return "工作沟通"
        case .email: return "邮件"
        case .aiPrompt: return "AI Prompt"
        case .code: return "代码"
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
                processingNote: "逐字档仅应用了个人词典。",
                shouldAttemptLLMRefinement: false
            )
        case .light:
            return WritingProcessingResult(
                text: applyLightCleanup(to: dictionaryText),
                processingNote: "轻度本地整理已去除独立口头语与多余空白。",
                shouldAttemptLLMRefinement: false
            )
        case .natural, .polished:
            return WritingProcessingResult(
                text: applyLightCleanup(to: dictionaryText),
                processingNote: "已完成本地轻度整理；如启用自动 AI 优化，将按所选场景继续处理。",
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

