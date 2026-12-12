import Foundation

enum TextDiff {
    enum SegmentKind: Equatable {
        case unchanged
        case added
        case removed
    }

    struct Segment: Equatable {
        let kind: SegmentKind
        let text: String
    }

    private enum Operation {
        case unchanged(Character)
        case added(Character)
        case removed(Character)
    }

    // A bounded character-level LCS keeps the detail UI responsive for long
    // dictations. Oversized content still remains fully readable in each tab.
    static func make(before: String, after: String, maximumLength: Int = 600) -> [Segment] {
        guard before != after else {
            return before.isEmpty ? [] : [Segment(kind: .unchanged, text: before)]
        }

        let lhs = Array(before)
        let rhs = Array(after)
        guard lhs.count <= maximumLength, rhs.count <= maximumLength else {
            return compactFallback(before: before, after: after)
        }

        var scores = Array(
            repeating: Array(repeating: 0, count: rhs.count + 1),
            count: lhs.count + 1
        )

        if !lhs.isEmpty, !rhs.isEmpty {
            for lhsIndex in stride(from: lhs.count - 1, through: 0, by: -1) {
                for rhsIndex in stride(from: rhs.count - 1, through: 0, by: -1) {
                    if lhs[lhsIndex] == rhs[rhsIndex] {
                        scores[lhsIndex][rhsIndex] = scores[lhsIndex + 1][rhsIndex + 1] + 1
                    } else {
                        scores[lhsIndex][rhsIndex] = max(
                            scores[lhsIndex + 1][rhsIndex],
                            scores[lhsIndex][rhsIndex + 1]
                        )
                    }
                }
            }
        }

        var operations: [Operation] = []
        var lhsIndex = 0
        var rhsIndex = 0
        while lhsIndex < lhs.count || rhsIndex < rhs.count {
            if lhsIndex < lhs.count, rhsIndex < rhs.count, lhs[lhsIndex] == rhs[rhsIndex] {
                operations.append(.unchanged(lhs[lhsIndex]))
                lhsIndex += 1
                rhsIndex += 1
            } else if rhsIndex < rhs.count,
                      (lhsIndex == lhs.count || scores[lhsIndex][rhsIndex + 1] > scores[lhsIndex + 1][rhsIndex]) {
                operations.append(.added(rhs[rhsIndex]))
                rhsIndex += 1
            } else if lhsIndex < lhs.count {
                operations.append(.removed(lhs[lhsIndex]))
                lhsIndex += 1
            }
        }

        return improveReadability(merge(operations))
    }

    private static func compactFallback(before: String, after: String) -> [Segment] {
        var segments: [Segment] = []
        if !before.isEmpty {
            segments.append(Segment(kind: .removed, text: before))
        }
        if !after.isEmpty {
            segments.append(Segment(kind: .added, text: after))
        }
        return segments
    }

    private static func merge(_ operations: [Operation]) -> [Segment] {
        var segments: [Segment] = []
        for operation in operations {
            let kind: SegmentKind
            let character: Character
            switch operation {
            case .unchanged(let value):
                kind = .unchanged
                character = value
            case .added(let value):
                kind = .added
                character = value
            case .removed(let value):
                kind = .removed
                character = value
            }

            if let last = segments.last, last.kind == kind {
                segments[segments.count - 1] = Segment(kind: kind, text: last.text + String(character))
            } else {
                segments.append(Segment(kind: kind, text: String(character)))
            }
        }
        return segments
    }

    private static func improveReadability(_ segments: [Segment]) -> [Segment] {
        guard segments.count > 2 else { return segments }

        var readable: [Segment] = []
        var index = 0

        while index < segments.count {
            let segment = segments[index]
            guard segment.kind != .unchanged else {
                readable.append(segment)
                index += 1
                continue
            }

            let blockStart = index
            var blockEnd = index
            var hasShortSharedText = false
            while blockEnd + 1 < segments.count {
                let next = segments[blockEnd + 1]
                if next.kind == .unchanged {
                    guard next.text.count == 1, blockEnd + 2 < segments.count else {
                        break
                    }
                    hasShortSharedText = true
                }
                blockEnd += 1
            }

            guard hasShortSharedText else {
                readable.append(segment)
                index += 1
                continue
            }

            var removed = ""
            var added = ""
            for blockIndex in blockStart...blockEnd {
                let item = segments[blockIndex]
                switch item.kind {
                case .removed:
                    removed += item.text
                case .added:
                    added += item.text
                case .unchanged:
                    // A single shared character inside an edit block is usually a
                    // coincidental LCS match (for example 周五 → 下周一). Showing it
                    // on both sides makes the replacement understandable.
                    removed += item.text
                    added += item.text
                }
            }
            if !removed.isEmpty {
                readable.append(Segment(kind: .removed, text: removed))
            }
            if !added.isEmpty {
                readable.append(Segment(kind: .added, text: added))
            }
            index = blockEnd + 1
        }

        return readable
    }
}
