import Foundation

struct VoiceSnippet: Codable, Identifiable, Equatable {
    var id: UUID
    var trigger: String
    var content: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        trigger: String,
        content: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.trigger = trigger
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum VoiceSnippetExpansion: Equatable {
    case noMatch
    case expanded(VoiceSnippet)
    case ambiguous
}

enum VoiceSnippetStoreError: LocalizedError, Equatable {
    case emptyTrigger
    case emptyContent
    case duplicateTrigger
    case invalidImport

    var errorDescription: String? {
        switch self {
        case .emptyTrigger: return L10n.tr("snippet.error.empty_trigger")
        case .emptyContent: return L10n.tr("snippet.error.empty_content")
        case .duplicateTrigger: return L10n.tr("snippet.error.duplicate_trigger")
        case .invalidImport: return L10n.tr("snippet.error.invalid_import")
        }
    }
}

/// A local, exact-match phrase expander. Snippets never use a cloud request and a
/// duplicate trigger deliberately produces no expansion, avoiding hidden output.
final class VoiceSnippetStore {
    static let shared = VoiceSnippetStore()

    private static let storageKey = "voiceSnippets"
    private let defaults: UserDefaults
    private(set) var snippets: [VoiceSnippet] = []

    private init() {
        defaults = .standard
        load()
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        load()
    }

    func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([VoiceSnippet].self, from: data) else {
            snippets = []
            return
        }
        snippets = decoded
    }

    func add(trigger: String, content: String) throws {
        let snippet = VoiceSnippet(trigger: normalizedDisplayText(trigger), content: content.trimmingCharacters(in: .whitespacesAndNewlines))
        try validate(snippet, excluding: nil, in: snippets)
        snippets.append(snippet)
        save()
    }

    func update(_ snippet: VoiceSnippet, trigger: String, content: String) throws {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        var updated = snippet
        updated.trigger = normalizedDisplayText(trigger)
        updated.content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.updatedAt = Date()
        try validate(updated, excluding: snippet.id, in: snippets)
        snippets[index] = updated
        save()
    }

    func remove(id: UUID) {
        snippets.removeAll { $0.id == id }
        save()
    }

    func expansion(for text: String) -> VoiceSnippetExpansion {
        let normalizedText = normalizedKey(text)
        guard !normalizedText.isEmpty else { return .noMatch }
        let matches = snippets.filter { normalizedKey($0.trigger) == normalizedText }
        switch matches.count {
        case 0: return .noMatch
        case 1: return .expanded(matches[0])
        default: return .ambiguous
        }
    }

    func exportData() throws -> Data {
        try JSONEncoder().encode(snippets)
    }

    func replaceFromImport(_ data: Data) throws {
        guard let decoded = try? JSONDecoder().decode([VoiceSnippet].self, from: data),
              validateImport(decoded) else {
            throw VoiceSnippetStoreError.invalidImport
        }
        snippets = decoded.map { snippet in
            var normalized = snippet
            normalized.trigger = normalizedDisplayText(snippet.trigger)
            normalized.content = snippet.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized
        }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snippets) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private func validate(_ snippet: VoiceSnippet, excluding id: UUID?, in allSnippets: [VoiceSnippet]) throws {
        guard !normalizedKey(snippet.trigger).isEmpty else { throw VoiceSnippetStoreError.emptyTrigger }
        guard !snippet.content.isEmpty else { throw VoiceSnippetStoreError.emptyContent }
        let isDuplicate = allSnippets.contains { existing in
            existing.id != id && normalizedKey(existing.trigger) == normalizedKey(snippet.trigger)
        }
        guard !isDuplicate else { throw VoiceSnippetStoreError.duplicateTrigger }
    }

    private func validateImport(_ imported: [VoiceSnippet]) -> Bool {
        var seenTriggers = Set<String>()
        var seenIDs = Set<UUID>()
        for snippet in imported {
            let key = normalizedKey(snippet.trigger)
            guard !key.isEmpty,
                  !snippet.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seenIDs.insert(snippet.id).inserted,
                  seenTriggers.insert(key).inserted else {
                return false
            }
        }
        return true
    }

    private func normalizedDisplayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
    }

    private func normalizedKey(_ text: String) -> String {
        normalizedDisplayText(text).lowercased()
    }
}
