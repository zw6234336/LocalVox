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
                  seen.insert(term).inserted else {
                continue
            }
            result.append(term)
            if result.count == maximumCount {
                return result
            }
        }
        return result
    }

    static func prompt(from hints: [String], maximumLength: Int = maximumPromptLength) -> String {
        guard maximumLength > 0 else { return "" }
        var seen = Set<String>()
        let normalizedHints = hints.compactMap { hint -> String? in
            let term = ReplacementRulePolicy.normalizedTerm(hint)
            guard !term.isEmpty,
                  term.count <= ReplacementRulePolicy.maximumTermLength,
                  !ReplacementRulePolicy.containsForbiddenCharacters(term),
                  seen.insert(term).inserted else {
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

    private let defaults: UserDefaults
    private(set) var entries: [ReplacementEntry] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: - Persistence

    func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([ReplacementEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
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
        RecognitionHintPolicy.hints(entries: entries)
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
                text[index...].hasPrefix(entry.original)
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

    static func contextualStrings(
        entries: [ReplacementEntry],
        maximumCount: Int = maximumContextualStrings,
        maximumLength: Int = maximumContextualStringLength
    ) -> [String] {
        RecognitionHintPolicy.hints(entries: entries, maximumCount: maximumCount)
            .filter { $0.count <= maximumLength }
    }
}
