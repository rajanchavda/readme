@testable import Readme

/// The highlights as tests that don't care about colours give them.
extension BookWebView {
    /// Every one of them in `color`.
    func setHighlights(_ cfis: [String], texts: [String: String] = [:], color: String) async {
        await setHighlights(
            cfis, texts: texts, colors: Dictionary(cfis.map { ($0, color) }, uniquingKeysWith: { first, _ in first }))
    }

    /// In Paper's yellow.
    func addHighlight(_ cfi: String, text: String? = nil) async {
        await addHighlight(cfi, text: text, color: "#f2c744")
    }
}
