import Foundation

/// How the characters of a text file are stored.
enum TextFileEncoding: String, Sendable {
    case utf8 = "UTF-8"
    case utf8BOM = "UTF-8 with BOM"
    case utf16LittleEndian = "UTF-16 LE"
    case utf16BigEndian = "UTF-16 BE"
    case windows1251 = "windows-1251"
    case windows1252 = "windows-1252"
    case cp866 = "CP866"

    /// Tells the encoding from the bytes; nil for a file that is not text. `previous` is what an
    /// older version of the file used: single-byte text that fits one table fits the others too.
    static func detect(_ data: Data, previous: TextFileEncoding? = nil) -> TextFileEncoding? {
        if data.starts(with: utf8BOMBytes) { return .utf8BOM }
        if data.starts(with: [0xFF, 0xFE]) { return .utf16LittleEndian }
        if data.starts(with: [0xFE, 0xFF]) { return .utf16BigEndian }
        if String(data: data, encoding: .utf8) != nil { return data.contains(0) ? nil : .utf8 }

        var lettersIn1251 = 0, lettersIn866 = 0, high = 0, neighbours = 0, wasHigh = false
        for byte in data {
            // Text of any single-byte encoding has none of these.
            if byte < 0x20, !(0x09...0x0D).contains(byte), byte != 0x1B { return nil }
            let isHigh = byte >= 0x80
            if isHigh {
                high += 1
                if wasHigh { neighbours += 1 }
                if byte >= 0xC0 || byte == 0xA8 || byte == 0xB8 { lettersIn1251 += 1 }
                if byte < 0xB0 || (0xE0...0xF1).contains(byte) { lettersIn866 += 1 }
            }
            wasHigh = isHigh
        }
        // Mostly UTF-8 with a few broken bytes: another table would turn all of it into garbage.
        let lossy = String(decoding: data, as: UTF8.self).unicodeScalars
        let broken = lossy.count { $0 == "\u{FFFD}" }
        guard broken * 2 > lossy.count(where: { $0.value >= 0x80 }) else { return nil }
        if let previous, previous.table != nil { return previous }
        // Cyrillic words are runs of high bytes; in Western text accents stand between ASCII letters.
        guard neighbours * 2 >= high else { return .windows1252 }
        return lettersIn866 > lettersIn1251 ? .cp866 : .windows1251
    }

    func decode(_ data: Data) -> String? {
        switch self {
        case .utf8: return String(data: data, encoding: .utf8)
        case .utf8BOM: return String(data: data.dropFirst(3), encoding: .utf8)
        case .utf16LittleEndian, .utf16BigEndian:
            guard data.count.isMultiple(of: 2) else { return nil }
            let bytes = [UInt8](data.dropFirst(2)), low = self == .utf16LittleEndian ? 0 : 1
            let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0 + low]) | UInt16(bytes[$0 + 1 - low]) << 8 }
            let text = String(decoding: units, as: UTF16.self)
            // An unpaired surrogate would not survive saving.
            return text.utf16.elementsEqual(units) ? text : nil
        case .windows1251, .windows1252, .cp866:
            guard let table else { return nil }
            var text = String.UnicodeScalarView()
            for byte in data { text.append(byte < 0x80 ? Unicode.Scalar(byte) : table[Int(byte) - 0x80]) }
            return String(text)
        }
    }

    /// The bytes of a file with this text, or the first character the encoding does not have.
    func encode(_ text: String) -> Result<Data, UnencodableCharacter> {
        switch self {
        case .utf8: return .success(Data(text.utf8))
        case .utf8BOM: return .success(Data(Self.utf8BOMBytes) + Data(text.utf8))
        case .utf16LittleEndian, .utf16BigEndian:
            let isLittle = self == .utf16LittleEndian
            var data = Data(isLittle ? [0xFF, 0xFE] : [0xFE, 0xFF])
            for unit in text.utf16 {
                let low = UInt8(unit & 0xFF), high = UInt8(unit >> 8)
                data.append(contentsOf: isLittle ? [low, high] : [high, low])
            }
            return .success(data)
        case .windows1251, .windows1252, .cp866:
            var codes: [Unicode.Scalar: UInt8] = [:]
            for (index, scalar) in (table ?? []).enumerated() { codes[scalar] = UInt8(index + 0x80) }
            var data = Data()
            for scalar in text.unicodeScalars {
                if scalar.value < 0x80 {
                    data.append(UInt8(scalar.value))
                } else if let code = codes[scalar] {
                    data.append(code)
                } else {
                    return .failure(UnencodableCharacter(character: Character(scalar)))
                }
            }
            return .success(data)
        }
    }

    struct UnencodableCharacter: Error { let character: Character }

    private static let utf8BOMBytes: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The characters of the bytes 0x80...0xFF.
    private var table: [Unicode.Scalar]? {
        switch self {
        case .utf8, .utf8BOM, .utf16LittleEndian, .utf16BigEndian: nil
        case .windows1251: Self.cyrillicWindows
        case .windows1252: Self.western
        case .cp866: Self.cyrillicDOS
        }
    }

    private static let cyrillicWindows = Array((
        "ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—\u{98}™љ›њќћџ\u{A0}ЎўЈ¤Ґ¦§Ё©Є«¬\u{AD}®Ї°±Ііґµ¶·ё№є»јЅѕї"
        + "АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдежзийклмнопрстуфхцчшщъыьэюя").unicodeScalars)
    private static let cyrillicDOS = Array((
        "АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдежзийклмноп░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀"
        + "рстуфхцчшщъыьэюяЁёЄєЇїЎў°∙·√№¤■\u{A0}").unicodeScalars)
    private static let western = Array(
        "€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8D}Ž\u{8F}\u{90}‘’“”•–—˜™š›œ\u{9D}žŸ".unicodeScalars) + (0xA0...0xFF).map { Unicode.Scalar(UInt8($0)) }
}

/// The lines of a text whose line endings differ, each with its own ending.
struct MixedLines {
    private(set) var lines: [String] = []
    /// The ending of each line; the last one has none.
    private(set) var endings: [String] = []

    /// Splits at everything the editor shows as a new line: LF, CRLF, CR, VT, FF, NEL, LS and PS.
    init(_ text: String) {
        var line = String.UnicodeScalarView()
        var afterCR = false
        func isBreak(_ scalar: Unicode.Scalar) -> Bool {
            (0x0A...0x0D).contains(scalar.value) || [0x85, 0x2028, 0x2029].contains(scalar.value)
        }
        for scalar in text.unicodeScalars {
            if scalar == "\n", afterCR {
                endings[endings.count - 1] = "\r\n"
            } else if isBreak(scalar) {
                lines.append(String(line))
                endings.append(String(scalar))
                line = .init()
            } else {
                line.append(scalar)
            }
            afterCR = scalar == "\r"
        }
        lines.append(String(line))
        endings.append("")
    }

    /// `text` (with "\n" between lines) with the endings its unchanged lines had. New and changed
    /// lines get the ending most lines have.
    func restoringEndings(in text: String) -> String {
        let new = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(Substring($0)) }
        let counts = Dictionary(endings.filter { ["\n", "\r\n", "\r"].contains($0) }.map { ($0, 1) }, uniquingKeysWith: +)
        let usual = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "\n"
        var result = [String](repeating: usual, count: new.count)
        var start = 0
        while start < min(new.count, lines.count), new[start] == lines[start] {
            result[start] = endings[start]
            start += 1
        }
        var tail = 0
        while tail < min(new.count, lines.count) - start, new[new.count - 1 - tail] == lines[lines.count - 1 - tail] {
            result[new.count - 1 - tail] = endings[lines.count - 1 - tail]
            tail += 1
        }
        // Between several edits the unchanged lines are found by comparing; not in huge parts, where it takes long.
        let oldPart = lines[start..<(lines.count - tail)], newPart = new[start..<(new.count - tail)]
        if oldPart.count <= 5_000, newPart.count <= 5_000 {
            var removed: Set<Int> = [], inserted: Set<Int> = []
            for change in Array(newPart).difference(from: Array(oldPart)) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
            let kept = zip(oldPart.indices.filter { !removed.contains($0 - start) }, newPart.indices.filter { !inserted.contains($0 - start) })
            for (old, new) in kept { result[new] = endings[old] }
        }
        var joined = ""
        for (index, line) in new.enumerated() {
            joined += line
            // What was the last line may have others after it now.
            if index < new.count - 1 { joined += result[index].isEmpty ? usual : result[index] }
        }
        return joined
    }
}
