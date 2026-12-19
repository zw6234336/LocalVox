import AppKit
import AVFoundation
import XCTest
@testable import VoiceInput

final class VoiceInputCoreTests: XCTestCase {

    func testEndpointPolicyAllowsHTTPSAndPrivateHTTP() {
        XCTAssertTrue(APIEndpointPolicy.isAllowed("https://api.example.com/v1"))
        XCTAssertTrue(APIEndpointPolicy.isAllowed("http://localhost:8080/v1"))
        XCTAssertTrue(APIEndpointPolicy.isAllowed("http://192.168.1.20:8080/v1"))
        XCTAssertTrue(APIEndpointPolicy.isAllowed("http://10.0.0.8/v1"))
        XCTAssertTrue(APIEndpointPolicy.isAllowed("http://100.64.0.1:8000/v1/audio/transcriptions"))
    }

    func testEndpointPolicyRejectsPublicHTTPAndInvalidURLs() {
        XCTAssertFalse(APIEndpointPolicy.isAllowed("http://api.example.com/v1"))
        XCTAssertFalse(APIEndpointPolicy.isAllowed("ftp://localhost/file"))
        XCTAssertFalse(APIEndpointPolicy.isAllowed("not a url"))
        XCTAssertFalse(APIEndpointPolicy.isAllowed("https:///missing-host"))
    }

    func testSenseVoiceProviderAllowsAnonymousSelfHostedEndpoint() {
        XCTAssertTrue(ASRProvider.senseVoice.allowsEmptyAPIKey)
        XCTAssertFalse(ASRProvider.custom.allowsEmptyAPIKey)
        XCTAssertEqual(
            ASRProvider.senseVoice.defaultBaseURL,
            "http://100.64.0.1:8000/v1/audio/transcriptions"
        )
        XCTAssertEqual(ASRProvider.senseVoice.defaultModel, "sensevoice")
    }

    func testCohereTranscribeProviderAllowsAnonymousLocalhostEndpoint() throws {
        XCTAssertTrue(ASRProvider.cohereTranscribe.allowsEmptyAPIKey)
        XCTAssertEqual(
            ASRProvider.cohereTranscribe.defaultBaseURL,
            "http://127.0.0.1:8000/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            ASRProvider.cohereTranscribe.defaultModel,
            "CohereLabs/cohere-transcribe-2.0"
        )
        XCTAssertTrue(APIEndpointPolicy.isAllowed(ASRProvider.cohereTranscribe.defaultBaseURL))
        XCTAssertTrue(
            APIEndpointPolicy.shouldBypassProxy(
                for: try XCTUnwrap(URL(string: ASRProvider.cohereTranscribe.defaultBaseURL))
            )
        )
    }

    func testDefaultASRConfigUsesLocalCohereTranscribeWithoutAPIKey() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = try XCTUnwrap(ASRConfig.load(defaults: defaults, keychainLoader: { _ in nil }))
        XCTAssertEqual(config.provider, .cohereTranscribe)
        XCTAssertEqual(config.baseURL, "http://127.0.0.1:8000/v1/audio/transcriptions")
        XCTAssertEqual(config.model, "CohereLabs/cohere-transcribe-2.0")
        XCTAssertEqual(config.apiKey, "")
    }

    func testSpeechPrivacyPolicySkipsAppleSpeechOnlyWhenConfiguredAndExternalPrimary() {
        XCTAssertFalse(
            SpeechPrivacyPolicy.shouldStartAppleSpeech(
                isExternalPrimaryMode: true,
                hasExternalASRConfig: true,
                disableAppleSpeechPreview: true
            )
        )
        XCTAssertTrue(
            SpeechPrivacyPolicy.shouldStartAppleSpeech(
                isExternalPrimaryMode: false,
                hasExternalASRConfig: true,
                disableAppleSpeechPreview: true
            )
        )
        XCTAssertTrue(
            SpeechPrivacyPolicy.shouldStartAppleSpeech(
                isExternalPrimaryMode: true,
                hasExternalASRConfig: false,
                disableAppleSpeechPreview: true
            )
        )
        XCTAssertTrue(
            SpeechPrivacyPolicy.shouldStartAppleSpeech(
                isExternalPrimaryMode: true,
                hasExternalASRConfig: true,
                disableAppleSpeechPreview: false
            )
        )
    }

    func testASRProxyRoutingKeepsPrivateEndpointsDirectAndPublicProvidersOnSystemRoute() throws {
        for endpoint in [
            "http://100.64.0.1:8000/v1/audio/transcriptions",
            "http://192.168.1.20:8000/v1", "https://10.0.0.8/v1",
            "http://localhost:8000/v1", "http://spark.local:8000/v1",
            "http://[::1]:8000/v1", "http://[fd12::1]:8000/v1"
        ] {
            XCTAssertTrue(APIEndpointPolicy.shouldBypassProxy(for: try XCTUnwrap(URL(string: endpoint))), endpoint)
        }
        for endpoint in [
            "https://api.openai.com/v1", "https://fc.example.com/v1",
            "https://fd.example.com/v1", "https://100.63.255.255/v1",
            "https://100.128.0.1/v1", "https://[2606:4700::1111]/v1"
        ] {
            XCTAssertFalse(APIEndpointPolicy.shouldBypassProxy(for: try XCTUnwrap(URL(string: endpoint))), endpoint)
        }
        XCTAssertFalse(APIEndpointPolicy.isAllowed("http://fc.example.com/v1"))
        XCTAssertFalse(APIEndpointPolicy.isAllowed("http://fd.example.com/v1"))
    }

    func testReplacementEngineSkipsEmptyRulesAndAppliesLongestMatch() {
        let entries = [
            ReplacementEntry(original: "", replacement: "ignored"),
            ReplacementEntry(original: "配", replacement: "错误短词"),
            ReplacementEntry(original: "配森", replacement: "Python"),
            ReplacementEntry(original: "杰森", replacement: "JSON")
        ]

        XCTAssertEqual(
            ReplacementEngine.apply(entries: entries, to: "用配森处理杰森"),
            "用Python处理JSON"
        )
    }

    func testReplacementEngineDoesNotCascadeReplacementOutput() {
        let entries = [
            ReplacementEntry(original: "配森", replacement: "Python"),
            ReplacementEntry(original: "Python", replacement: "Python 语言")
        ]

        XCTAssertEqual(
            ReplacementEngine.apply(entries: entries, to: "学习配森和Python"),
            "学习Python和Python 语言"
        )
    }

    func testReplacementEngineBuildsBoundedUniqueSpeechContext() {
        let entries = [
            ReplacementEntry(original: " 配森 ", replacement: "Python"),
            ReplacementEntry(original: "杰森", replacement: "Python"),
            ReplacementEntry(original: "", replacement: "忽略"),
            ReplacementEntry(
                original: String(repeating: "长", count: 65),
                replacement: String(repeating: "超", count: 65)
            )
        ]

        XCTAssertEqual(
            ReplacementEngine.contextualStrings(entries: entries, maximumCount: 10, maximumLength: 64),
            ["Python"]
        )
        XCTAssertEqual(
            ReplacementEngine.contextualStrings(entries: entries, maximumCount: 2, maximumLength: 64),
            ["Python"]
        )
    }

    func testRecognitionHintsUseOnlyConfirmedCorrectTermsAndBuildPrompt() {
        let entries = [
            ReplacementEntry(original: "配森", replacement: "Python"),
            ReplacementEntry(original: "杰森", replacement: "JSON"),
            ReplacementEntry(original: "派森", replacement: "Python")
        ]

        let hints = RecognitionHintPolicy.hints(entries: entries)
        XCTAssertEqual(hints, ["Python", "JSON"])
        XCTAssertFalse(hints.contains("配森"))
        XCTAssertEqual(RecognitionHintPolicy.prompt(from: hints), "重要术语：Python、JSON")
    }

    func testCloudLearningSuggestionRemainsPendingAndPreservesOrigin() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CorrectionLearningStore(defaults: defaults)
        let candidate = try XCTUnwrap(DictionaryCorrectionCandidate(source: "配森", replacement: "Python"))

        XCTAssertEqual(
            store.propose(candidates: [candidate], origin: .cloudReview, existingDictionary: []),
            1
        )
        let suggestion = try XCTUnwrap(store.suggestions.first)
        XCTAssertEqual(suggestion.source, "配森")
        XCTAssertEqual(suggestion.replacement, "Python")
        XCTAssertEqual(suggestion.origin, .cloudReview)
        XCTAssertEqual(store.accept(id: suggestion.id), suggestion)
    }

    func testCloudLearningDecoderRejectsNonJSONAndFiltersInvalidCandidates() throws {
        let json = """
        {"corrections":[
          {"source":"配森","replacement":"Python"},
          {"source":"a","replacement":"b"},
          {"source":"杰森","replacement":"JSON"}
        ]}
        """

        let python = try XCTUnwrap(DictionaryCorrectionCandidate(source: "配森", replacement: "Python"))
        let jsonTerm = try XCTUnwrap(DictionaryCorrectionCandidate(source: "杰森", replacement: "JSON"))
        XCTAssertEqual(
            LLMRefiner.decodeDictionaryCorrectionCandidates(from: json),
            [python, jsonTerm]
        )
        XCTAssertTrue(LLMRefiner.decodeDictionaryCorrectionCandidates(from: "not-json").isEmpty)
    }

    func testTextInjectionStrategyStorePersistsPerApplicationAndCanReset() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = TextInjectionStrategyStore(defaults: defaults)

        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        XCTAssertNil(store.preferredStrategy(for: "com.example.editor"))
        store.remember(.pasteboard, for: "com.example.editor")
        store.remember(.accessibility, for: "com.example.browser")

        XCTAssertEqual(store.preferredStrategy(for: "com.example.editor"), .pasteboard)
        XCTAssertEqual(store.preferredStrategy(for: "com.example.browser"), .accessibility)
        XCTAssertNil(store.preferredStrategy(for: ""))

        store.resetAll()
        XCTAssertNil(store.preferredStrategy(for: "com.example.editor"))
        XCTAssertNil(store.preferredStrategy(for: "com.example.browser"))
    }

    func testAutomaticTextInjectionDefaultsToPasteboard() {
        XCTAssertEqual(TextInjectionStrategy.automaticDefault, .pasteboard)
    }

    func testTranscriptionSelectorRejectsRunawayCloudRepetition() {
        XCTAssertEqual(
            TranscriptionSelector.choose(
                cloud: "谢谢谢谢谢谢谢谢谢谢",
                apple: "今天讨论一下项目进度",
                audioDuration: 2
            ),
            "今天讨论一下项目进度"
        )
    }

    func testTranscriptionSelectorKeepsNormalCloudCandidate() {
        XCTAssertEqual(
            TranscriptionSelector.choose(
                cloud: "今天讨论一下项目进度。",
                apple: "今天讨论项目进度",
                audioDuration: 2
            ),
            "今天讨论一下项目进度。"
        )
    }

    func testCloudValidationIgnoresPunctuationButFlagsDifferentDigits() {
        XCTAssertEqual(
            CloudValidationPolicy.status(local: "订单号 123-45。", cloud: "订单号12345"),
            .verified
        )
        XCTAssertEqual(
            CloudValidationPolicy.status(local: "订单号 12345", cloud: "订单号 12346"),
            .differs
        )
        XCTAssertEqual(
            CloudValidationPolicy.status(local: "", cloud: "订单号 12345"),
            .unavailable
        )
    }

    func testAudioUploadPolicyOnlyCompressesLargeFiles() {
        XCTAssertFalse(AudioUploadPolicy.shouldCompress(fileByteCount: AudioUploadPolicy.directUploadByteLimit))
        XCTAssertTrue(AudioUploadPolicy.shouldCompress(fileByteCount: AudioUploadPolicy.directUploadByteLimit + 1))
    }

    func testCloudDeadlineAdaptsToDurationAndRecentLatency() {
        let shortDeadline = CloudDeadlinePolicy.deadlineSeconds(audioDuration: 2, recentLatency: nil)
        let longDeadline = CloudDeadlinePolicy.deadlineSeconds(audioDuration: 20, recentLatency: nil)
        let learnedDeadline = CloudDeadlinePolicy.deadlineSeconds(audioDuration: 2, recentLatency: 2.5)

        XCTAssertGreaterThan(longDeadline, shortDeadline)
        XCTAssertGreaterThan(learnedDeadline, shortDeadline)
        XCTAssertLessThanOrEqual(learnedDeadline, 4)
    }

    func testRecordingTriggerPersistsDefaultAndCustomKeys() throws {
        XCTAssertEqual(KeyMonitor.Trigger.defaultTrigger.rawValue, "function")
        XCTAssertEqual(KeyMonitor.Trigger(rawValue: "function"), .defaultTrigger)
        XCTAssertEqual(KeyMonitor.Trigger(rawValue: "rightOption")?.rawValue, "rightOption")

        let customTrigger = try XCTUnwrap(KeyMonitor.Trigger(rawValue: "key:97"))
        XCTAssertEqual(customTrigger.rawValue, "key:97")
        XCTAssertEqual(customTrigger.displayName, "F6")
        XCTAssertNotEqual(customTrigger, .defaultTrigger)
        XCTAssertNil(KeyMonitor.Trigger(rawValue: "key:-1"))
    }

    func testAudioCacheKeepsOnlyLatestFailedRecordingForManualRetry() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceInputCoreTests-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = root.appendingPathComponent("cache", isDirectory: true)
        let sourceOne = root.appendingPathComponent("first.wav")
        let sourceTwo = root.appendingPathComponent("second.m4a")
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let cache = AudioCacheManager(cacheURL: cacheURL, defaults: defaults, retention: 60)

        defer {
            cache.discardLatestRetryableAudio()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: sourceOne)
        try Data("second".utf8).write(to: sourceTwo)

        let retainedFirst = await cache.retainForManualRetry(from: sourceOne)
        XCTAssertTrue(retainedFirst)
        let firstCachedURL = try XCTUnwrap(cache.latestRetryableAudioURL())
        XCTAssertEqual(try Data(contentsOf: firstCachedURL), Data("first".utf8))

        let retainedSecond = await cache.retainForManualRetry(from: sourceTwo)
        XCTAssertTrue(retainedSecond)
        let secondCachedURL = try XCTUnwrap(cache.latestRetryableAudioURL())
        XCTAssertEqual(secondCachedURL.pathExtension, "m4a")
        XCTAssertEqual(try Data(contentsOf: secondCachedURL), Data("second".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstCachedURL.path))

        cache.discardLatestRetryableAudio()
        XCTAssertFalse(cache.hasRetryableAudio())
    }

    func testAudioCacheExpiresRetryRecording() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceInputCoreTests-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = root.appendingPathComponent("failed.wav")
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let cache = AudioCacheManager(cacheURL: root.appendingPathComponent("cache"), defaults: defaults, retention: -1)

        defer {
            cache.discardLatestRetryableAudio()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("failed".utf8).write(to: sourceURL)
        let retained = await cache.retainForManualRetry(from: sourceURL)
        XCTAssertTrue(retained)
        XCTAssertNil(cache.latestRetryableAudioURL())
    }

    func testConservativeLLMValidationRejectsLargeRewrite() {
        XCTAssertTrue(
            LLMRefiner.isConservativeRefinement(
                original: "我们用配森处理杰森",
                refined: "我们用 Python 处理 JSON"
            )
        )

        XCTAssertFalse(
            LLMRefiner.isConservativeRefinement(
                original: "今天开会",
                refined: "以下是润色后的完整会议纪要：今天我们讨论了多个重要项目，并确定了详细的后续计划。"
            )
        )
    }

    func testInjectionResultsRemainDistinctForSessionHandling() {
        XCTAssertNotEqual(TextInjector.InjectionResult.cancelled, .success)
        XCTAssertNotEqual(TextInjector.InjectionResult.targetChanged, .permissionDenied)
    }

    func testWritingProfilePersistsAndFallsBackToNaturalGeneral() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(WritingProfile.load(defaults: defaults), .defaultProfile)

        let expected = WritingProfile(cleanupLevel: .polished, scenario: .aiPrompt)
        expected.save(defaults: defaults)
        XCTAssertEqual(WritingProfile.load(defaults: defaults), expected)
    }

    func testWritingProcessorKeepsVerbatimTextAndCleansOnlyIndependentFillers() {
        let input = "嗯， 这个需求啊，需要在下周一发布。"
        let verbatim = WritingProcessor.process(
            dictionaryText: input,
            profile: WritingProfile(cleanupLevel: .verbatim, scenario: .general)
        )
        let light = WritingProcessor.process(
            dictionaryText: input,
            profile: WritingProfile(cleanupLevel: .light, scenario: .general)
        )
        let natural = WritingProcessor.process(
            dictionaryText: input,
            profile: WritingProfile(cleanupLevel: .natural, scenario: .workMessage)
        )

        XCTAssertEqual(verbatim.text, input)
        XCTAssertEqual(light.text, "这个需求啊，需要在下周一发布。")
        XCTAssertFalse(light.shouldAttemptLLMRefinement)
        XCTAssertTrue(natural.shouldAttemptLLMRefinement)
    }

    func testTranscriptionRecordDecodesLegacyHistoryAndPreservesNewMetadata() throws {
        struct LegacyRecord: Codable {
            let id: UUID
            let timestamp: Date
            let rawText: String
            let finalText: String
            let language: String
        }

        let legacy = LegacyRecord(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            rawText: "原始文本",
            finalText: "最终文本",
            language: "zh-CN"
        )
        let decodedLegacy = try JSONDecoder().decode(TranscriptionRecord.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(decodedLegacy.dictionaryText, "最终文本")
        XCTAssertEqual(decodedLegacy.cleanupLevel, .natural)
        XCTAssertEqual(decodedLegacy.scenario, .general)
        XCTAssertEqual(decodedLegacy.deliveryStatus, .inserted)
        XCTAssertFalse(decodedLegacy.usedContext)
        XCTAssertTrue(decodedLegacy.stageDurations.isEmpty)
        XCTAssertNil(decodedLegacy.cloudValidationStatus)
        XCTAssertNil(decodedLegacy.cloudValidatedText)

        let record = TranscriptionRecord(
            rawText: "嗯，项目周五发布",
            dictionaryText: "项目周五发布",
            finalText: "项目将于周五发布。",
            language: "zh-CN",
            cleanupLevel: .polished,
            scenario: .workMessage,
            deliveryStatus: .copied,
            targetApplication: "飞书",
            usedContext: true,
            processingNote: "已按工作沟通场景整理。",
            failureDescription: "目标窗口已变化",
            hasRetryableAudio: true,
            stageDurations: ["injection_finished": 320],
            cloudValidationStatus: .differs,
            cloudValidatedText: "项目将在下周一发布。"
        )
        let decoded = try JSONDecoder().decode(TranscriptionRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
    }

    func testTextDiffShowsStableInsertionsAndRemovals() {
        XCTAssertEqual(
            TextDiff.make(before: "项目周五发布", after: "项目下周一发布"),
            [
                TextDiff.Segment(kind: .unchanged, text: "项目"),
                TextDiff.Segment(kind: .removed, text: "周五"),
                TextDiff.Segment(kind: .added, text: "下周一"),
                TextDiff.Segment(kind: .unchanged, text: "发布")
            ]
        )
    }

    func testContextPrivacyBlocksSensitiveAndUserBlockedApplications() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ContextPrivacyStore(defaults: defaults)
        let editor = ContextApplication(bundleIdentifier: "com.example.editor", localizedName: "Editor")
        let passwordManager = ContextApplication(bundleIdentifier: "com.agilebits.onepassword", localizedName: "1Password")

        XCTAssertTrue(store.allowsClipboardContext(for: editor))
        XCTAssertFalse(store.allowsClipboardContext(for: passwordManager))
        store.setBlocked(true, for: editor)
        XCTAssertFalse(store.allowsClipboardContext(for: editor))
        store.removeAllUserBlocks()
        XCTAssertTrue(store.allowsClipboardContext(for: editor))
    }

    func testVoiceSnippetStoreExpandsExactPhraseAndRejectsDuplicateTriggers() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = VoiceSnippetStore(defaults: defaults)

        try store.add(trigger: " 插入周报模板 ", content: "本周完成：\n下周计划：")
        XCTAssertEqual(
            store.expansion(for: "插入周报模板"),
            .expanded(try XCTUnwrap(store.snippets.first))
        )
        XCTAssertEqual(store.expansion(for: "请插入周报模板"), .noMatch)
        XCTAssertThrowsError(try store.add(trigger: "插入周报模板", content: "重复")) { error in
            XCTAssertEqual(error as? VoiceSnippetStoreError, .duplicateTrigger)
        }

        let exported = try store.exportData()
        let importedStore = VoiceSnippetStore(defaults: defaults)
        try importedStore.replaceFromImport(exported)
        XCTAssertEqual(importedStore.snippets, store.snippets)
    }

    func testPolishedLLMSafetyPreservesProtectedTokens() {
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "请在 https://example.com 的 v2.1 接口周五 18:00 前发布",
                refined: "请在 https://example.com 的 v2.1 接口于周五 18:00 前发布。",
                cleanupLevel: .polished
            )
        )
        XCTAssertFalse(
            LLMRefiner.isSafeRefinement(
                original: "请在 https://example.com 的 v2.1 接口周五 18:00 前发布",
                refined: "请在新接口下周发布。",
                cleanupLevel: .polished
            )
        )
    }

    func testCorrectionLearningStoresOnlyOptInReviewableSuggestions() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CorrectionLearningStore(defaults: defaults)

        store.observe(rawText: "我们用配森开发", finalText: "我们用Python开发", existingDictionary: [])
        XCTAssertTrue(store.suggestions.isEmpty)

        store.isEnabled = true
        store.observe(rawText: "我们用配森开发", finalText: "我们用Python开发", existingDictionary: [])
        let suggestion = try XCTUnwrap(store.suggestions.first)
        XCTAssertEqual(suggestion.source, "配森")
        XCTAssertEqual(suggestion.replacement, "Python")

        store.observe(
            rawText: "我们用配森开发",
            finalText: "我们用Python开发",
            existingDictionary: []
        )
        XCTAssertEqual(store.suggestions.first?.occurrences, 2)
        XCTAssertEqual(store.accept(id: suggestion.id)?.source, "配森")
        XCTAssertTrue(store.suggestions.isEmpty)
    }

    func testSelectionTransformsAreExplicitAndTextPreserving() {
        XCTAssertEqual(
            SelectionTransform.normalizeWhitespace.apply(to: "  第一项   内容\n\n\n第二项  "),
            "第一项 内容\n\n第二项"
        )
        XCTAssertEqual(
            SelectionTransform.markdownList.apply(to: "第一项\n- 第二项\n\n   \n第三项"),
            "- 第一项\n- 第二项\n- 第三项"
        )
    }

    func testTextDiffPreservesTrailingSingleCharUnchangedSuffix() {
        let segments = TextDiff.make(before: "我们看配森呢", after: "我们看Python呢")
        XCTAssertEqual(
            segments,
            [
                TextDiff.Segment(kind: .unchanged, text: "我们看"),
                TextDiff.Segment(kind: .removed, text: "配森"),
                TextDiff.Segment(kind: .added, text: "Python"),
                TextDiff.Segment(kind: .unchanged, text: "呢")
            ]
        )
    }

    func testCorrectionLearningStorePromotesExistingSuggestionOnRepeat() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CorrectionLearningStore(defaults: defaults)

        let first = try XCTUnwrap(DictionaryCorrectionCandidate(source: "配森", replacement: "Python"))
        let second = try XCTUnwrap(DictionaryCorrectionCandidate(source: "杰森", replacement: "JSON"))

        store.propose(candidates: [first], origin: .localRefinement, existingDictionary: [])
        store.propose(candidates: [second], origin: .localRefinement, existingDictionary: [])
        XCTAssertEqual(store.suggestions.first?.source, "杰森")

        store.propose(candidates: [first], origin: .localRefinement, existingDictionary: [])
        XCTAssertEqual(store.suggestions.first?.source, "配森")
        XCTAssertEqual(store.suggestions.first?.occurrences, 2)
    }

    func testVoiceSnippetStoreRejectsDuplicateUUIDsOnImport() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = VoiceSnippetStore(defaults: defaults)

        let sharedID = UUID()
        let payload = [
            VoiceSnippet(id: sharedID, trigger: "片段一", content: "内容一"),
            VoiceSnippet(id: sharedID, trigger: "片段二", content: "内容二")
        ]
        let data = try JSONEncoder().encode(payload)
        XCTAssertThrowsError(try store.replaceFromImport(data)) { error in
            XCTAssertEqual(error as? VoiceSnippetStoreError, .invalidImport)
        }
    }

    func testLLMConfigAllowsEmptyKeyOnlyForLocalEndpoints() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("http://127.0.0.1:11434/v1", forKey: "llmBaseURL")
        defaults.set("qwen3:4b", forKey: "llmModel")
        let localConfig = try XCTUnwrap(LLMConfig.load(defaults: defaults, keychainLoader: { _ in nil }))
        XCTAssertEqual(localConfig.apiKey, "")

        defaults.set("https://api.openai.com/v1", forKey: "llmBaseURL")
        XCTAssertNil(LLMConfig.load(defaults: defaults, keychainLoader: { _ in nil }))
    }

    func testLLMConfigDefaultsToLocalOfflineModelWhenUnsetAndReturnsNilWhenCleared() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultConfig = try XCTUnwrap(LLMConfig.load(defaults: defaults, keychainLoader: { _ in nil }))
        XCTAssertEqual(defaultConfig.baseURL, "http://127.0.0.1:8001/v1")
        XCTAssertEqual(defaultConfig.model, "mlx-community/Qwen3-4B-Instruct-2507-4bit")
        XCTAssertEqual(defaultConfig.apiKey, "")

        defaults.set("", forKey: "llmBaseURL")
        defaults.set("", forKey: "llmModel")
        XCTAssertNil(LLMConfig.load(defaults: defaults, keychainLoader: { _ in nil }))
    }

    func testNormalizedLanguageCodeExtractsISOCodes() {
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "zh-CN"), "zh")
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "zh_TW"), "zh")
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "en-US"), "en")
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "ja-JP"), "ja")
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "ko-KR"), "ko")
        XCTAssertEqual(ASRService.normalizedLanguageCode(from: "auto"), "auto")
        XCTAssertNil(ASRService.normalizedLanguageCode(from: ""))
        XCTAssertNil(ASRService.normalizedLanguageCode(from: nil))
    }

    func testContextualCandidatesExpandSingleCharacterHomophoneWithPrefixContext() {
        let homophoneCandidates = CorrectionSuggestionEngine.contextualCandidates(
            before: "我当前绑定的这个剑",
            after: "我当前绑定的这个键"
        )
        XCTAssertEqual(homophoneCandidates.count, 1)
        XCTAssertEqual(homophoneCandidates.first?.source, "这个剑")
        XCTAssertEqual(homophoneCandidates.first?.replacement, "这个键")

        let phraseCandidates = CorrectionSuggestionEngine.contextualCandidates(
            before: "我们用配森开发",
            after: "我们用Python开发"
        )
        XCTAssertEqual(phraseCandidates.count, 1)
        XCTAssertEqual(phraseCandidates.first?.source, "配森")
        XCTAssertEqual(phraseCandidates.first?.replacement, "Python")
    }

    func testPostEditObservationAutoPromotesAfterThresholdAndRespectsDismissal() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let learningStore = CorrectionLearningStore(defaults: defaults)
        let dictionary = ReplacementDictionary(defaults: defaults)

        let first = learningStore.recordPostEditObservation(
            injectedText: "我当前绑定的这个剑",
            editedText: "我当前绑定的这个键",
            dictionary: dictionary
        )
        XCTAssertEqual(first.proposed, 1)
        XCTAssertTrue(first.promoted.isEmpty)
        XCTAssertEqual(learningStore.softCorrectionHints.first?.source, "这个剑")
        XCTAssertEqual(learningStore.softCorrectionHints.first?.replacement, "这个键")

        let second = learningStore.recordPostEditObservation(
            injectedText: "顺便测一下这个剑",
            editedText: "顺便测一下这个键",
            dictionary: dictionary
        )
        XCTAssertEqual(second.promoted.count, 1)
        XCTAssertEqual(second.promoted.first?.original, "这个剑")
        XCTAssertEqual(second.promoted.first?.replacement, "这个键")
        XCTAssertTrue(learningStore.suggestions.isEmpty)
        XCTAssertEqual(dictionary.apply(to: "按一下这个剑"), "按一下这个键")

        // Unrelated full-field rewrite should be ignored.
        let unrelated = learningStore.recordPostEditObservation(
            injectedText: "你好世界",
            editedText: "完全不相关的一段很长很长的新文本内容用来测试是否被拒绝",
            dictionary: dictionary
        )
        XCTAssertEqual(unrelated.proposed, 0)
        XCTAssertTrue(unrelated.promoted.isEmpty)

        // Dismissed pair should not be re-proposed automatically.
        _ = learningStore.recordPostEditObservation(
            injectedText: "今天在座测试",
            editedText: "今天在做测试",
            dictionary: dictionary
        )
        let dismissedID = try XCTUnwrap(learningStore.suggestions.first?.id)
        learningStore.dismiss(id: dismissedID)
        let afterDismiss = learningStore.recordPostEditObservation(
            injectedText: "明天在座测试",
            editedText: "明天在做测试",
            dictionary: dictionary
        )
        XCTAssertEqual(afterDismiss.proposed, 0)
        XCTAssertTrue(learningStore.suggestions.isEmpty)
    }

    func testPostInjectionSpanExtractorExtractsEditedSentenceInsideDocument() throws {
        let initialDoc = "上一段内容。\n我当前绑定的这个剑\n下一段内容。"
        let injected = "我当前绑定的这个剑"
        let anchors = try XCTUnwrap(PostInjectionSpanExtractor.makeAnchors(in: initialDoc, target: injected))
        let editedDoc = "上一段内容。\n我当前绑定的这个键\n下一段内容。"

        let extracted = PostInjectionSpanExtractor.extractEditedSpan(
            from: editedDoc,
            initialInjected: injected,
            prefixAnchor: anchors.prefix,
            suffixAnchor: anchors.suffix,
            isFullField: anchors.isFullField
        )
        XCTAssertEqual(extracted, "我当前绑定的这个键")
    }

    func testConversationContextBuilderFiltersByAppRecencyAndExtractsTopicTerms() {
        let now = Date()
        let records = [
            TranscriptionRecord(
                timestamp: now.addingTimeInterval(-30),
                rawText: "我们在微信里聊",
                finalText: "我们在微信里聊。",
                language: "zh-CN",
                deliveryStatus: .inserted,
                targetApplication: "微信",
                targetApplicationBundleID: "com.tencent.xinWeChat"
            ),
            TranscriptionRecord(
                timestamp: now.addingTimeInterval(-60),
                rawText: "第三条",
                finalText: "把第三和第四条处理掉，现在本地用起来很好。",
                language: "zh-CN",
                deliveryStatus: .inserted,
                targetApplication: "Antigravity",
                targetApplicationBundleID: "com.google.antigravity"
            ),
            TranscriptionRecord(
                timestamp: now.addingTimeInterval(-120),
                rawText: "第二条",
                finalText: "你在Gemini里写的幻灯片不错。",
                language: "zh-CN",
                deliveryStatus: .inserted,
                targetApplication: "Gemini",
                targetApplicationBundleID: "com.google.GeminiMacOS"
            ),
            TranscriptionRecord(
                timestamp: now.addingTimeInterval(-180),
                rawText: "第一条",
                finalText: "如果我不想上架到Apple Store，只是想免费分发。",
                language: "zh-CN",
                deliveryStatus: .inserted,
                targetApplication: "Antigravity",
                targetApplicationBundleID: "com.google.antigravity"
            ),
            TranscriptionRecord(
                timestamp: now.addingTimeInterval(-2500),
                rawText: "过期记录",
                finalText: "这是一个超过二十分钟的旧记录 Excel。",
                language: "zh-CN",
                deliveryStatus: .inserted,
                targetApplication: "Antigravity",
                targetApplicationBundleID: "com.google.antigravity"
            )
        ]

        let utterances = ConversationContextBuilder.recentUtterances(
            from: records,
            bundleIdentifier: "com.google.antigravity",
            now: now,
            maxAge: 1200,
            maxCount: 4
        )
        XCTAssertEqual(utterances, [
            "如果我不想上架到Apple Store，只是想免费分发。",
            "把第三和第四条处理掉，现在本地用起来很好。"
        ])

        let terms = ConversationContextBuilder.extractTopicTerms(
            from: utterances,
            windowTitle: "voice-input4zhang — Antigravity"
        )
        XCTAssertTrue(terms.contains("Apple Store"))
        XCTAssertFalse(terms.contains("Apple"))
        XCTAssertFalse(terms.contains("Store"))
    }

    func testLLMRefinerBuildPromptsIncludesStructuredContextAndAntiTranslationRules() {
        let context = RefinementContext(
            appName: "Antigravity",
            windowTitle: "voice-input4zhang",
            recentUtterances: ["如果我不想上架到Apple Store，只是免费分发。"],
            topicTerms: ["Apple Store"],
            textBeforeCursor: "然后准备上架",
            textAfterCursor: "吧。",
            clipboardText: nil
        )
        let prompts = LLMRefiner.buildPrompts(
            text: "Apple Style",
            language: "zh-CN",
            context: context,
            writingProfile: .defaultProfile
        )

        XCTAssertTrue(prompts.systemPrompt.contains("严禁把英文词翻译成中文"))
        XCTAssertTrue(prompts.userPrompt.contains("【当前应用】Antigravity（窗口：voice-input4zhang）"))
        XCTAssertTrue(prompts.userPrompt.contains("【近期高频词】Apple Store"))
        XCTAssertTrue(prompts.userPrompt.contains("【近期对话记录（仅作参考，勿输出）】"))
        XCTAssertTrue(prompts.userPrompt.contains("【光标前文】然后准备上架"))
        XCTAssertTrue(prompts.userPrompt.contains("【光标后文】吧。"))
        XCTAssertTrue(prompts.userPrompt.contains("【当前语音转写】\nApple Style"))

        let plainPrompts = LLMRefiner.buildPrompts(
            text: "简单测试",
            language: "zh-CN",
            context: RefinementContext(appName: "Antigravity"),
            writingProfile: .defaultProfile
        )
        XCTAssertEqual(plainPrompts.userPrompt, "简单测试")
    }

    func testIsSafeRefinementAcceptsContextualTermSubstitutionAndRejectsUnbackedRewrite() {
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "然后准备上架Excel吧。",
                refined: "然后准备上架到Apple Store吧。",
                cleanupLevel: .natural,
                allowedContextTerms: ["Apple Store"]
            )
        )
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "Apple Style",
                refined: "Apple Store",
                cleanupLevel: .natural,
                allowedContextTerms: ["Apple Store"]
            )
        )
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "Excel",
                refined: "Apple Store",
                cleanupLevel: .natural,
                allowedContextTerms: ["Apple Store"]
            )
        )
        XCTAssertFalse(
            LLMRefiner.isSafeRefinement(
                original: "Excel",
                refined: "Apple Store",
                cleanupLevel: .natural,
                allowedContextTerms: []
            )
        )
        XCTAssertFalse(
            LLMRefiner.isSafeRefinement(
                original: "Apple Style",
                refined: "【当前语音转写】Apple Store",
                cleanupLevel: .natural,
                allowedContextTerms: ["Apple Store"]
            )
        )
    }

    func testContextPrivacyStoreAllowsContextReflectsBlocksAndProtectedApps() throws {
        let suiteName = "VoiceInputCoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ContextPrivacyStore(defaults: defaults)
        let normalApp = ContextApplication(bundleIdentifier: "com.google.antigravity", localizedName: "Antigravity")
        let passwordApp = ContextApplication(bundleIdentifier: "com.agilebits.onepassword7", localizedName: "1Password")
        let keychainApp = ContextApplication(bundleIdentifier: "com.apple.keychainaccess", localizedName: "Keychain Access")

        XCTAssertTrue(store.allowsContext(for: normalApp))
        XCTAssertFalse(store.allowsContext(for: passwordApp))
        XCTAssertFalse(store.allowsContext(for: keychainApp))

        store.setBlocked(true, for: normalApp)
        XCTAssertFalse(store.allowsContext(for: normalApp))
    }

    func testRecordingTriggerPolicyDistinguishesQuickTapLockFromHoldRelease() {
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.35,
                hasDetectedVoice: true,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: false
            ),
            .lockHandsFree
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.35,
                hasDetectedVoice: false,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: false
            ),
            .lockHandsFree
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.55,
                hasDetectedVoice: false,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: false
            ),
            .lockHandsFree
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.45,
                hasDetectedVoice: true,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: false
            ),
            .stopRecording
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.90,
                hasDetectedVoice: false,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: false
            ),
            .stopRecording
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.50,
                hasDetectedVoice: true,
                sessionLockedHandsFree: true,
                explicitHandsFreeMode: false
            ),
            .ignore
        )
        XCTAssertEqual(
            RecordingTriggerPolicy.releaseAction(
                holdDuration: 0.10,
                hasDetectedVoice: false,
                sessionLockedHandsFree: false,
                explicitHandsFreeMode: true
            ),
            .ignore
        )
    }

    func testKeyMonitorDebouncesBriefSwitchBounceDuringLongHoldAndFiresQuickTapImmediately() {
        let monitor = KeyMonitor()
        monitor.releaseDebounceInterval = 0.08

        var triggerDownCount = 0
        var triggerUpHoldDurations: [TimeInterval] = []
        monitor.onTriggerDown = {
            triggerDownCount += 1
        }
        monitor.onTriggerUp = { holdDuration in
            triggerUpHoldDurations.append(holdDuration)
        }

        // Start hold at t=0
        monitor.processTriggerState(true, now: 0.0)
        XCTAssertEqual(triggerDownCount, 1)

        // Momentary contact bounce during long hold: release at t=5.0, re-press at t=5.02 (< 0.08s)
        monitor.processTriggerState(false, now: 5.0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        monitor.processTriggerState(true, now: 5.02)
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        XCTAssertEqual(triggerDownCount, 1)
        XCTAssertTrue(triggerUpHoldDurations.isEmpty)

        // Genuine release after long hold at t=6.0 -> should fire once after debounce
        monitor.processTriggerState(false, now: 6.0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.14))
        XCTAssertEqual(triggerUpHoldDurations.count, 1)
        XCTAssertGreaterThanOrEqual(triggerUpHoldDurations[0], 5.9)

        // Simulated delayed delivery of quick tap (hardware timestamps 0.12s apart despite main-thread lag)
        monitor.processTriggerState(true, now: 100.0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        monitor.processTriggerState(false, now: 100.12)
        XCTAssertEqual(triggerDownCount, 2)
        XCTAssertEqual(triggerUpHoldDurations.count, 2)
        XCTAssertEqual(triggerUpHoldDurations[1], 0.12, accuracy: 0.001)
        XCTAssertLessThan(triggerUpHoldDurations[1], RecordingTriggerPolicy.tapToLockThreshold)
    }

    func testLongSessionBudgetPolicyScalesTimeoutsForMultiMinuteDictation() {
        XCTAssertEqual(LongSessionBudgetPolicy.asrDeadlineNanoseconds(forAudioDuration: nil), 20_000_000_000)
        XCTAssertEqual(LongSessionBudgetPolicy.asrDeadlineNanoseconds(forAudioDuration: 120), 63_000_000_000)
        XCTAssertEqual(LongSessionBudgetPolicy.asrDeadlineNanoseconds(forAudioDuration: 600), 120_000_000_000)

        XCTAssertEqual(LongSessionBudgetPolicy.autoRefineTimeoutNanoseconds(forCharacterCount: 50), 6_000_000_000)
        XCTAssertEqual(LongSessionBudgetPolicy.autoRefineTimeoutNanoseconds(forCharacterCount: 600), 15_600_000_000)
        XCTAssertEqual(LongSessionBudgetPolicy.autoRefineTimeoutNanoseconds(forCharacterCount: 2_000), 35_000_000_000)
    }

    @MainActor
    func testPasteboardPreserverRestoresOriginalTextAndRichDataAfterTransientInjection() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("VoiceInputTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let originalItem = NSPasteboardItem()
        originalItem.setString("原始文本", forType: .string)
        let rtfData = Data("{\\rtf1\\ansi original}".utf8)
        originalItem.setData(rtfData, forType: .rtf)
        XCTAssertTrue(pasteboard.writeObjects([originalItem]))

        let preserver = PasteboardPreserver(pasteboard: pasteboard)
        let written = try XCTUnwrap(preserver.writeTransientText("语音输入内容"))
        XCTAssertEqual(pasteboard.string(forType: .string), "语音输入内容")
        XCTAssertNotNil(pasteboard.pasteboardItems?.first?.data(forType: PasteboardSnapshot.transientType))

        preserver.scheduleRestore(written.snapshot, expectedChangeCount: written.changeCount, afterNanoseconds: 40_000_000)
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(pasteboard.string(forType: .string), "原始文本")
        XCTAssertEqual(pasteboard.pasteboardItems?.first?.data(forType: .rtf), rtfData)
        XCTAssertNil(pasteboard.pasteboardItems?.first?.data(forType: PasteboardSnapshot.transientType))
    }

    @MainActor
    func testPasteboardPreserverDoesNotOverwriteNewerUserCopy() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("VoiceInputTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("旧拷贝", forType: .string))

        let preserver = PasteboardPreserver(pasteboard: pasteboard)
        let written = try XCTUnwrap(preserver.writeTransientText("语音输入"))
        preserver.scheduleRestore(written.snapshot, expectedChangeCount: written.changeCount, afterNanoseconds: 60_000_000)

        // User copies newer text before restore timer fires.
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("新拷贝", forType: .string))

        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(pasteboard.string(forType: .string), "新拷贝")
    }

    @MainActor
    func testPasteboardPreserverPreservesOriginalClipboardAcrossBackToBackInjections() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("VoiceInputTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("原始拷贝", forType: .string))

        let preserver = PasteboardPreserver(pasteboard: pasteboard)
        let first = try XCTUnwrap(preserver.writeTransientText("第一句"))
        preserver.scheduleRestore(first.snapshot, expectedChangeCount: first.changeCount, afterNanoseconds: 80_000_000)

        try await Task.sleep(nanoseconds: 20_000_000)
        let second = try XCTUnwrap(preserver.writeTransientText("第二句"))
        preserver.scheduleRestore(second.snapshot, expectedChangeCount: second.changeCount, afterNanoseconds: 40_000_000)

        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(pasteboard.string(forType: .string), "原始拷贝")
    }

    @MainActor
    func testPasteboardPreserverRestoresEmptyClipboardCleanly() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("VoiceInputTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        let preserver = PasteboardPreserver(pasteboard: pasteboard)
        let written = try XCTUnwrap(preserver.writeTransientText("临时文本"))
        XCTAssertEqual(pasteboard.string(forType: .string), "临时文本")

        preserver.scheduleRestore(written.snapshot, expectedChangeCount: written.changeCount, afterNanoseconds: 40_000_000)
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertNil(pasteboard.string(forType: .string))
        XCTAssertTrue((pasteboard.pasteboardItems ?? []).isEmpty)
    }

    func testResolveLanguageCodeFollowsSystemAndFallsBackToEnglish() {
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: ["ja-JP"]), "ja")
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: ["ko-KR"]), "ko")
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: ["en-US"]), "en")
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: ["fr-FR"]), "en")
        XCTAssertEqual(resolveLanguageCode(for: .system, preferredLanguages: []), "en")

        XCTAssertEqual(resolveLanguageCode(for: .english, preferredLanguages: ["zh-Hans-CN"]), "en")
        XCTAssertEqual(resolveLanguageCode(for: .simplifiedChinese, preferredLanguages: ["en-US"]), "zh-Hans")
        XCTAssertEqual(resolveLanguageCode(for: .japanese, preferredLanguages: ["en-US"]), "ja")
        XCTAssertEqual(resolveLanguageCode(for: .korean, preferredLanguages: ["en-US"]), "ko")
    }

    func testAppLocalizationLoadsAllFourLanguageBundlesAndSwitchesAtRuntime() throws {
        let suiteName = "VoiceInputTests.Localization.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let localization = AppLocalization(defaults: defaults, bundle: .main)
        XCTAssertEqual(localization.selectedLanguage, .system)

        XCTAssertEqual(localization.string("settings.window.title", languageCode: "en"), "LocalVox Settings")
        XCTAssertEqual(localization.string("settings.window.title", languageCode: "zh-Hans"), "LocalVox 设置")
        XCTAssertEqual(localization.string("settings.window.title", languageCode: "ja"), "LocalVox 設定")
        XCTAssertEqual(localization.string("settings.window.title", languageCode: "ko"), "LocalVox 설정")

        let notificationExpectation = expectation(forNotification: .appInterfaceLanguageDidChange, object: localization)
        localization.selectedLanguage = .japanese
        wait(for: [notificationExpectation], timeout: 1.0)

        XCTAssertEqual(defaults.string(forKey: AppInterfaceLanguage.preferenceKey), AppInterfaceLanguage.japanese.rawValue)
        XCTAssertEqual(localization.string("settings.window.title"), "LocalVox 設定")
    }

    func testLocalizedStringsKeyParityAndFormatSpecifiers() throws {
        let codes = ["en", "zh-Hans", "ja", "ko"]
        let regex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:ld|lld|@|d|f|s)"#)

        func normalizedSpecifiers(in text: String) -> [String] {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.matches(in: text, range: range).compactMap { match -> String? in
                guard let swiftRange = Range(match.range, in: text) else { return nil }
                return String(text[swiftRange]).replacingOccurrences(
                    of: #"%\d+\$"#,
                    with: "%",
                    options: .regularExpression
                )
            }.sorted()
        }

        for tableName in ["Localizable", "InfoPlist"] {
            var loadedTables: [String: [String: String]] = [:]
            for code in codes {
                let path = try XCTUnwrap(Bundle.main.path(forResource: tableName, ofType: "strings", inDirectory: nil, forLocalization: code))
                let rawDict = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
                loadedTables[code] = rawDict
            }

            let reference = try XCTUnwrap(loadedTables["en"])
            XCTAssertFalse(reference.isEmpty, "\(tableName).strings should not be empty")
            for code in codes {
                let table = try XCTUnwrap(loadedTables[code])
                XCTAssertEqual(Set(table.keys), Set(reference.keys), "\(tableName).strings key mismatch for \(code)")
                for (key, value) in table {
                    XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty value for \(key) in \(code)/\(tableName)")
                    let expectedSpecs = normalizedSpecifiers(in: reference[key] ?? "")
                    let actualSpecs = normalizedSpecifiers(in: value)
                    XCTAssertEqual(actualSpecs, expectedSpecs, "Specifier mismatch for \(key) in \(code)/\(tableName)")
                }
            }
        }
    }

    @MainActor
    func testSettingsWindowControllerFourTabsAndLocalizationReload() {
        let controller = SettingsWindowController()
        XCTAssertEqual(controller.selectedTabIndex, 0)
        for index in 0..<4 {
            controller.selectTab(index)
            XCTAssertEqual(controller.selectedTabIndex, index)
        }
        controller.reloadSettings(recentExternalApplication: ContextApplication(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit"))

        let previousLanguage = AppLocalization.shared.selectedLanguage
        defer { AppLocalization.shared.selectedLanguage = previousLanguage }
        for lang in AppInterfaceLanguage.allCases {
            AppLocalization.shared.selectedLanguage = lang
            controller.reloadLocalizedUI()
        }
        controller.close()
    }

    @MainActor
    func testFloatingPanelModesMetadataAndMotionTransitions() {
        let panel = FloatingPanel()
        var metadata = FloatingHUDMetadata(
            targetAppName: "Cursor",
            engineBadge: L10n.fmt("floating.engine.local_prefix", "Cohere"),
            isLocalPrivate: true,
            languageLabel: "简体中文",
            styleLabel: WritingCleanupLevel.natural.displayName,
            isHandsFreeLocked: false,
            elapsedClock: "00:02",
            characterCount: 0,
            elapsedSeconds: nil,
            usesAIStage: true
        )

        panel.update(metadata: metadata)
        panel.setMode(.recording)
        panel.update(level: 0.72)
        panel.update(spectrum: AudioEngine.VoiceSpectrum(level: 0.78, low: 0.85, mid: 0.65, high: 0.30))

        metadata.elapsedClock = "00:06"
        panel.update(metadata: metadata)

        metadata.isHandsFreeLocked = true
        panel.update(metadata: metadata)
        panel.triggerHandsFreeLockPulse()

        panel.setMode(.finalizing)
        panel.update(text: "测试语音识别中")

        metadata.characterCount = 42
        panel.update(metadata: metadata)
        panel.setMode(.refining)

        metadata.elapsedSeconds = 0.6
        panel.update(metadata: metadata)
        panel.setMode(.delivered)

        panel.setMode(.result)
        panel.setMode(.notice)
        panel.updateStatus("LocalVox")
        panel.update(text: "Ready")
        panel.reloadLocalizedUI()

        panel.hide(style: .delivered)
        panel.hide(style: .cancelled)
        panel.hide(style: .standard)
    }

    func testAudioEngineSpectrumDistinguishesLowMidHighBands() throws {
        func makeSineBuffer(frequency: Float, sampleRate: Double = 48000, frames: Int = 4096) throws -> AVAudioPCMBuffer {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            for i in 0..<frames {
                channel[i] = 0.25 * sinf(2.0 * .pi * frequency * Float(i) / Float(sampleRate))
            }
            return buffer
        }

        let lowSpec = AudioEngine.computeSpectrum(buffer: try makeSineBuffer(frequency: 180))
        XCTAssertGreaterThan(lowSpec.level, 0.1)
        XCTAssertGreaterThan(lowSpec.low, lowSpec.high)

        let midSpec = AudioEngine.computeSpectrum(buffer: try makeSineBuffer(frequency: 1000))
        XCTAssertGreaterThan(midSpec.mid, midSpec.low)
        XCTAssertGreaterThan(midSpec.mid, midSpec.high * 0.5)

        let highSpec = AudioEngine.computeSpectrum(buffer: try makeSineBuffer(frequency: 4500))
        XCTAssertGreaterThan(highSpec.level, 0.1)
        XCTAssertGreaterThan(highSpec.high, highSpec.low)
    }

    @MainActor
    func testFloatingHUDThemePersistsAndSwitchesCleanly() throws {
        let suiteName = "VoiceInputTests.HUDTheme.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(FloatingHUDTheme.current(defaults: defaults), FloatingHUDTheme.defaultTheme)

        defaults.set("porcelainInk", forKey: FloatingHUDTheme.preferenceKey)
        XCTAssertEqual(FloatingHUDTheme.current(defaults: defaults), .porcelainBlue)

        for theme in FloatingHUDTheme.allCases {
            defaults.set(theme.rawValue, forKey: FloatingHUDTheme.preferenceKey)
            XCTAssertEqual(FloatingHUDTheme.current(defaults: defaults), theme)
            XCTAssertFalse(theme.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        let previousRaw = UserDefaults.standard.string(forKey: FloatingHUDTheme.preferenceKey)
        defer {
            if let previousRaw {
                UserDefaults.standard.set(previousRaw, forKey: FloatingHUDTheme.preferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: FloatingHUDTheme.preferenceKey)
            }
        }

        let panel = FloatingPanel()
        for theme in FloatingHUDTheme.allCases {
            FloatingPanel.activeTheme = theme
            panel.reloadTheme()
            panel.setMode(.recording)
            panel.update(spectrum: AudioEngine.VoiceSpectrum(level: 0.55, low: 0.62, mid: 0.45, high: 0.28))
            panel.setMode(.finalizing)
            panel.setMode(.refining)
            panel.setMode(.delivered)
            panel.setMode(.result)
            panel.setMode(.notice)
        }
    }

    func testReplacementEngineRespectsASCIIWordBoundariesAndCaseInsensitivity() {
        let entries = [
            ReplacementEntry(original: "ig", replacement: "RAG"),
            ReplacementEntry(original: "配森", replacement: "Python")
        ]

        XCTAssertEqual(
            ReplacementEngine.apply(entries: entries, to: "config 和 design 在 Antigravity 里不影响"),
            "config 和 design 在 Antigravity 里不影响"
        )
        XCTAssertEqual(
            ReplacementEngine.apply(entries: entries, to: "用 ig 和 IG 搭建配森服务"),
            "用 RAG 和 RAG 搭建Python服务"
        )
    }

    func testVocabularyPolicyParsesDeduplicatesAndMergesRecognitionHints() throws {
        let parsed = VocabularyPolicy.parse(from: "Harness, kaggle、Kaggle；E-Ink\nRAG,  claude code ")
        XCTAssertEqual(parsed, ["Harness", "kaggle", "E-Ink", "RAG", "claude code"])

        let dictEntries = [
            ReplacementEntry(original: "配森", replacement: "Python"),
            ReplacementEntry(original: "哈尼斯", replacement: "harness")
        ]
        let merged = RecognitionHintPolicy.mergedHints(
            vocabulary: parsed,
            dictionaryEntries: dictEntries,
            contextTerms: ["MCP", "e-ink", "Cloud Run"]
        )
        XCTAssertEqual(merged, ["Harness", "kaggle", "E-Ink", "RAG", "claude code", "Python", "MCP", "Cloud Run"])

        let suiteName = "VoiceInputTests.Vocab.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dictionary = ReplacementDictionary(defaults: defaults)
        dictionary.replaceCustomVocabulary(with: ["Harness", "E-Ink"])
        dictionary.add(original: "ig", replacement: "RAG")
        XCTAssertEqual(dictionary.recognitionHints, ["Harness", "E-Ink", "RAG"])
    }

    func testCorrectionSuggestionEngineExpandsLatinWordBoundariesAndRejectsMalformedFragments() {
        let expanded = CorrectionSuggestionEngine.contextualCandidates(
            before: "打开 Apple Style",
            after: "打开 Apple Store"
        )
        XCTAssertEqual(expanded.count, 1)
        XCTAssertEqual(expanded.first?.source, "Style")
        XCTAssertEqual(expanded.first?.replacement, "Store")

        let merged = CorrectionSuggestionEngine.contextualCandidates(
            before: "这台 e-link 设备",
            after: "这台 E-Ink 设备"
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.source, "e-link")
        XCTAssertEqual(merged.first?.replacement, "E-Ink")

        XCTAssertTrue(CorrectionSuggestionEngine.isMalformedFragment("这个s"))
        XCTAssertTrue(CorrectionSuggestionEngine.isMalformedFragment("这个fa"))
        XCTAssertFalse(CorrectionSuggestionEngine.isMalformedFragment("这个AI"))
        XCTAssertFalse(CorrectionSuggestionEngine.isMalformedFragment("这个PR"))
        XCTAssertFalse(CorrectionSuggestionEngine.isMalformedFragment("这个App"))
        XCTAssertFalse(CorrectionSuggestionEngine.isMalformedFragment("E-Ink"))
        XCTAssertFalse(CorrectionSuggestionEngine.isValidLearnedPair(source: "这个s", replacement: "这个fa"))
    }

    func testConversationContextBuilderExtractsCursorTermsAndExcludesHostAppFromWindowTitle() {
        let terms = ConversationContextBuilder.extractTopicTerms(
            from: ["看一下 E-Ink 设备"],
            windowTitle: "project-notes — Herdr",
            cursorText: "正在调试 Kaggle Notebook",
            excludedAppName: "Herdr"
        )
        XCTAssertTrue(terms.contains("Kaggle Notebook"))
        XCTAssertTrue(terms.contains("E-Ink"))
        XCTAssertFalse(terms.contains("Herdr"))

        // If the user explicitly mentions the app name in utterances/cursor, keep it.
        let withMention = ConversationContextBuilder.extractTopicTerms(
            from: ["我的 Herdr 配置好了"],
            windowTitle: "settings — Herdr",
            excludedAppName: "Herdr"
        )
        XCTAssertTrue(withMention.contains("Herdr"))
    }

    func testLLMRefinerFiltersIrrelevantLearnedHintsAndSupportsAutoLanguageWithVocabulary() {
        let learned = [
            (source: "WrongFoo", replacement: "RightBar"),
            (source: "这个s", replacement: "这个fa"),
            (source: "哈尼斯", replacement: "Harness")
        ]
        let unrelated = LLMRefiner.relevantLearnedHints(learned, for: "老陈，赶紧把地平线六搞起")
        XCTAssertTrue(unrelated.isEmpty)

        let relevant = LLMRefiner.relevantLearnedHints(learned, for: "看一下哈尼斯的设计")
        XCTAssertEqual(relevant.count, 1)
        XCTAssertEqual(relevant.first?.replacement, "Harness")

        let prompts = LLMRefiner.buildPrompts(
            text: "看一下哈尼斯的设计",
            language: "auto",
            learnedHints: learned,
            vocabularyTerms: ["Harness", "Kaggle"],
            writingProfile: .defaultProfile
        )
        XCTAssertTrue(prompts.systemPrompt.contains("严禁把英文词翻译成中文"))
        XCTAssertTrue(prompts.systemPrompt.contains("Harness, Kaggle"))
        XCTAssertTrue(prompts.systemPrompt.contains("哈尼斯"))
        XCTAssertFalse(prompts.systemPrompt.contains("WrongFoo"))
        XCTAssertFalse(prompts.systemPrompt.contains("RightBar"))
        XCTAssertFalse(prompts.systemPrompt.contains("这个fa"))
        XCTAssertEqual(prompts.userPrompt, "看一下哈尼斯的设计")
    }

    func testLLMRefinerSafetyAllowsHyphenatedEnglishAndShortTransliterationFixes() {
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "这台e-link设备",
                refined: "这台E-Ink设备",
                cleanupLevel: .natural,
                allowedContextTerms: ["E-Ink"]
            )
        )
        XCTAssertTrue(
            LLMRefiner.isSafeRefinement(
                original: "哈尼斯设计",
                refined: "Harness设计",
                cleanupLevel: .natural,
                allowedContextTerms: []
            )
        )
        // Still protect URLs, versions, and numbers.
        XCTAssertFalse(
            LLMRefiner.isSafeRefinement(
                original: "访问 https://example.com 版本 v2.1 金额 123-45",
                refined: "访问其他网站",
                cleanupLevel: .natural,
                allowedContextTerms: []
            )
        )
    }

    func testScriptNormalizationConvertsTraditionalOnlyForSimplifiedChinese() {
        let traditional = "比如說像Harness的設計，以及MCP的記憶系統。"
        XCTAssertEqual(
            ScriptNormalizationPolicy.normalizeIfNeeded(traditional, speechLanguage: "zh-CN"),
            "比如说像Harness的设计，以及MCP的记忆系统。"
        )
        XCTAssertEqual(
            ScriptNormalizationPolicy.normalizeIfNeeded(traditional, speechLanguage: "zh-TW"),
            traditional
        )
        XCTAssertEqual(
            ScriptNormalizationPolicy.normalizeIfNeeded(
                traditional,
                speechLanguage: "auto",
                preferredLanguages: ["zh-Hans-CN"]
            ),
            "比如说像Harness的设计，以及MCP的记忆系统。"
        )
        XCTAssertEqual(
            ScriptNormalizationPolicy.normalizeIfNeeded(
                traditional,
                speechLanguage: "auto",
                preferredLanguages: ["zh-Hant-TW"]
            ),
            traditional
        )
        XCTAssertEqual(
            ScriptNormalizationPolicy.normalizeIfNeeded(
                traditional,
                speechLanguage: "en-US"
            ),
            traditional
        )
    }
}
