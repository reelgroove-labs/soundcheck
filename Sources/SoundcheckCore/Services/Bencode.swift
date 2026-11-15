import Foundation

enum BencodeError: LocalizedError {
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .malformed(let reason): return "Malformed bencode data: \(reason)"
        }
    }
}

/// A decoded bencode value — the encoding .torrent files are written in.
/// Only decoding is needed here: torrents are created by shelling out to
/// mktorrent, never assembled by hand, so there's no encoder counterpart.
indirect enum BencodeValue {
    case integer(Int)
    case string(Data)
    case list([BencodeValue])
    case dictionary([String: BencodeValue])

    var asString: String? {
        guard case .string(let data) = self else { return nil }
        return String(data: data, encoding: .utf8)
    }
    var asData: Data? {
        guard case .string(let data) = self else { return nil }
        return data
    }
    var asInt: Int? {
        guard case .integer(let value) = self else { return nil }
        return value
    }
    var asList: [BencodeValue]? {
        guard case .list(let value) = self else { return nil }
        return value
    }
    var asDictionary: [String: BencodeValue]? {
        guard case .dictionary(let value) = self else { return nil }
        return value
    }
    subscript(key: String) -> BencodeValue? { asDictionary?[key] }
}

enum BencodeDecoder {
    static func decode(_ data: Data) throws -> BencodeValue {
        var index = data.startIndex
        let value = try parseValue(data, &index, depth: 0)
        guard index == data.endIndex else { throw BencodeError.malformed("trailing data") }
        return value
    }

    private static func parseValue(_ data: Data, _ index: inout Data.Index, depth: Int) throws -> BencodeValue {
        guard depth < 128 else { throw BencodeError.malformed("nesting limit exceeded") }
        guard index < data.endIndex else { throw BencodeError.malformed("unexpected end of data") }
        switch data[index] {
        case UInt8(ascii: "i"): return .integer(try parseInteger(data, &index))
        case UInt8(ascii: "l"): return .list(try parseList(data, &index, depth: depth))
        case UInt8(ascii: "d"): return .dictionary(try parseDictionary(data, &index, depth: depth))
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return .string(try parseString(data, &index))
        default: throw BencodeError.malformed("unexpected byte at offset \(data.distance(from: data.startIndex, to: index))")
        }
    }

    private static func parseInteger(_ data: Data, _ index: inout Data.Index) throws -> Int {
        index = data.index(after: index) // skip 'i'
        let start = index
        while index < data.endIndex, data[index] != UInt8(ascii: "e") {
            index = data.index(after: index)
        }
        guard index < data.endIndex else { throw BencodeError.malformed("unterminated integer") }
        guard let string = String(data: data[start..<index], encoding: .ascii), let value = Int(string) else {
            throw BencodeError.malformed("invalid integer")
        }
        index = data.index(after: index) // skip 'e'
        return value
    }

    private static func parseString(_ data: Data, _ index: inout Data.Index) throws -> Data {
        let start = index
        while index < data.endIndex, data[index] != UInt8(ascii: ":") {
            index = data.index(after: index)
        }
        guard index < data.endIndex else { throw BencodeError.malformed("unterminated string length") }
        guard let lengthString = String(data: data[start..<index], encoding: .ascii), let length = Int(lengthString), length >= 0 else {
            throw BencodeError.malformed("invalid string length")
        }
        index = data.index(after: index) // skip ':'
        guard data.distance(from: index, to: data.endIndex) >= length else {
            throw BencodeError.malformed("string length exceeds available data")
        }
        let end = data.index(index, offsetBy: length)
        let result = data[index..<end]
        index = end
        return result
    }

    private static func parseList(_ data: Data, _ index: inout Data.Index, depth: Int) throws -> [BencodeValue] {
        index = data.index(after: index) // skip 'l'
        var result: [BencodeValue] = []
        while index < data.endIndex, data[index] != UInt8(ascii: "e") {
            result.append(try parseValue(data, &index, depth: depth + 1))
        }
        guard index < data.endIndex else { throw BencodeError.malformed("unterminated list") }
        index = data.index(after: index) // skip 'e'
        return result
    }

    private static func parseDictionary(_ data: Data, _ index: inout Data.Index, depth: Int) throws -> [String: BencodeValue] {
        index = data.index(after: index) // skip 'd'
        var result: [String: BencodeValue] = [:]
        while index < data.endIndex, data[index] != UInt8(ascii: "e") {
            let keyData = try parseString(data, &index)
            guard let key = String(data: keyData, encoding: .utf8) else {
                throw BencodeError.malformed("dictionary key isn't valid UTF-8")
            }
            guard result[key] == nil else { throw BencodeError.malformed("duplicate dictionary key") }
            result[key] = try parseValue(data, &index, depth: depth + 1)
        }
        guard index < data.endIndex else { throw BencodeError.malformed("unterminated dictionary") }
        index = data.index(after: index) // skip 'e'
        return result
    }
}
