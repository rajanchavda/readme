import Foundation
import Testing
@testable import Readme

@Suite struct BookCapabilitiesTests {
    private let none = BookCapabilities(
        search: false, highlights: false, textSettings: false, zoom: false, timeLeft: false, spreads: false)

    @Test func everyCommandIsThereForAReflowableBook() {
        for command in ReaderCommand.allCases {
            #expect(BookCapabilities.reflowable.allows(command), "\(command)")
        }
    }

    @Test func formatCommandsFollowTheirCapability() {
        #expect(!none.allows(.biggerText))
        #expect(!none.allows(.smallerText))
        #expect(!none.allows(.find))
        #expect(!none.allows(.toggleHighlights))
        var text = none
        text.textSettings = true
        #expect(text.allows(.biggerText) && text.allows(.smallerText))
    }

    @Test func commandsEveryBookHasStayWhateverTheFormat() {
        for command: ReaderCommand in [.toggleTOC, .toggleMarker, .goToPage, .goToStart, .goToEnd, .goToMarker,
                                       .showLibrary, .toggleFullscreen, .showShortcuts] {
            #expect(none.allows(command), "\(command)")
        }
    }

    @Test func theBridgeSaysWhatAnEPUBOffers() throws {
        let json = #"{"search":true,"highlights":true,"textSettings":true,"zoom":false,"timeLeft":true,"spreads":true}"#
        #expect(try JSONDecoder().decode(BookCapabilities.self, from: Data(json.utf8)) == .reflowable)
    }
}
