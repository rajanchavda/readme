/// Which of a book's highlights are listed: those in one colour, or all of them.
struct HighlightFilter: Equatable {
    /// nil for all.
    var color: HighlightColor?

    /// The colours these are in, in the order colours are always shown.
    static func used(in highlights: [Highlight]) -> [HighlightColor] {
        let colors = Set(highlights.map(\.color))
        return HighlightColor.allCases.filter(colors.contains)
    }

    /// Whether there's anything to tell apart: with one colour or none, there's nothing to choose.
    static func isUseful(for highlights: [Highlight]) -> Bool { used(in: highlights).count > 1 }

    func shown(_ highlights: [Highlight]) -> [Highlight] {
        guard let color else { return highlights }
        return highlights.filter { $0.color == color }
    }

    /// Goes back to all when its colour isn't used any more, or is the only one, so the list never
    /// looks empty or short with no filter there to say why.
    mutating func update(for highlights: [Highlight]) {
        guard let color else { return }
        if !Self.isUseful(for: highlights) || !Self.used(in: highlights).contains(color) { self.color = nil }
    }
}
