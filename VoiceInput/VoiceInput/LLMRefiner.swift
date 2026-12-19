import Foundation
import os.log

private let llmLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "LLM")

// MARK: - LLM Config

struct LLMConfig: Codable {
    static let localDefaultBaseURL = "http://127.0.0.1:8001/v1"
    static let localDefaultModel = "mlx-community/Qwen3-4B-Instruct-2507-4bit"

    var baseURL: String
    var apiKey: String
    var model: String

    private static let baseURLKey = "llmBaseURL"
    private static let apiKeyKey = "llmAPIKey"
    private static let modelKey = "llmModel"

    static func allowsEmptyAPIKey(for baseURL: String) -> Bool {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return APIEndpointPolicy.shouldBypassProxy(for: url)
    }

    static func load(
        defaults: UserDefaults = .standard,
        keychainLoader: (String) -> String? = { KeychainHelper.load(key: $0) }
    ) -> LLMConfig? {
        let hasSavedBaseURL = defaults.object(forKey: baseURLKey) != nil
        let hasSavedModel = defaults.object(forKey: modelKey) != nil
        if !hasSavedBaseURL && !hasSavedModel {
            return LLMConfig(
                baseURL: Self.localDefaultBaseURL,
                apiKey: "",
                model: Self.localDefaultModel
            )
        }
        guard let baseURL = defaults.string(forKey: baseURLKey),
              let model = defaults.string(forKey: modelKey),
              !baseURL.isEmpty, !model.isEmpty else {
            return nil
        }
        // Load API key from Keychain (fall back to UserDefaults for migration)
        let apiKey = keychainLoader(apiKeyKey)
                     ?? defaults.string(forKey: apiKeyKey)
                     ?? ""
        guard !apiKey.isEmpty || allowsEmptyAPIKey(for: baseURL) else { return nil }
        return LLMConfig(baseURL: baseURL, apiKey: apiKey, model: model)
    }

    func save() throws {
        let defaults = UserDefaults.standard
        if apiKey.isEmpty {
            guard KeychainHelper.delete(key: Self.apiKeyKey) else {
                throw LLMConfigError.keychainSaveFailed
            }
        } else {
            guard KeychainHelper.save(key: Self.apiKeyKey, value: apiKey) else {
                throw LLMConfigError.keychainSaveFailed
            }
        }
        defaults.set(baseURL, forKey: Self.baseURLKey)
        defaults.set(model, forKey: Self.modelKey)
        defaults.removeObject(forKey: Self.apiKeyKey)
    }
}

enum LLMConfigError: LocalizedError {
    case keychainSaveFailed

    var errorDescription: String? {
        switch self {
        case .keychainSaveFailed:
            return L10n.tr("llm.error.keychain_save_failed")
        }
    }
}

struct RefinementContext: Equatable {
    var appName: String? = nil
    var windowTitle: String? = nil
    var recentUtterances: [String] = []
    var topicTerms: [String] = []
    var textBeforeCursor: String? = nil
    var textAfterCursor: String? = nil
    var clipboardText: String? = nil

    var hasRichDisambiguationContext: Bool {
        let hasWindow = !(windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasUtterances = recentUtterances.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasTopics = topicTerms.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasBefore = !(textBeforeCursor?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasAfter = !(textAfterCursor?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasClipboard = !(clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasWindow || hasUtterances || hasTopics || hasBefore || hasAfter || hasClipboard
    }
}

enum ScriptNormalizationPolicy {
    static func shouldConvertToSimplified(
        speechLanguage: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bool {
        let normalized = speechLanguage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if normalized == "zh-cn" || normalized == "zh-hans" || normalized.hasPrefix("zh-hans-") {
            return true
        }
        if normalized == "zh-tw" || normalized == "zh-hk" || normalized == "zh-hant" || normalized.hasPrefix("zh-hant-") {
            return false
        }
        if normalized == "auto" {
            let preferred = preferredLanguages.first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "_", with: "-") ?? ""
            if preferred.hasPrefix("zh-hant") || preferred.hasPrefix("zh-tw") || preferred.hasPrefix("zh-hk") {
                return false
            }
            return preferred.hasPrefix("zh-hans") || preferred.hasPrefix("zh-cn")
        }
        return false
    }

    static func normalizeIfNeeded(
        _ text: String,
        speechLanguage: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        guard !text.isEmpty,
              shouldConvertToSimplified(speechLanguage: speechLanguage, preferredLanguages: preferredLanguages) else {
            return text
        }
        return text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
    }
}

// MARK: - LLM Refiner

final class LLMRefiner {

    private let session: URLSession
    private let directSession: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config)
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

    /// Maximum number of characters of clipboard text passed to the LLM as context.
    /// Chosen to stay well within typical token budget limits (~150 tokens at 3 chars/token).
    static let maxClipboardContextLength = 500
    static let maxCursorBeforeLength = 120
    static let maxCursorAfterLength = 80
    static let maxWindowTitleLength = 100

    static func relevantLearnedHints(
        _ hints: [(source: String, replacement: String)],
        for text: String
    ) -> [(source: String, replacement: String)] {
        guard !hints.isEmpty, !text.isEmpty else { return [] }
        let lowercasedText = text.lowercased()
        let textASCIITokens = asciiWordTokens(in: lowercasedText)
        let textCJKScalars = Set(text.unicodeScalars.filter { isCJKScalar($0) })

        return hints.filter { hint in
            let source = hint.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = hint.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CorrectionSuggestionEngine.isValidLearnedPair(source: source, replacement: replacement) else {
                return false
            }
            let isPureASCII = source.unicodeScalars.allSatisfy(\.isASCII)
            if isPureASCII {
                let sourceLower = source.lowercased()
                if lowercasedText.contains(sourceLower) {
                    return true
                }
                let maxDistance = max(1, min(2, sourceLower.count / 2))
                let sourceChars = Array(sourceLower)
                return textASCIITokens.contains { token in
                    abs(token.count - sourceLower.count) <= maxDistance &&
                    levenshteinDistance(Array(token), sourceChars) <= maxDistance
                }
            } else {
                if text.contains(source) {
                    return true
                }
                let sourceCJKScalars = Set(source.unicodeScalars.filter { isCJKScalar($0) })
                guard !sourceCJKScalars.isEmpty else { return false }
                let overlap = sourceCJKScalars.intersection(textCJKScalars).count
                let requiredOverlap = sourceCJKScalars.count >= 4 ? 2 : 1
                return overlap >= requiredOverlap
            }
        }
    }

    private static func asciiWordTokens(in lowercasedText: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"[a-z][a-z0-9._-]*"#) else { return [] }
        let range = NSRange(lowercasedText.startIndex..., in: lowercasedText)
        return regex.matches(in: lowercasedText, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: lowercasedText) else { return nil }
            return String(lowercasedText[swiftRange])
        }
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }

    static func buildPrompts(
        text: String,
        language: String,
        dictionaryEntries: [ReplacementEntry] = [],
        learnedHints: [(source: String, replacement: String)] = [],
        vocabularyTerms: [String] = [],
        context: RefinementContext = RefinementContext(),
        writingProfile: WritingProfile = .defaultProfile
    ) -> (systemPrompt: String, userPrompt: String) {
        let normalizedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let textContainsCJK = text.unicodeScalars.contains { isCJKScalar($0) }
        let isChinese = normalizedLanguage.hasPrefix("zh") || (normalizedLanguage == "auto" && textContainsCJK)
        let validEntries = dictionaryEntries.filter { !$0.original.isEmpty && !$0.replacement.isEmpty }
        let relevantLearned = relevantLearnedHints(
            learnedHints.filter { !$0.source.isEmpty && !$0.replacement.isEmpty },
            for: text
        )
        let knownVocabulary = RecognitionHintPolicy.mergedHints(
            vocabulary: vocabularyTerms,
            dictionaryEntries: validEntries,
            maximumCount: 60
        )

        let systemPrompt: String
        if isChinese {
            var vocabSection = ""
            if !knownVocabulary.isEmpty {
                vocabSection = """


                用户常用专有名词/英文词表（发音相近且语境匹配时优先采用）：
                \(knownVocabulary.joined(separator: ", "))
                """
            }

            var dictionarySection = ""
            if !validEntries.isEmpty {
                let mappings = validEntries.map { "  「\($0.original)」→「\($0.replacement)」" }.joined(separator: "\n")
                dictionarySection = """


                用户自定义替换词典（最高优先级，语境匹配时必须采用）：
                \(mappings)
                """
            }

            var learnedSection = ""
            if !relevantLearned.isEmpty {
                let examples = relevantLearned.map { "  「\($0.source)」→「\($0.replacement)」" }.joined(separator: "\n")
                learnedSection = """


                用户近期回改偏好（语境匹配时优先采用）：
                \(examples)
                """
            }

            let processingRule: String
            switch writingProfile.cleanupLevel {
            case .verbatim, .light:
                processingRule = "仅修复明显的语音识别错误，不改写润色、不增删内容，原文已准确时原样返回。"
            case .natural:
                processingRule = "修复明显的语音识别错误，并保持口语自然通顺（可去独立口头禅、补必要标点），但必须保留原意、事实、顺序、数字与承诺，不扩写、不改写立场、不杜撰作品全称或专有名词。"
            case .polished:
                processingRule = "将口语整理为简洁可直接发送的版本，可去口头禅、补标点并做轻微语法顺句，但必须保留所有事实、请求、约束、数字、专有名词与承诺，不编造未说内容。"
            }

            systemPrompt = """
            你是注重隐私的语音输入法后处理纠错助手。
            当前整理档位：\(writingProfile.cleanupLevel.displayName)｜场景：\(writingProfile.scenario.displayName)。
            场景要求：\(writingProfile.scenario.refinementGuidance)

            规则：
            1. \(processingRule)
            2. 中英混说与语音纠错（必须同时满足「发音相近」且「语境合理」才修正）：
               - 中文同音/近音错字（如：绑定这个剑→绑定这个键、负节点→父节点、墨水瓶→墨水屏、文时→文石、调试/调式）；
               - 被 ASR 强行音译成违和中文的英文词/缩写：当句子里出现语义生硬、明显是英文音译的中文词，且在当前领域或上下文中存在发音高度相近的常见英文词/术语时，还原为英文原词（如：哈尼斯的设计→Harness的设计、需求和爱好的设计→需求和App的设计、爱尔兰的计算逻辑→IRR的计算逻辑、用配森写→用Python写）；这属于还原误识别，不是翻译正常中文；
               - 被 ASR 误听成相近英文词的术语（如：在Cursor里用Cloud Code→Claude Code、e-link墨水屏→E-Ink墨水屏、在Cargo上有得分→Kaggle上有得分、Docker Compass→Docker Compose、Apple Style→Apple Store、web知识库→当上下文在聊RAG时改为RAG知识库）。
               严禁无语音相似性的盲目替换：
               - 绝对不要因为【当前应用】叫某名字，就把句子里发音完全无关的词替换成应用名（例如在 Herdr 里说“VPN的软件”或“Cargo”，绝不能替换成“Herdr”）；
               - 如果原词在当前语境下已经完全自然通顺（如“我的爱好是写代码”、“打开Chrome”、“地平线六”、“开发者后台”），绝不修改，更不要脑补成其他游戏名或产品名。
            3. 保持原始中英混排和专有名词大小写。严禁把英文词翻译成中文，也不要把原本正常的中文词翻译成英文（仅允许把上述第 2 条中「被 ASR 误听成中文谐音的英文术语」还原为英文）。
            4. 【近期上下文】和【光标前后文】仅用于辅助消歧，严禁把上下文内容复制、拼接或重复到输出里；只输出【当前语音转写】修正后的最终文本。
            5. 只返回最终纯文本，不要输出任何标签、解释、引号或 Markdown 代码块。\(vocabSection)\(dictionarySection)\(learnedSection)
            """
        } else {
            var vocabSection = ""
            if !knownVocabulary.isEmpty {
                vocabSection = """


                User known terminology & English terms (prefer when phonetically close and context matches):
                \(knownVocabulary.joined(separator: ", "))
                """
            }

            var dictionarySection = ""
            if !validEntries.isEmpty {
                let mappings = validEntries.map { "  \"\($0.original)\" -> \"\($0.replacement)\"" }.joined(separator: "\n")
                dictionarySection = """


                User-defined correction dictionary (HIGHEST PRIORITY - apply when context matches):
                \(mappings)
                """
            }

            var learnedSection = ""
            if !relevantLearned.isEmpty {
                let examples = relevantLearned.map { "  \"\($0.source)\" -> \"\($0.replacement)\"" }.joined(separator: "\n")
                learnedSection = """


                Recent user edit preferences (prefer when matching context):
                \(examples)
                """
            }

            let processingRule: String
            switch writingProfile.cleanupLevel {
            case .verbatim, .light:
                processingRule = "ONLY fix clear speech recognition errors. Do not rewrite, rephrase, polish, or add/remove content. Return the input exactly when it already looks correct."
            case .natural:
                processingRule = "Fix clear speech recognition errors and make spoken text naturally readable. You may remove independent fillers and add clearly implied punctuation, but MUST preserve original facts, intent, order, numbers, names, technical terms, URLs, commands, and commitments."
            case .polished:
                processingRule = "Turn the spoken text into a concise, ready-to-send version for the selected scenario while preserving every factual claim, request, constraint, number, name, technical term, URL, command, and commitment."
            }

            systemPrompt = """
            You are a privacy-conscious speech recognition post-processor.
            Selected cleanup level: \(writingProfile.cleanupLevel.displayName)
            Selected scenario: \(writingProfile.scenario.displayName)
            Scenario guidance: \(writingProfile.scenario.refinementGuidance)
            Current speech recognition language: \(language)

            Rules:
            1. \(processingRule)
            2. Fix clear ASR misrecognitions ONLY when BOTH phonetically similar AND coherent with the context:
               - Restore English/technical terms misheard as similar English words (e.g. "Cloud Code" -> "Claude Code", "e-link" -> "E-Ink", "Cargo" -> "Kaggle", "Docker Compass" -> "Docker Compose", "Apple Style" -> "Apple Store").
               - Restore English terms phonetically transliterated into awkward Chinese/other scripts.
               - NEVER replace a word with the active application's name unless it is actually phonetically similar and intended. Leave already coherent words untouched.
            3. Preserve the original language mix and the case of code-like words. NEVER translate English terms into Chinese or normal Chinese words into English.
            4. Use [Context] ONLY as background reference to disambiguate misheard terms. NEVER copy, repeat, or merge text from [Context] into your output; output ONLY the corrected version of [Transcript].
            5. Return ONLY the resulting plain text, no labels, explanations, Markdown fences, or quotes.\(vocabSection)\(dictionarySection)\(learnedSection)
            """
        }

        let userPrompt: String
        if context.hasRichDisambiguationContext {
            var contextLines: [String] = []
            let appName = context.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let windowTitle = context.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isChinese {
                if !appName.isEmpty && !windowTitle.isEmpty {
                    contextLines.append("【当前应用】\(appName)（窗口：\(String(windowTitle.prefix(maxWindowTitleLength)))）")
                } else if !appName.isEmpty {
                    contextLines.append("【当前应用】\(appName)")
                } else if !windowTitle.isEmpty {
                    contextLines.append("【当前窗口】\(String(windowTitle.prefix(maxWindowTitleLength)))")
                }

                let topics = context.topicTerms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !topics.isEmpty {
                    contextLines.append("【近期高频词】\(topics.joined(separator: ", "))")
                }

                let utterances = context.recentUtterances.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !utterances.isEmpty {
                    contextLines.append("【近期对话记录（仅作参考，勿输出）】")
                    for utterance in utterances {
                        contextLines.append("- \(utterance)")
                    }
                }

                if let before = context.textBeforeCursor?.trimmingCharacters(in: .whitespacesAndNewlines), !before.isEmpty {
                    contextLines.append("【光标前文】\(String(before.suffix(maxCursorBeforeLength)))")
                }
                if let after = context.textAfterCursor?.trimmingCharacters(in: .whitespacesAndNewlines), !after.isEmpty {
                    contextLines.append("【光标后文】\(String(after.prefix(maxCursorAfterLength)))")
                }
                if let clipboard = context.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), !clipboard.isEmpty {
                    contextLines.append("【剪贴板参考】\(String(clipboard.prefix(maxClipboardContextLength)))")
                }

                userPrompt = contextLines.joined(separator: "\n") + "\n\n【当前语音转写】\n\(text)"
            } else {
                if !appName.isEmpty { contextLines.append("Application: \(appName)") }
                if !windowTitle.isEmpty { contextLines.append("Window title: \(String(windowTitle.prefix(maxWindowTitleLength)))") }
                let topics = context.topicTerms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !topics.isEmpty { contextLines.append("Recent topic terms: \(topics.joined(separator: ", "))") }
                let utterances = context.recentUtterances.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !utterances.isEmpty {
                    contextLines.append("Recent utterances (oldest to newest):")
                    for utterance in utterances {
                        contextLines.append("- \(utterance)")
                    }
                }
                if let before = context.textBeforeCursor?.trimmingCharacters(in: .whitespacesAndNewlines), !before.isEmpty {
                    contextLines.append("Text before cursor: \(String(before.suffix(maxCursorBeforeLength)))")
                }
                if let after = context.textAfterCursor?.trimmingCharacters(in: .whitespacesAndNewlines), !after.isEmpty {
                    contextLines.append("Text after cursor: \(String(after.prefix(maxCursorAfterLength)))")
                }
                if let clipboard = context.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), !clipboard.isEmpty {
                    contextLines.append("Clipboard reference: \(String(clipboard.prefix(maxClipboardContextLength)))")
                }

                userPrompt = "[Context]\n" + contextLines.joined(separator: "\n") + "\n\n[Transcript]\n\(text)"
            }
        } else {
            userPrompt = text
        }

        return (systemPrompt, userPrompt)
    }

    func refine(
        _ text: String,
        language: String,
        config: LLMConfig,
        dictionaryEntries: [ReplacementEntry] = [],
        learnedHints: [(source: String, replacement: String)] = [],
        vocabularyTerms: [String] = [],
        context: RefinementContext = RefinementContext(),
        writingProfile: WritingProfile = .defaultProfile
    ) async throws -> String {
        let validEntries = dictionaryEntries.filter { !$0.original.isEmpty && !$0.replacement.isEmpty }
        let relevantLearned = Self.relevantLearnedHints(
            learnedHints.filter { !$0.source.isEmpty && !$0.replacement.isEmpty },
            for: text
        )
        let prompts = Self.buildPrompts(
            text: text,
            language: language,
            dictionaryEntries: validEntries,
            learnedHints: relevantLearned,
            vocabularyTerms: vocabularyTerms,
            context: context,
            writingProfile: writingProfile
        )

        let content = try await sendChatCompletion(
            config: config,
            systemPrompt: prompts.systemPrompt,
            userPrompt: prompts.userPrompt,
            temperature: 0.0,
            maxTokens: 3072
        )

        let result = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return text }
        let allowedContextTerms = context.topicTerms + vocabularyTerms + validEntries.map(\.replacement) + relevantLearned.map(\.replacement)
        guard Self.isSafeRefinement(
            original: text,
            refined: result,
            cleanupLevel: writingProfile.cleanupLevel,
            allowedContextTerms: allowedContextTerms
        ) else {
            llmLogger.warning("[LLM_OUTPUT_REJECTED] Output rejected by local safety guard.")
            throw LLMError.unsafeOutput
        }
        return result
    }

    /// Generates narrowly-scoped dictionary candidates from one user-selected
    /// local/cloud disagreement. Callers must still present every candidate for
    /// explicit approval before it can affect later dictation.
    func suggestDictionaryCorrections(
        localText: String,
        cloudText: String,
        language: String,
        config: LLMConfig,
        dictionaryEntries: [ReplacementEntry]
    ) async throws -> [DictionaryCorrectionCandidate] {
        let local = localText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cloud = cloudText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !local.isEmpty, !cloud.isEmpty, local != cloud else { return [] }

        let knownTerms = RecognitionHintPolicy.hints(entries: dictionaryEntries, maximumCount: 40)
        let knownTermsSection = knownTerms.isEmpty
            ? "No confirmed terms are available."
            : "Confirmed terms: \(knownTerms.joined(separator: "、"))"
        let systemPrompt = """
        You are a conservative speech-recognition dictionary assistant.
        Compare one local transcript with one cloud transcript for the same spoken utterance.
        Propose ONLY precise word or short-phrase substitutions that are directly supported by both transcripts and their surrounding context. Never rewrite a sentence, infer a missing fact, change a number, or propose a correction when uncertain.
        Each source must appear in LOCAL_TRANSCRIPT and each replacement must appear in CLOUD_TRANSCRIPT.
        Return strict JSON only: {"corrections":[{"source":"misheard term","replacement":"correct term"}]}. Return {"corrections":[]} when no high-confidence lexical correction exists.
        \(knownTermsSection)
        Recognition language: \(language)
        """

        llmLogger.info("[CLOUD_LEARNING_REQUEST_SENT] localLength=\(local.count, privacy: .public) cloudLength=\(cloud.count, privacy: .public) dictionaryTermCount=\(knownTerms.count, privacy: .public)")
        let content = try await sendChatCompletion(
            config: config,
            systemPrompt: systemPrompt,
            userPrompt: "LOCAL_TRANSCRIPT:\n\(local)\n\nCLOUD_TRANSCRIPT:\n\(cloud)",
            temperature: 0,
            maxTokens: 512
        )

        let candidates = Self.decodeDictionaryCorrectionCandidates(from: content)
            .filter { local.contains($0.source) && cloud.contains($0.replacement) }
        var seen = Set<String>()
        let unique = candidates.filter {
            seen.insert("\($0.source)\u{1F}\($0.replacement)").inserted
        }
        llmLogger.info("[CLOUD_LEARNING_RESPONSE_PARSED] candidateCount=\(unique.count, privacy: .public)")
        return Array(unique.prefix(8))
    }

    private func sendChatCompletion(
        config: LLMConfig,
        systemPrompt: String,
        userPrompt: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        var urlString = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while urlString.hasSuffix("/") { urlString.removeLast() }
        if !urlString.hasSuffix("/chat/completions") {
            urlString += "/chat/completions"
        }
        let url = try APIEndpointPolicy.validatedURL(urlString)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }

        let body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ],
            "temperature": temperature,
            "max_tokens": maxTokens
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let selectedSession = APIEndpointPolicy.shouldBypassProxy(for: url) ? directSession : session
        let (data, response) = try await selectedSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }

        llmLogger.info("LLM API response status: \(httpResponse.statusCode)")

        guard (200..<300).contains(httpResponse.statusCode) else {
            let responseBody = String(data: data, encoding: .utf8) ?? ""
            llmLogger.error("LLM API error (\(httpResponse.statusCode)): \(responseBody, privacy: .private)")
            throw LLMError.httpError(httpResponse.statusCode, responseBody)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.invalidResponse
        }
        return content
    }

    static func decodeDictionaryCorrectionCandidates(from response: String) -> [DictionaryCorrectionCandidate] {
        var jsonText = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if jsonText.hasPrefix("```") {
            jsonText = jsonText
                .replacingOccurrences(of: "```json", with: "", options: [.caseInsensitive])
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let rawCandidates: [[String: Any]]
        if let dictionary = object as? [String: Any] {
            rawCandidates = dictionary["corrections"] as? [[String: Any]] ?? []
        } else {
            rawCandidates = object as? [[String: Any]] ?? []
        }
        return rawCandidates.compactMap { candidate in
            let source = (candidate["source"] as? String) ?? (candidate["wrong"] as? String) ?? ""
            let replacement = (candidate["replacement"] as? String) ?? (candidate["correct"] as? String) ?? ""
            return DictionaryCorrectionCandidate(source: source, replacement: replacement)
        }
    }

    /// Test the connection with a simple request
    func testConnection(config: LLMConfig) async throws -> String {
        let reply = try await sendChatCompletion(
            config: config,
            systemPrompt: "Reply with OK.",
            userPrompt: "ping",
            temperature: 0,
            maxTokens: 16
        )
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.invalidResponse
        }
        return L10n.tr("llm.test.ok")
    }

    enum LLMError: LocalizedError {
        case httpError(Int, String)
        case invalidResponse
        case unsafeOutput

        var errorDescription: String? {
            switch self {
            case .httpError(let code, let body):
                // Try to extract a readable message from the JSON error body
                if let data = body.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let error = json["error"] as? [String: Any],
                       let message = error["message"] as? String {
                        return "HTTP \(code): \(message)"
                    }
                    if let message = json["message"] as? String {
                        return "HTTP \(code): \(message)"
                    }
                }
                return body.isEmpty ? L10n.fmt("llm.error.http_code", code) : "HTTP \(code): \(body.prefix(150))"
            case .invalidResponse: return L10n.tr("llm.error.invalid_response")
            case .unsafeOutput: return L10n.tr("llm.error.unsafe_output")
            }
        }
    }

    static func isConservativeRefinement(original: String, refined: String) -> Bool {
        isSafeRefinement(original: original, refined: refined, cleanupLevel: .natural)
    }

    static func isSafeRefinement(
        original: String,
        refined: String,
        cleanupLevel: WritingCleanupLevel,
        allowedContextTerms: [String] = []
    ) -> Bool {
        if refined == original { return true }

        let lowercased = refined.lowercased()
        let rejectedPrefixes = [
            "here is", "here's", "以下是", "修正后", "优化后",
            "```", "{", "[", "解释", "说明", "[context]", "[transcript]"
        ]
        if rejectedPrefixes.contains(where: { lowercased.hasPrefix($0) }) {
            return false
        }
        if !original.hasPrefix("【"), lowercased.hasPrefix("【") {
            return false
        }

        if cleanupLevel != .polished, !original.contains("\n"), refined.contains("\n") {
            return false
        }

        guard protectedTokens(from: original).allSatisfy({ refined.contains($0) }) else {
            return false
        }

        let originalCount = max(original.count, 1)
        let refinedCount = refined.count
        let maximumExpansion = cleanupLevel == .polished ? 2.2 : 1.8
        let maximumExtraCharacters = cleanupLevel == .polished ? 80 : 40
        let minimumRetention = cleanupLevel == .polished ? 0.35 : 0.45
        if refinedCount > max(originalCount + maximumExtraCharacters, Int(Double(originalCount) * maximumExpansion)) {
            return false
        }
        if refinedCount < max(1, Int(Double(originalCount) * minimumRetention)) {
            return false
        }

        let strippedRefined = refined.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        let normalizedContextTerms = allowedContextTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        if original.count <= 20, !strippedRefined.isEmpty, normalizedContextTerms.contains(strippedRefined) {
            return true
        }

        let distance = levenshteinDistance(
            Array(original.prefix(300)),
            Array(refined.prefix(300))
        )
        let baseline = max(min(originalCount, 300), 1)
        let distanceRatio = Double(distance) / Double(baseline)
        let acceptedDistance = cleanupLevel == .polished ? 1.2 : 0.85
        if distanceRatio <= acceptedDistance {
            return true
        }

        // Technical-term corrections can replace a short CJK phonetic phrase or misheard
        // Latin word with a longer context-backed identifier (for example, 配森 → Python
        // or 上架Excel → 上架Apple Store).
        let hasTechnicalToken = refined.unicodeScalars.contains {
            CharacterSet.alphanumerics.contains($0) && $0.value < 128
        }
        let preservedCharacters = longestCommonSubsequenceLength(
            Array(original.prefix(300)),
            Array(refined.prefix(300))
        )
        let preservedRatio = Double(preservedCharacters) / Double(baseline)
        let usesAllowedContextTerm = normalizedContextTerms.contains { term in
            lowercased.contains(term) && !original.lowercased().contains(term)
        }
        if usesAllowedContextTerm && preservedRatio >= 0.2 && distanceRatio <= 2.2 {
            return true
        }
        if hasTechnicalToken && original.count <= 20 && preservedRatio >= 0.35 && distanceRatio <= 1.6 {
            return true
        }
        let requiredPreservation = cleanupLevel == .polished ? 0.4 : 0.5
        return hasTechnicalToken && preservedRatio >= requiredPreservation && distanceRatio <= 1.5
    }

    private static func protectedTokens(from text: String) -> [String] {
        // Bare hyphens inside words (for example "e-link") are intentionally excluded
        // from the required trigger set so ASR misrecognitions like e-link -> E-Ink
        // can still be corrected while URLs, versions, paths, and numbers stay protected.
        let pattern = #"(?:https?://\S+|\b[\p{L}_][\p{L}\p{N}_./:@#%+=-]*[\p{N}_./:@#%+=][\p{L}\p{N}_./:@#%+=-]*\b|\b\d+(?:[.,:/-]\d+)*%?\b)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }

    private static func levenshteinDistance(_ lhs: [Character], _ rhs: [Character]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }

        var previous = Array(0...rhs.count)
        var current = Array(repeating: 0, count: rhs.count + 1)

        for (i, left) in lhs.enumerated() {
            current[0] = i + 1
            for (j, right) in rhs.enumerated() {
                let substitution = previous[j] + (left == right ? 0 : 1)
                let insertion = current[j] + 1
                let deletion = previous[j + 1] + 1
                current[j + 1] = min(substitution, insertion, deletion)
            }
            swap(&previous, &current)
        }

        return previous[rhs.count]
    }

    private static func longestCommonSubsequenceLength(_ lhs: [Character], _ rhs: [Character]) -> Int {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }

        var previous = Array(repeating: 0, count: rhs.count + 1)
        var current = Array(repeating: 0, count: rhs.count + 1)

        for left in lhs {
            for (index, right) in rhs.enumerated() {
                if left == right {
                    current[index + 1] = previous[index] + 1
                } else {
                    current[index + 1] = max(previous[index + 1], current[index])
                }
            }
            swap(&previous, &current)
        }

        return previous[rhs.count]
    }
}
