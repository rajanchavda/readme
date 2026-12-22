/// The colours a passage can be marked in, in the order they're always shown. A highlight saves the
/// name, and each theme has a shade for it that suits its page.
enum HighlightColor: String, CaseIterable, Sendable {
    case yellow, green, blue, pink

    var title: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .pink: "Pink"
        }
    }

    /// Its shade on the theme's page, drawn there at 30% strength. Purple is the search glow's.
    func hex(_ theme: Theme) -> String {
        switch (self, theme) {
        case (.yellow, .paper): "#f2c744"
        case (.yellow, .sepia): "#e39a00"
        case (.yellow, .night): "#d9a63a"
        case (.green, .paper): "#4fb36a"
        case (.green, .sepia): "#3f9e58"
        case (.green, .night): "#4fae6a"
        case (.blue, .paper): "#3d8fd1"
        case (.blue, .sepia): "#3a86c8"
        case (.blue, .night): "#4a9be0"
        case (.pink, .paper): "#e8618c"
        case (.pink, .sepia): "#d9487a"
        case (.pink, .night): "#e0668f"
        }
    }
}
