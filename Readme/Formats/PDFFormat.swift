import Foundation

/// PDF: pages of a set size, drawn by PDF.js. Before a web view sees one, this tells a PDF from a
/// file that only has the name, and refuses one locked by anything but the standard password
/// handler (Adobe ADEPT and the like). A user password is found when the web adapter opens it.
struct PDFFormat: BookFormat {
    let id = "pdf"
    let name = "PDF document"
    let extensions = ["pdf"]
    let mimeTypes = ["application/pdf"]
    let utType = "com.adobe.pdf"
    let handlerRank = HandlerRank.alternate
    /// `%PDF-` anywhere in the first 1,024 bytes, as readers allow junk before it.
    let magic = [Magic(offset: 0, within: 1019, bytes: Array("%PDF-".utf8))]
    let storedExtension = "pdf"
    let bundleEntry = "book.pdf"
    let layout = BookLayout.fixed

    /// How much of each end of the file is searched for the trailer's `/Encrypt`.
    static let window = 1 << 20
    /// How much of an object is read for its dictionary.
    private static let objectLimit = 4096

    /// Throws `.notABook` for a file with no `%PDF-` header, and `.copyProtected` for one whose
    /// encryption dictionary names a handler other than `/Standard`, or none. A file that can't be
    /// read is `.unreadable`.
    func inspect(_ url: URL) throws(ImportError) {
        guard FileManager.default.isReadableFile(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url)
        else { throw .unreadable }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil,
              let head = try? handle.read(upToCount: Self.window)
        else { throw .unreadable }
        guard sniff(header: head.prefix(magic[0].span)) else { throw .notABook }
        var tail = Data()
        if size > UInt64(head.count) {
            let start = max(UInt64(head.count), size - UInt64(Self.window))
            guard (try? handle.seek(toOffset: start)) != nil, let read = try? handle.readToEnd() else { throw .unreadable }
            tail = read
        }
        let references = Self.encryptReferences(in: tail) + Self.encryptReferences(in: head)
        for reference in references {
            let dictionary: Data?
            switch reference {
            case .inline(let data): dictionary = data
            case .object(let number, let generation):
                dictionary = Self.object(number, generation, in: [tail, head])
                    ?? (try? Data(contentsOf: url, options: .alwaysMapped)).flatMap { Self.object(number, generation, in: [$0]) }
            }
            // An encryption dictionary that can't be found is left to PDF.js, which refuses what it
            // can't decrypt.
            guard let dictionary else { continue }
            if Self.filter(of: dictionary) != "Standard" { throw .copyProtected }
        }
    }

    func cleanTitle(_ title: String?, fileName: String) -> String {
        PDFTitle.clean(title, fileName: fileName)
    }

    enum EncryptReference: Equatable {
        case inline(Data)
        case object(Int, Int)
    }

    /// Every `/Encrypt` key in `data`, with what it points at.
    static func encryptReferences(in data: Data) -> [EncryptReference] {
        let key = Data("/Encrypt".utf8)
        var found: [EncryptReference] = []
        var from = data.startIndex
        while let range = data.range(of: key, in: from..<data.endIndex) {
            from = range.upperBound
            var index = skipSpace(data, range.upperBound)
            guard index < data.endIndex else { break }
            // `/EncryptMetadata` and other longer names aren't the key.
            if index == range.upperBound, !isDelimiter(data[index]) { continue }
            if data[index...].starts(with: Data("<<".utf8)) {
                if let dictionary = balancedDictionary(data, at: index) { found.append(.inline(dictionary)) }
                continue
            }
            guard let (number, afterNumber) = integer(data, index) else { continue }
            index = skipSpace(data, afterNumber)
            guard let (generation, afterGeneration) = integer(data, index) else { continue }
            index = skipSpace(data, afterGeneration)
            guard index < data.endIndex, data[index] == UInt8(ascii: "R") else { continue }
            found.append(.object(number, generation))
        }
        return found
    }

    /// The dictionary of object `number generation obj` in the first of `sources` that has it.
    static func object(_ number: Int, _ generation: Int, in sources: [Data]) -> Data? {
        let header = Data("\(number) \(generation) obj".utf8)
        for data in sources {
            var from = data.startIndex
            while let range = data.range(of: header, in: from..<data.endIndex) {
                from = range.upperBound
                // `19 0 obj` isn't `9 0 obj`.
                if range.lowerBound > data.startIndex, isDigit(data[range.lowerBound - 1]) { continue }
                let start = skipSpace(data, range.upperBound)
                let end = min(data.endIndex, start + objectLimit)
                if let dictionary = balancedDictionary(data.subdata(in: start..<end), at: 0) { return dictionary }
            }
        }
        return nil
    }

    /// The name after `/Filter` at the dictionary's own level, or nil if it has none.
    static func filter(of dictionary: Data) -> String? {
        let bytes = [UInt8](dictionary)
        var depth = 0
        var index = 0
        let key = Array("/Filter".utf8)
        while index < bytes.count {
            if let after = afterString(bytes, index) { index = after; continue }
            if bytes[index...].starts(with: [0x3C, 0x3C]) { depth += 1; index += 2; continue }
            if bytes[index...].starts(with: [0x3E, 0x3E]) { depth -= 1; index += 2; continue }
            if depth == 1, bytes[index...].starts(with: key) {
                var at = index + key.count
                while at < bytes.count, isSpace(bytes[at]) { at += 1 }
                guard at < bytes.count, bytes[at] == UInt8(ascii: "/") else { return nil }
                at += 1
                let start = at
                while at < bytes.count, !isDelimiter(bytes[at]), !isSpace(bytes[at]) { at += 1 }
                return String(decoding: bytes[start..<at], as: UTF8.self)
            }
            index += 1
        }
        return nil
    }

    /// The `<< … >>` starting at `index`, nested dictionaries and all, or nil if it doesn't close.
    private static func balancedDictionary(_ data: Data, at offset: Int) -> Data? {
        let bytes = [UInt8](data)
        var index = offset
        guard bytes[index...].starts(with: [0x3C, 0x3C]) else { return nil }
        var depth = 0
        while index + 1 < bytes.count {
            if let after = afterString(bytes, index) { index = after; continue }
            if bytes[index] == 0x3C, bytes[index + 1] == 0x3C { depth += 1; index += 2; continue }
            if bytes[index] == 0x3E, bytes[index + 1] == 0x3E {
                depth -= 1
                index += 2
                if depth == 0 { return Data(bytes[offset..<index]) }
                continue
            }
            index += 1
        }
        return nil
    }

    /// Where a string starting at `index` ends: a literal `( … )`, its brackets nested and `\`
    /// escaping the next byte, or a hex `< … >` (one `<`, not a dictionary's `<<`). Nil when no
    /// string starts there. The standard handler's `/O` and `/U` are raw bytes in such strings, and
    /// can hold `<<` or `>>`, which mustn't count as a dictionary's brackets. One that doesn't close
    /// runs to the end.
    private static func afterString(_ bytes: [UInt8], _ index: Int) -> Int? {
        if bytes[index] == UInt8(ascii: "(") {
            var depth = 0
            var at = index
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\\"): at += 1
                case UInt8(ascii: "("): depth += 1
                case UInt8(ascii: ")"):
                    depth -= 1
                    if depth == 0 { return at + 1 }
                default: break
                }
                at += 1
            }
            return bytes.count
        }
        if bytes[index] == 0x3C, index + 1 >= bytes.count || bytes[index + 1] != 0x3C {
            var at = index + 1
            while at < bytes.count, bytes[at] != 0x3E { at += 1 }
            return min(bytes.count, at + 1)
        }
        return nil
    }

    private static func skipSpace(_ data: Data, _ index: Data.Index) -> Data.Index {
        var index = index
        while index < data.endIndex, isSpace(data[index]) { index += 1 }
        return index
    }

    private static func integer(_ data: Data, _ index: Data.Index) -> (Int, Data.Index)? {
        var end = index
        while end < data.endIndex, isDigit(data[end]) { end += 1 }
        guard end > index, let value = Int(String(decoding: data[index..<end], as: UTF8.self)) else { return nil }
        return (value, end)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isSpace(_ byte: UInt8) -> Bool { [0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20].contains(byte) }
    private static func isDelimiter(_ byte: UInt8) -> Bool { Array("()<>[]{}/%".utf8).contains(byte) || isSpace(byte) }
}
