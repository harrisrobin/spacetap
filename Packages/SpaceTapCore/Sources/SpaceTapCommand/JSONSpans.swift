import Foundation

/// Where each value of a JSON text sits, so an edit can splice in or cut out
/// one value and leave every other byte as it was. Strict JSON only: a file
/// with comments or trailing commas is refused rather than guessed at.
struct JSONSpans {
    struct Member {
        let key: String
        /// The key's opening quote.
        let keyStart: Int
        let value: Value
    }

    indirect enum Kind {
        case object([Member])
        case array([Value])
        case scalar
    }

    struct Value {
        /// Byte offsets into the UTF-8 text: the first byte, and one past the last.
        let start: Int
        let end: Int
        let kind: Kind

        var members: [Member]? { if case let .object(members) = kind { members } else { nil } }
        var elements: [Value]? { if case let .array(elements) = kind { elements } else { nil } }

        func member(_ key: String) -> Member? { members?.first { $0.key == key } }
    }

    enum Failure: Error { case notJSON }

    let bytes: [UInt8]

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    /// The whole text's one value.
    func root() throws -> Value {
        var index = 0
        let value = try parseValue(&index)
        skipSpace(&index)
        guard index == bytes.count else { throw Failure.notJSON }
        return value
    }

    func text(_ start: Int, _ end: Int) -> String {
        String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private func skipSpace(_ index: inout Int) {
        while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
    }

    private func parseValue(_ index: inout Int) throws -> Value {
        skipSpace(&index)
        guard index < bytes.count else { throw Failure.notJSON }
        let start = index
        switch bytes[index] {
        case UInt8(ascii: "{"):
            index += 1
            var members: [Member] = []
            skipSpace(&index)
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return Value(start: start, end: index, kind: .object(members))
            }
            while true {
                skipSpace(&index)
                let keyStart = index
                let key = try parseString(&index)
                skipSpace(&index)
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw Failure.notJSON }
                index += 1
                members.append(Member(key: key, keyStart: keyStart, value: try parseValue(&index)))
                skipSpace(&index)
                guard index < bytes.count else { throw Failure.notJSON }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                guard bytes[index] == UInt8(ascii: "}") else { throw Failure.notJSON }
                index += 1
                return Value(start: start, end: index, kind: .object(members))
            }
        case UInt8(ascii: "["):
            index += 1
            var elements: [Value] = []
            skipSpace(&index)
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                index += 1
                return Value(start: start, end: index, kind: .array(elements))
            }
            while true {
                elements.append(try parseValue(&index))
                skipSpace(&index)
                guard index < bytes.count else { throw Failure.notJSON }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                guard bytes[index] == UInt8(ascii: "]") else { throw Failure.notJSON }
                index += 1
                return Value(start: start, end: index, kind: .array(elements))
            }
        case UInt8(ascii: "\""):
            _ = try parseString(&index)
            return Value(start: start, end: index, kind: .scalar)
        default:
            // A number, true, false or null: checked by the system parser below.
            while index < bytes.count, !",]} \n\r\t".utf8.contains(bytes[index]) { index += 1 }
            let token = Data(bytes[start..<index])
            guard !token.isEmpty, (try? JSONSerialization.jsonObject(with: token, options: .fragmentsAllowed)) != nil else {
                throw Failure.notJSON
            }
            return Value(start: start, end: index, kind: .scalar)
        }
    }

    private func parseString(_ index: inout Int) throws -> String {
        guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw Failure.notJSON }
        let start = index
        index += 1
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\\"): index += 2
            case UInt8(ascii: "\""):
                index += 1
                let literal = Data(bytes[start..<index])
                guard let value = try? JSONSerialization.jsonObject(with: literal, options: .fragmentsAllowed) as? String else {
                    throw Failure.notJSON
                }
                return value
            case 0x00...0x1F: throw Failure.notJSON
            default: index += 1
            }
        }
        throw Failure.notJSON
    }
}
