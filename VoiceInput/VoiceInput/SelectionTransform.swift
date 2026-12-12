import Foundation

enum SelectionTransform: String, CaseIterable {
    case normalizeWhitespace
    case markdownList

    var displayName: String {
        switch self {
        case .normalizeWhitespace: return "整理空白"
        case .markdownList: return "转为 Markdown 清单"
        }
    }

    var detail: String {
        switch self {
        case .normalizeWhitespace: return "合并多余空格与空行，不改变文字顺序"
        case .markdownList: return "将每个非空行显式加为 - 清单项"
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
