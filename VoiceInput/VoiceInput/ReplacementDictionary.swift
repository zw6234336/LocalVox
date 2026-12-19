import Foundation

// MARK: - Replacement Entry

struct ReplacementEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var original: String  // 识别错误的词
    var replacement: String  // 正确的词

    init(id: UUID = UUID(), original: String, replacement: String) {
        self.id = id
        self.original = original
        self.replacement = replacement
    }
}

enum ReplacementRulePolicy {
    static let maximumTermLength = 64

    static func normalizedTerm(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validationMessage(original: String, replacement: String) -> String? {
        let source = normalizedTerm(original)
        let target = normalizedTerm(replacement)
        guard !source.isEmpty, !target.isEmpty else {
            return L10n.tr("dictionary.validation.both_required")
        }
        guard source != target else {
            return L10n.tr("dictionary.validation.must_differ")
        }
        guard source.count <= maximumTermLength, target.count <= maximumTermLength else {
            return L10n.fmt("dictionary.validation.max_length", maximumTermLength)
        }
        guard !containsForbiddenCharacters(source),
              !containsForbiddenCharacters(target) else {
            return L10n.tr("dictionary.validation.no_newlines_or_controls")
        }
        return nil
    }

    static func containsForbiddenCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains {
            CharacterSet.newlines.contains($0) || $0.properties.generalCategory == .control
        }
    }
}

enum VocabularyPolicy {
    static let separators = CharacterSet(charactersIn: ",，、;；\n\r")

    static func parse(
        from rawText: String,
        maximumCount: Int = RecognitionHintPolicy.maximumHintCount
    ) -> [String] {
        guard maximumCount > 0 else { return [] }
        let parts = rawText.components(separatedBy: separators)
        return sanitize(parts, maximumCount: maximumCount)
    }

    static func sanitize(
        _ terms: [String],
        maximumCount: Int = RecognitionHintPolicy.maximumHintCount
    ) -> [String] {
        guard maximumCount > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(terms.count, maximumCount))

        for rawTerm in terms {
            let term = ReplacementRulePolicy.normalizedTerm(rawTerm)
            guard !term.isEmpty,
                  term.count <= ReplacementRulePolicy.maximumTermLength,
                  !ReplacementRulePolicy.containsForbiddenCharacters(term),
                  seen.insert(term.lowercased()).inserted else {
                continue
            }
            result.append(term)
            if result.count == maximumCount {
                break
            }
        }
        return result
    }
}

enum RecognitionHintPolicy {
    static let maximumHintCount = 100
    static let maximumPromptLength = 1_200

    /// Only confirmed correct terms may influence ASR. Including the misheard form
    /// here biases recognizers toward repeating the very error the user corrected.
    static func hints(entries: [ReplacementEntry], maximumCount: Int = maximumHintCount) -> [String] {
        guard maximumCount > 0 else { return [] }

        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(entries.count, maximumCount))

        for entry in entries {
            let original = ReplacementRulePolicy.normalizedTerm(entry.original)
            let term = ReplacementRulePolicy.normalizedTerm(entry.replacement)
            guard ReplacementRulePolicy.validationMessage(original: original, replacement: term) == nil,
                  seen.insert(term.lowercased()).inserted else {
                continue
            }
            result.append(term)
            if result.count == maximumCount {
                return result
            }
        }
        return result
    }

    static func mergedHints(
        vocabulary: [String],
        dictionaryEntries: [ReplacementEntry],
        contextTerms: [String] = [],
        maximumCount: Int = maximumHintCount
    ) -> [String] {
        guard maximumCount > 0 else { return [] }
        let dictionaryHints = hints(entries: dictionaryEntries, maximumCount: maximumCount)
        return VocabularyPolicy.sanitize(vocabulary + dictionaryHints + contextTerms, maximumCount: maximumCount)
    }

    static func prompt(from hints: [String], maximumLength: Int = maximumPromptLength) -> String {
        guard maximumLength > 0 else { return "" }
        var seen = Set<String>()
        let normalizedHints = hints.compactMap { hint -> String? in
            let term = ReplacementRulePolicy.normalizedTerm(hint)
            guard !term.isEmpty,
                  term.count <= ReplacementRulePolicy.maximumTermLength,
                  !ReplacementRulePolicy.containsForbiddenCharacters(term),
                  seen.insert(term.lowercased()).inserted else {
                return nil
            }
            return term
        }
        guard !normalizedHints.isEmpty else { return "" }

        let prefix = "重要术语："
        var prompt = prefix
        for hint in normalizedHints {
            let separator = prompt == prefix ? "" : "、"
            guard prompt.count + separator.count + hint.count <= maximumLength else { break }
            prompt += separator + hint
        }
        return prompt == prefix ? "" : prompt
    }
}

// MARK: - Replacement Dictionary

final class ReplacementDictionary {

    static let shared = ReplacementDictionary()

    private static let storageKey = "replacementDictionary"
    private static let vocabularyStorageKey = "customVocabularyTerms"

    private let defaults: UserDefaults
    private(set) var entries: [ReplacementEntry] = []
    private(set) var customVocabulary: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: - Persistence

    func load() {
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([ReplacementEntry].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
        let savedVocabulary = defaults.stringArray(forKey: Self.vocabularyStorageKey) ?? []
        customVocabulary = VocabularyPolicy.sanitize(savedVocabulary)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    func saveVocabulary() {
        defaults.set(customVocabulary, forKey: Self.vocabularyStorageKey)
    }

    func replaceCustomVocabulary(with terms: [String]) {
        customVocabulary = VocabularyPolicy.sanitize(terms)
        saveVocabulary()
    }

    // MARK: - CRUD

    func add(original: String, replacement: String) {
        let entry = ReplacementEntry(original: original, replacement: replacement)
        entries.append(entry)
        save()
    }

    @discardableResult
    func upsertConfirmedRule(original: String, replacement: String) -> ReplacementEntry? {
        guard ReplacementRulePolicy.validationMessage(original: original, replacement: replacement) == nil else {
            return nil
        }
        let source = ReplacementRulePolicy.normalizedTerm(original)
        let target = ReplacementRulePolicy.normalizedTerm(replacement)
        if let index = entries.firstIndex(where: {
            ReplacementRulePolicy.normalizedTerm($0.original) == source
        }) {
            entries[index].original = source
            entries[index].replacement = target
            save()
            return entries[index]
        }

        let entry = ReplacementEntry(original: source, replacement: target)
        entries.append(entry)
        save()
        return entry
    }

    func update(_ entry: ReplacementEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
            save()
        }
    }

    func replaceAll(with newEntries: [ReplacementEntry]) {
        entries = newEntries
        save()
    }

    // MARK: - Apply Replacements

    /// Apply all dictionary replacements to the input text
    func apply(to text: String) -> String {
        ReplacementEngine.apply(entries: entries, to: text)
    }

    /// Confirmed correct terms that should be recognized before post-processing.
    /// Values remain on-device when passed to Apple Speech.
    var speechContextualStrings: [String] {
        recognitionHints
    }

    var recognitionHints: [String] {
        RecognitionHintPolicy.mergedHints(
            vocabulary: customVocabulary,
            dictionaryEntries: entries
        )
    }
}

enum ReplacementEngine {
    static let maximumContextualStrings = 100
    static let maximumContextualStringLength = 64

    static func apply(entries: [ReplacementEntry], to text: String) -> String {
        let rules = entries
            .enumerated()
            .filter { !$0.element.original.isEmpty }
            .sorted { lhs, rhs in
                let lhsLength = lhs.element.original.count
                let rhsLength = rhs.element.original.count
                return lhsLength == rhsLength ? lhs.offset < rhs.offset : lhsLength > rhsLength
            }

        guard !rules.isEmpty, !text.isEmpty else { return text }

        // Scan the original text exactly once. Replacement output is never fed back
        // into the matcher, which prevents rules from cascading into unrelated text.
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex

        while index < text.endIndex {
            if let match = rules.first(where: { _, entry in
                matchesRule(entry.original, in: text, at: index)
            }) {
                result.append(match.element.replacement)
                index = text.index(index, offsetBy: match.element.original.count)
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }

        return result
    }

    private static func matchesRule(_ original: String, in text: String, at index: String.Index) -> Bool {
        let count = original.count
        guard text.distance(from: index, to: text.endIndex) >= count else { return false }
        let endIndex = text.index(index, offsetBy: count)

        if original.first.map(isASCIIWordCharacter) == true {
            guard index == text.startIndex || !isASCIIWordCharacter(text[text.index(before: index)]) else {
                return false
            }
        }
        if original.last.map(isASCIIWordCharacter) == true {
            guard endIndex == text.endIndex || !isASCIIWordCharacter(text[endIndex]) else {
                return false
            }
        }

        let slice = text[index..<endIndex]
        if isPureASCII(original) {
            return slice.caseInsensitiveCompare(original) == .orderedSame
        }
        return slice == original
    }

    private static func isASCIIWordCharacter(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return false }
        let v = scalar.value
        return (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    private static func isPureASCII(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy(\.isASCII)
    }

    static func contextualStrings(
        entries: [ReplacementEntry],
        maximumCount: Int = maximumContextualStrings,
        maximumLength: Int = maximumContextualStringLength
    ) -> [String] {
        RecognitionHintPolicy.hints(entries: entries, maximumCount: maximumCount)
            .filter { $0.count <= maximumLength }
    }
}
