import Foundation

/// Maps logical source lines to measured Markdown block positions, independently of viewport size.
public struct MarkdownScrollMap: Sendable {
    public struct Anchor: Sendable, Equatable {
        public let sourceLine: Double
        public let previewOffset: Double
        public init(sourceLine: Double, previewOffset: Double) {
            self.sourceLine = sourceLine
            self.previewOffset = previewOffset
        }
    }
    private let anchors: [Anchor]

    /// Anchors must be in document order. Repeated source lines (such as a table row's divider)
    /// use the first position. Hidden syntax can share a preview position with the next block.
    public init(anchors: [Anchor]) {
        var accepted = [Anchor(sourceLine: 0, previewOffset: 0)]
        for anchor in anchors {
            guard anchor.sourceLine.isFinite, anchor.previewOffset.isFinite,
                  let last = accepted.last,
                  anchor.sourceLine > last.sourceLine, anchor.previewOffset >= last.previewOffset else { continue }
            accepted.append(anchor)
        }
        self.anchors = accepted
    }
    public func previewOffset(forSourceLine line: Double) -> Double {
        interpolate(line, from: \.sourceLine, to: \.previewOffset)
    }
    public func sourceLine(forPreviewOffset offset: Double) -> Double {
        interpolate(offset, from: \.previewOffset, to: \.sourceLine)
    }
    private func interpolate(_ value: Double, from: KeyPath<Anchor, Double>, to: KeyPath<Anchor, Double>) -> Double {
        guard let first = anchors.first, let last = anchors.last else { return 0 }
        guard value.isFinite, value > first[keyPath: from] else { return first[keyPath: to] }
        if value >= last[keyPath: from] { return last[keyPath: to] }
        var low = 0, high = anchors.count - 1
        while low + 1 < high {
            let middle = (low + high) / 2
            if anchors[middle][keyPath: from] <= value { low = middle } else { high = middle }
        }
        let a = anchors[low], b = anchors[high]
        let span = b[keyPath: from] - a[keyPath: from]
        guard span > 0 else { return b[keyPath: to] }
        return a[keyPath: to] + (value - a[keyPath: from]) / span * (b[keyPath: to] - a[keyPath: to])
    }
}
