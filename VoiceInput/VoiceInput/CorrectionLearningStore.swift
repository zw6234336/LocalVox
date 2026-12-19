import Cocoa
import Foundation
import os.log

private let learningLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app",
    category: "CorrectionLearning"
)

enum CorrectionSuggestionOrigin: String, Codable, Equatable {
    case localRefinement
    case cloudReview
    case postEdit

    var displayName: String {
        switch self {
        case .localRefinement: return L10n.tr("learning.origin.local_refinement")
        case .cloudReview: return L10n.tr("learning.origin.cloud_review")
        case .postEdit: return L10n.tr("learning.origin.post_edit")
        }
    }
}

struct DictionaryCorrectionCandidate: Codable, Equatable {
    let source: String
    let replacement: String

    init?(source: String, replacement: String) {
        let normalizedSource = ReplacementRulePolicy.normalizedTerm(source)
        let normalizedReplacement = ReplacementRulePolicy.normalizedTerm(replacement)
        guard normalizedSource.count >= 2,
              normalizedReplacement.count >= 2,
              ReplacementRulePolicy.validationMessage(
                original: normalizedSource,
                replacement: normalizedReplacement
              ) == nil else {
            return nil
        }
        self.source = normalizedSource
        self.replacement = normalizedReplacement
    }
}

struct CorrectionSuggestion: Codable, Identifiable, Equatable {
    var id: UUID
    var source: String
    var replacement: String
    var occurrences: Int
    var createdAt: Date
    var updatedAt: Date
    var origin: CorrectionSuggestionOrigin

    init(
        id: UUID = UUID(),
        source: String,
        replacement: String,
        occurrences: Int = 1,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        origin: CorrectionSuggestionOrigin = .localRefinement
    ) {
        self.id = id
        self.source = source
        self.replacement = replacement
        self.occurrences = occurrences
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.origin = origin
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, replacement, occurrences, createdAt, updatedAt, origin
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        source = try container.decode(String.self, forKey: .source)
        replacement = try container.decode(String.self, forKey: .replacement)
        occurrences = try container.decodeIfPresent(Int.self, forKey: .occurrences) ?? 1
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        origin = try container.decodeIfPresent(CorrectionSuggestionOrigin.self, forKey: .origin) ?? .localRefinement
    }
}

enum CorrectionSuggestionEngine {
    static func candidates(rawText: String, finalText: String) -> [(source: String, replacement: String)] {
        extractCandidates(before: rawText, after: finalText, expandShortChanges: false)
    }

    /// Extracts dictionary candidates from a user's post-injection manual edit.
    /// Single-character homophone substitutions (for example 剑 → 键) are expanded
    /// with 1–2 adjacent characters so they never cause single-character false matches.
    static func contextualCandidates(before: String, after: String) -> [(source: String, replacement: String)] {
        extractCandidates(before: before, after: after, expandShortChanges: true)
    }

    static func isValidLearnedPair(source: String, replacement: String) -> Bool {
        let normalizedSource = normalize(source)
        let normalizedReplacement = normalize(replacement)
        guard isEligible(normalizedSource),
              isEligible(normalizedReplacement),
              normalizedSource != normalizedReplacement,
              !isMalformedFragment(normalizedSource),
              !isMalformedFragment(normalizedReplacement) else {
            return false
        }
        return true
    }

    /// Rejects partial mixed-script fragments produced by mid-typing edits
    /// (for example "这个s" or "这个fa"), while keeping valid acronyms/words like
    /// "这个AI", "这个PR", "这个App", "配森", "Python", and "E-Ink".
    static func isMalformedFragment(_ value: String) -> Bool {
        let hasCJK = value.unicodeScalars.contains { isCJKScalar($0) }
        guard hasCJK else { return false }
        var currentASCII = ""
        func flushRun() -> Bool {
            guard !currentASCII.isEmpty else { return false }
            let isShort = currentASCII.count <= 2
            let isAllUpper = currentASCII.unicodeScalars.allSatisfy { (0x41...0x5A).contains($0.value) }
            currentASCII.removeAll(keepingCapacity: true)
            return isShort && !isAllUpper
        }
        for scalar in value.unicodeScalars {
            if isASCIIAlphaScalar(scalar) {
                currentASCII.unicodeScalars.append(scalar)
            } else if flushRun() {
                return true
            }
        }
        return flushRun()
    }

    private static func extractCandidates(
        before: String,
        after: String,
        expandShortChanges: Bool
    ) -> [(source: String, replacement: String)] {
        let segments = TextDiff.make(before: before, after: after)
        guard !segments.isEmpty else { return [] }

        var candidates: [(String, String)] = []
        var index = 0
        while index < segments.count {
            guard segments[index].kind != .unchanged else {
                index += 1
                continue
            }

            let blockStart = index
            var source = ""
            var replacement = ""
            while index < segments.count {
                let segment = segments[index]
                if segment.kind == .removed {
                    source += segment.text
                    index += 1
                } else if segment.kind == .added {
                    replacement += segment.text
                    index += 1
                } else if isIntraWordLatin(segment.text),
                          index + 1 < segments.count,
                          segments[index + 1].kind != .unchanged {
                    // Merge split diff blocks inside one Latin/hyphenated token
                    // (for example "stor" -> "factory" or "e-link" -> "E-Ink").
                    source += segment.text
                    replacement += segment.text
                    index += 1
                } else {
                    break
                }
            }

            // Expand outward to full Latin word boundaries when either side touches ASCII letters.
            let precedingUnchanged = blockStart > 0 && segments[blockStart - 1].kind == .unchanged
                ? segments[blockStart - 1].text
                : ""
            let followingUnchanged = index < segments.count && segments[index].kind == .unchanged
                ? segments[index].text
                : ""

            if containsASCIILetter(source) || containsASCIILetter(replacement) {
                let latinPrefix = trailingLatinWordContext(from: precedingUnchanged)
                if !latinPrefix.isEmpty {
                    source = latinPrefix + source
                    replacement = latinPrefix + replacement
                }
                let latinSuffix = leadingLatinWordContext(from: followingUnchanged)
                if !latinSuffix.isEmpty {
                    source += latinSuffix
                    replacement += latinSuffix
                }
            }

            var normalizedSource = normalize(source)
            var normalizedReplacement = normalize(replacement)

            if expandShortChanges,
               !normalizedSource.isEmpty,
               !normalizedReplacement.isEmpty,
               (normalizedSource.count < 2 || normalizedReplacement.count < 2),
               isEligible(normalizedSource, minimumLength: 1),
               isEligible(normalizedReplacement, minimumLength: 1) {
                let prefixContext = trailingContext(from: precedingUnchanged, maxLength: 2)
                if !prefixContext.isEmpty {
                    normalizedSource = prefixContext + normalizedSource
                    normalizedReplacement = prefixContext + normalizedReplacement
                } else {
                    let suffixContext = leadingContext(from: followingUnchanged, maxLength: 2)
                    if !suffixContext.isEmpty {
                        normalizedSource += suffixContext
                        normalizedReplacement += suffixContext
                    }
                }
            }

            guard isEligible(normalizedSource),
                  isEligible(normalizedReplacement),
                  normalizedSource != normalizedReplacement,
                  !isMalformedFragment(normalizedSource),
                  !isMalformedFragment(normalizedReplacement) else {
                continue
            }
            candidates.append((normalizedSource, normalizedReplacement))
        }
        var unique = Set<String>()
        var results: [(source: String, replacement: String)] = []
        for candidate in candidates {
            let key = "\(candidate.0)\u{1F}\(candidate.1)"
            if unique.insert(key).inserted {
                results.append((candidate.0, candidate.1))
            }
        }
        return results
    }

    private static func isIntraWordLatin(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            guard scalar.isASCII else { return false }
            let v = scalar.value
            return (0x30...0x39).contains(v) ||
                   (0x41...0x5A).contains(v) ||
                   (0x61...0x7A).contains(v) ||
                   v == 0x5F || v == 0x2D || v == 0x2E // _ - .
        }
    }

    private static func isLatinWordChar(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first, scalar.isASCII else { return false }
        let v = scalar.value
        return (0x30...0x39).contains(v) ||
               (0x41...0x5A).contains(v) ||
               (0x61...0x7A).contains(v) ||
               v == 0x5F || v == 0x2D || v == 0x2E // _ - .
    }

    private static func trailingLatinWordContext(from text: String) -> String {
        var collected: [Character] = []
        for character in text.reversed() {
            guard isLatinWordChar(character) else { break }
            collected.append(character)
        }
        let reversed = collected.reversed()
        return String(reversed.drop { $0 == "." || $0 == "-" })
    }

    private static func leadingLatinWordContext(from text: String) -> String {
        var collected: [Character] = []
        for character in text {
            guard isLatinWordChar(character) else { break }
            collected.append(character)
        }
        while let last = collected.last, last == "." || last == "-" {
            collected.removeLast()
        }
        return String(collected)
    }

    private static func containsASCIILetter(_ text: String) -> Bool {
        text.unicodeScalars.contains { isASCIIAlphaScalar($0) }
    }

    private static func isASCIIAlphaScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }

    private static func trailingContext(from text: String, maxLength: Int) -> String {
        var collected: [Character] = []
        for character in text.reversed() {
            guard isContextCharacter(character) else { break }
            collected.append(character)
            if collected.count == maxLength { break }
        }
        return String(collected.reversed())
    }

    private static func leadingContext(from text: String, maxLength: Int) -> String {
        var collected: [Character] = []
        for character in text {
            guard isContextCharacter(character) else { break }
            collected.append(character)
            if collected.count == maxLength { break }
        }
        return String(collected)
    }

    private static func isContextCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .punctuationCharacters)
    }

    private static func isEligible(_ value: String, minimumLength: Int = 1) -> Bool {
        guard (minimumLength...32).contains(value.count),
              value.rangeOfCharacter(from: .decimalDigits) == nil else {
            return false
        }
        let allowed = CharacterSet.letters.union(.whitespaces).union(CharacterSet(charactersIn: "_-."))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func isEligible(_ value: String) -> Bool {
        isEligible(value, minimumLength: 2)
    }
}

/// Stores local learning suggestions and handles self-evolving phrase promotion.
final class CorrectionLearningStore {
    static let shared = CorrectionLearningStore()
    static let defaultAutoPromotionThreshold = 2

    private static let suggestionsKey = "correctionLearningSuggestions"
    private static let dismissedKeysStorageKey = "correctionLearningDismissedKeys"
    private static let enabledKey = "correctionLearningEnabled"
    private static let maximumSuggestions = 80
    private let defaults: UserDefaults
    private(set) var suggestions: [CorrectionSuggestion] = []
    private var dismissedKeys: Set<String> = []

    private init() {
        defaults = .standard
        load()
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        load()
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// Pending suggestions exposed as soft context hints for the local LLM refiner so
    /// even a single manual fix helps subsequent dictations immediately.
    var softCorrectionHints: [(source: String, replacement: String)] {
        suggestions
            .filter { CorrectionSuggestionEngine.isValidLearnedPair(source: $0.source, replacement: $0.replacement) }
            .prefix(15)
            .map { ($0.source, $0.replacement) }
    }

    func load() {
        if let data = defaults.data(forKey: Self.suggestionsKey),
           let decoded = try? JSONDecoder().decode([CorrectionSuggestion].self, from: data) {
            suggestions = decoded.filter {
                CorrectionSuggestionEngine.isValidLearnedPair(source: $0.source, replacement: $0.replacement)
            }
        } else {
            suggestions = []
        }
        dismissedKeys = Set(defaults.stringArray(forKey: Self.dismissedKeysStorageKey) ?? [])
    }

    func observe(rawText: String, finalText: String, existingDictionary: [ReplacementEntry]) {
        guard isEnabled else { return }
        let candidates = CorrectionSuggestionEngine.candidates(rawText: rawText, finalText: finalText)
            .compactMap { DictionaryCorrectionCandidate(source: $0.source, replacement: $0.replacement) }
        _ = propose(
            candidates: candidates,
            origin: .localRefinement,
            existingDictionary: existingDictionary
        )
    }

    /// Observes a user's post-injection edit in the target text field. Repeated contextual
    /// corrections automatically promote into the local replacement dictionary.
    @discardableResult
    func recordPostEditObservation(
        injectedText: String,
        editedText: String,
        dictionary: ReplacementDictionary,
        autoPromoteThreshold: Int = defaultAutoPromotionThreshold
    ) -> (proposed: Int, promoted: [ReplacementEntry]) {
        let before = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !before.isEmpty, !after.isEmpty, before != after else {
            return (0, [])
        }
        let ratio = Double(after.count) / Double(max(before.count, 1))
        guard (0.55...1.6).contains(ratio) else {
            return (0, [])
        }
        let diffSegments = TextDiff.make(before: before, after: after)
        let changedCharCount = diffSegments.reduce(0) { sum, segment in
            segment.kind == .unchanged ? sum : sum + segment.text.count
        }
        guard changedCharCount > 0, changedCharCount <= max(8, before.count / 2) else {
            return (0, [])
        }

        let rawCandidates = CorrectionSuggestionEngine.contextualCandidates(before: before, after: after)
        let filteredCandidates = rawCandidates
            .compactMap { DictionaryCorrectionCandidate(source: $0.source, replacement: $0.replacement) }
            .filter { !dismissedKeys.contains(Self.pairKey(source: $0.source, replacement: $0.replacement)) }

        guard !filteredCandidates.isEmpty else { return (0, []) }

        let proposed = propose(
            candidates: filteredCandidates,
            origin: .postEdit,
            existingDictionary: dictionary.entries
        )

        var promoted: [ReplacementEntry] = []
        if autoPromoteThreshold > 0 {
            for candidate in filteredCandidates {
                guard let index = suggestions.firstIndex(where: {
                    $0.source == candidate.source && $0.replacement == candidate.replacement
                }) else {
                    continue
                }
                if suggestions[index].occurrences >= autoPromoteThreshold {
                    let rule = suggestions.remove(at: index)
                    if let entry = dictionary.upsertConfirmedRule(
                        original: rule.source,
                        replacement: rule.replacement
                    ) {
                        promoted.append(entry)
                        learningLogger.info("[AUTO_EVOLVE_PROMOTED] occurrences=\(rule.occurrences, privacy: .public)")
                    }
                }
            }
            if !promoted.isEmpty {
                save()
            }
        }

        return (proposed, promoted)
    }

    @discardableResult
    func propose(
        candidates: [DictionaryCorrectionCandidate],
        origin: CorrectionSuggestionOrigin,
        existingDictionary: [ReplacementEntry]
    ) -> Int {
        let existingSources = Set(existingDictionary.map {
            ReplacementRulePolicy.normalizedTerm($0.original)
        })
        var acceptedCount = 0
        for candidate in candidates
            where !existingSources.contains(candidate.source)
                && !dismissedKeys.contains(Self.pairKey(source: candidate.source, replacement: candidate.replacement)) {
            if let index = suggestions.firstIndex(where: {
                $0.source == candidate.source && $0.replacement == candidate.replacement
            }) {
                var updated = suggestions.remove(at: index)
                updated.occurrences += 1
                updated.updatedAt = Date()
                updated.origin = origin
                suggestions.insert(updated, at: 0)
            } else {
                suggestions.insert(
                    CorrectionSuggestion(
                        source: candidate.source,
                        replacement: candidate.replacement,
                        origin: origin
                    ),
                    at: 0
                )
            }
            acceptedCount += 1
        }
        guard acceptedCount > 0 else { return 0 }
        if suggestions.count > Self.maximumSuggestions {
            suggestions = Array(suggestions.prefix(Self.maximumSuggestions))
        }
        save()
        return acceptedCount
    }

    func accept(id: UUID) -> CorrectionSuggestion? {
        guard let index = suggestions.firstIndex(where: { $0.id == id }) else { return nil }
        let suggestion = suggestions.remove(at: index)
        save()
        return suggestion
    }

    func dismiss(id: UUID) {
        if let index = suggestions.firstIndex(where: { $0.id == id }) {
            let suggestion = suggestions.remove(at: index)
            dismissedKeys.insert(Self.pairKey(source: suggestion.source, replacement: suggestion.replacement))
            saveDismissedKeys()
            save()
        }
    }

    func clear() {
        suggestions.removeAll()
        dismissedKeys.removeAll()
        defaults.removeObject(forKey: Self.dismissedKeysStorageKey)
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(suggestions) else { return }
        defaults.set(data, forKey: Self.suggestionsKey)
    }

    private func saveDismissedKeys() {
        defaults.set(Array(dismissedKeys).sorted(), forKey: Self.dismissedKeysStorageKey)
    }

    private static func pairKey(source: String, replacement: String) -> String {
        "\(source)\u{1F}\(replacement)"
    }
}

enum PostInjectionSpanExtractor {
    static func makeAnchors(
        in fullText: String,
        target: String,
        contextLength: Int = 12
    ) -> (prefix: String, suffix: String, isFullField: Bool)? {
        guard !target.isEmpty,
              let range = fullText.range(of: target, options: .backwards) else {
            return nil
        }
        let prefix = String(fullText[..<range.lowerBound].suffix(contextLength))
        let suffix = String(fullText[range.upperBound...].prefix(contextLength))
        return (prefix, suffix, fullText == target)
    }

    static func extractEditedSpan(
        from currentText: String,
        initialInjected: String,
        prefixAnchor: String,
        suffixAnchor: String,
        isFullField: Bool
    ) -> String? {
        if isFullField && prefixAnchor.isEmpty && suffixAnchor.isEmpty {
            guard currentText.count <= max(initialInjected.count * 2 + 24, 240) else { return nil }
            return currentText
        }

        let startIndex: String.Index
        if !prefixAnchor.isEmpty {
            let searchOptions: String.CompareOptions = suffixAnchor.isEmpty ? .backwards : []
            guard let prefixRange = currentText.range(of: prefixAnchor, options: searchOptions) else {
                return nil
            }
            startIndex = prefixRange.upperBound
        } else {
            startIndex = currentText.startIndex
        }

        let endIndex: String.Index
        if !suffixAnchor.isEmpty {
            guard let suffixRange = currentText[startIndex...].range(of: suffixAnchor) else {
                return nil
            }
            endIndex = suffixRange.lowerBound
        } else {
            endIndex = currentText.endIndex
        }

        guard startIndex <= endIndex else { return nil }
        let span = String(currentText[startIndex..<endIndex])
        guard !span.isEmpty, span.count <= initialInjected.count * 2 + 24 else {
            return nil
        }
        return span
    }
}

@MainActor
final class PostInjectionEditObserver {
    private var observeTask: Task<Void, Never>?

    deinit {
        observeTask?.cancel()
    }

    func cancel() {
        observeTask?.cancel()
        observeTask = nil
    }

    func observe(
        injectedText: String,
        target: TextInjector.TargetSnapshot,
        onEdited: @escaping @MainActor (String) -> Void
    ) {
        cancel()
        guard AXIsProcessTrusted(),
              injectedText.count >= 2,
              injectedText.count <= 200,
              let initialSnapshot = readFocusedValue(expectedPID: target.processIdentifier),
              let anchors = PostInjectionSpanExtractor.makeAnchors(
                  in: initialSnapshot,
                  target: injectedText
              ) else {
            return
        }

        let sampleDelaysSeconds: [UInt64] = [3, 3, 3, 3] // checks at 3s, 6s, 9s, 12s
        observeTask = Task { @MainActor [weak self] in
            var lastChangedSpan: String?
            for delaySeconds in sampleDelaysSeconds {
                do {
                    try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                guard let currentValue = self?.readFocusedValue(expectedPID: target.processIdentifier) else {
                    return
                }
                guard let span = PostInjectionSpanExtractor.extractEditedSpan(
                    from: currentValue,
                    initialInjected: injectedText,
                    prefixAnchor: anchors.prefix,
                    suffixAnchor: anchors.suffix,
                    isFullField: anchors.isFullField
                ) else {
                    return
                }

                if span != injectedText {
                    if span == lastChangedSpan {
                        onEdited(span)
                        self?.observeTask = nil
                        return
                    }
                    lastChangedSpan = span
                } else {
                    lastChangedSpan = nil
                }
            }
            self?.observeTask = nil
        }
    }

    private func readFocusedValue(expectedPID: pid_t) -> String? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == expectedPID else {
            return nil
        }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success,
        let focusedRef,
        CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }

        let element = unsafeBitCast(focusedRef, to: AXUIElement.self)
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXSecureTextField" {
            return nil
        }

        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let value = valueRef as? String else {
            return nil
        }
        return value
    }
}
