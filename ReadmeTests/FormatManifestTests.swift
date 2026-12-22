import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

private func resource(_ name: String, _ ext: String) throws -> URL {
    try #require(Bundle(for: FixtureToken.self).url(forResource: name, withExtension: ext))
}

/// One entry of `Readme/Formats/formats.json`. See `docs/formats.md`.
struct FormatEntry: Decodable, Equatable {
    struct MagicEntry: Decodable, Equatable {
        var offset: Int
        var within: Int?
        var bytes: String
    }

    var id: String
    var name: String
    var extensions: [String]
    var mimeTypes: [String]
    var utType: String
    var handlerRank: String
    var magic: [MagicEntry]
    var storedExtension: String
    var bundleEntry: String
    var layout: String
    var capabilities: BookCapabilities

    static func manifest() throws -> [FormatEntry] {
        struct File: Decodable { var formats: [FormatEntry] }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: resource("formats", "json"))).formats
    }

    /// Every way `format` and this entry differ, as `field: native vs manifest`. Empty when they agree.
    func differences(from format: any BookFormat) -> [String] {
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        var found: [String] = []
        func check<T: Equatable>(_ field: String, _ native: T, _ listed: T) {
            if native != listed { found.append("\(id).\(field): \(native) vs \(listed)") }
        }
        check("id", format.id, id)
        check("name", format.name, name)
        check("extensions", format.extensions, extensions)
        check("mimeTypes", format.mimeTypes, mimeTypes)
        check("utType", format.utType, utType)
        check("handlerRank", format.handlerRank.rawValue, handlerRank)
        check("magic", format.magic.map { "\($0.offset)+\($0.within):\(hex($0.bytes))" },
              magic.map { "\($0.offset)+\($0.within ?? 0):\($0.bytes.lowercased())" })
        check("storedExtension", format.storedExtension, storedExtension)
        check("bundleEntry", format.bundleEntry, bundleEntry)
        check("layout", format.layout.rawValue, layout)
        return found
    }
}

/// The registry, the app's file associations and the Windows installer and package all say what
/// `formats.json` says.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct FormatManifestTests {
    @Test func theRegistryIsTheManifest() throws {
        let manifest = try FormatEntry.manifest()
        #expect(BookFormats.standard.all.map(\.id) == manifest.map(\.id))
        for (format, entry) in zip(BookFormats.standard.all, manifest) {
            #expect(entry.differences(from: format) == [])
        }
    }

    @Test func entriesAreWellFormed() throws {
        let manifest = try FormatEntry.manifest()
        #expect(Set(manifest.map(\.id)).count == manifest.count)
        #expect(Set(manifest.flatMap(\.extensions)).count == manifest.flatMap(\.extensions).count)
        for entry in manifest {
            #expect(entry.extensions.allSatisfy { $0 == $0.lowercased() && !$0.hasPrefix(".") }, "\(entry.id)")
            #expect(!entry.mimeTypes.isEmpty, "\(entry.id)")
            #expect(["default", "alternate"].contains(entry.handlerRank), "\(entry.id)")
            #expect(["reflowable", "fixed"].contains(entry.layout), "\(entry.id)")
            #expect(entry.magic.allSatisfy { !$0.bytes.isEmpty && $0.bytes.count.isMultiple(of: 2) }, "\(entry.id)")
            #expect(entry.bundleEntry == "book." + entry.storedExtension, "\(entry.id)")
        }
    }

    /// The app's own Info.plist, as built from project.yml: a document type per format, by its UTI
    /// and handler rank, and none for a format that isn't listed.
    @Test func theMacOpensWhatTheManifestLists() throws {
        let manifest = try FormatEntry.manifest()
        let types = try #require(Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        let books = types.filter { ($0["LSItemContentTypes"] as? [String]) != ["com.rajanchavda.Readme.library"] }
        let listed = books.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        #expect(Set(listed) == Set(manifest.map(\.utType)))
        for entry in manifest {
            let type = books.first { ($0["LSItemContentTypes"] as? [String] ?? []).contains(entry.utType) }
            #expect(type?["LSHandlerRank"] as? String == entry.handlerRank.capitalized, "\(entry.id)")
            #expect(type?["CFBundleTypeRole"] as? String == "Viewer", "\(entry.id)")
        }
    }

    /// The Windows package: a file type association per format, each extension with its MIME type.
    @Test func theWindowsPackageOpensWhatTheManifestLists() throws {
        let manifest = try FormatEntry.manifest()
        let xml = try XMLDocument(contentsOf: resource("Package", "appxmanifest"))
        let associations = try xml.nodes(forXPath: "//*[local-name()='FileTypeAssociation']").compactMap { $0 as? XMLElement }
            .filter { $0.attribute(forName: "Name")?.stringValue != "readmelibrary" }
        var types: [String: String] = [:]
        var names: [String: String] = [:]
        for association in associations {
            let name = try association.nodes(forXPath: "*[local-name()='DisplayName']").first?.stringValue
            for fileType in try association.nodes(forXPath: ".//*[local-name()='FileType']").compactMap({ $0 as? XMLElement }) {
                let ext = String((fileType.stringValue ?? "").dropFirst())
                types[ext] = fileType.attribute(forName: "ContentType")?.stringValue
                names[ext] = name
            }
        }
        #expect(Set(types.keys) == Set(manifest.flatMap(\.extensions)))
        for entry in manifest {
            for ext in entry.extensions {
                #expect(types[ext] == entry.mimeTypes.first, "\(ext)")
                #expect(names[ext] == entry.name, "\(ext)")
            }
        }
    }

    /// The Windows installer: each extension in Open With, Default apps and the app's capabilities,
    /// and never made Readme's outright.
    @Test func theWindowsInstallerOffersWhatTheManifestLists() throws {
        let manifest = try FormatEntry.manifest()
        let script = try String(contentsOf: resource("Readme", "iss"), encoding: .utf8)
        let lines = script.split(separator: "\n").map(String.init).filter { $0.hasPrefix("Root: HKA;") }
        func has(_ parts: String...) -> Bool { lines.contains { line in parts.allSatisfy(line.contains) } }
        let offered = lines.compactMap { line -> String? in
            guard line.contains("\\OpenWithProgids\""), let start = line.range(of: "Software\\Classes\\.") else { return nil }
            return String(line[start.upperBound...].prefix { $0 != "\\" })
        }.filter { $0 != "readmelibrary" }
        #expect(Set(offered) == Set(manifest.flatMap(\.extensions)))
        for entry in manifest {
            for ext in entry.extensions {
                let progID = "Readme.\(ext)"
                #expect(has("Subkey: \"Software\\Classes\\\(progID)\";", "ValueData: \"\(entry.name)\""), "\(ext)")
                #expect(has("Software\\Classes\\\(progID)\\shell\\open\\command"), "\(ext)")
                #expect(has("Software\\Classes\\.\(ext)\\OpenWithProgids", "ValueName: \"\(progID)\""), "\(ext)")
                #expect(has("Readme.exe\\SupportedTypes", "ValueName: \".\(ext)\""), "\(ext)")
                #expect(has("Capabilities\\FileAssociations", "ValueName: \".\(ext)\"", "ValueData: \"\(progID)\""), "\(ext)")
                #expect(!has("Subkey: \"Software\\Classes\\.\(ext)\";"), "\(ext) is never taken over")
            }
        }
    }

    /// The web adapter says what the manifest says: an EPUB opens as `epub`, with its capabilities.
    @Test func theWebAdapterIsTheManifest() async throws {
        let entry = try #require(try FormatEntry.manifest().first { $0.id == "epub" })
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = BookWebView(frame: frame)
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        _ = try await view.open(fixture("long.epub"), at: nil)
        let info = try #require(await view.info())
        #expect(info.format == entry.id)
        #expect(info.capabilities == entry.capabilities)
        #expect(info.title == "Long Fixture Book")
    }
}
