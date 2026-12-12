import Foundation

enum SelectionTransform: String, CaseIterable {
    case normalizeWhitespace
    case markdownList

    var displayName: String {
        switch self {
        case .normalizeWhitespace: return L10n.tr("transform.normalize_whitespace.name")
        case .markdownList: return L10n.tr("transform.markdown_list.name")
        }
    }

    var detail: String {
        switch self {
        case .normalizeWhitespace: return L10n.tr("transform.normalize_whitespace.detail")
        case .markdownList: return L10n.tr("transform.markdown_list.detail")
        }
    }

    func apply(to text: String) -> String {
        switch self {
        case .normalizeWhitespace:
            return text
                .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .markdownList:
            return text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { $0.hasPrefix("- ") ? $0 : "- \($0)" }
                .joined(separator: "\n")
        }
    }
}
