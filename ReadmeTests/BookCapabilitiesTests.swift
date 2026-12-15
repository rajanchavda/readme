import Foundation
import Testing
@testable import Readme

@Suite struct BookCapabilitiesTests {
    private let none = BookCapabilities(
        search: false, highlights: false, textSettings: false, zoom: false, timeLeft: false, spreads: false)

    @Test func everyCommandButZoomIsThereForAReflowableBook() {
        for command in ReaderCommand.allCases {
            let isZoom = command == .fitPage || command == .fitWidth
            #expect(BookCapabilities.reflowable.allows(command) == !isZoom, "\(command)")
        }
    }

    /// A book of fixed pages zooms with the text size commands, and has fit page and fit width.
    @Test func zoomTakesTheTextSizeCommandsAndFits() {
        var zoom = none
        zoom.zoom = true
        for command: ReaderCommand in [.biggerText, .smallerText, .fitPage, .fitWidth] {
            #expect(zoom.allows(command), "\(command)")
            #expect(!none.allows(command), "\(command)")
        }
        #expect(zoom.zoomsInsteadOfText)
        #expect(!BookCapabilities.reflowable.zoomsInsteadOfText)
        #expect(ReaderCommand.biggerText.title(for: zoom) == "Zoom In")
        #expect(ReaderCommand.smallerText.title(for: zoom) == "Zoom Out")
        #expect(ReaderCommand.biggerText.title(for: .reflowable) == "Bigger Text")
        #expect(ReaderCommand.fitPage.title(for: zoom) == "Fit Page")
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
