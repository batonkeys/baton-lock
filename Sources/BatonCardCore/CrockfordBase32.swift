import Foundation

public enum CrockfordBase32Error: Error, LocalizedError, Equatable {
    case invalidLength
    case invalidCharacter(Character)
    case nonZeroPaddingBits

    public var errorDescription: String? {
        switch self {
        case .invalidLength: return "Invalid Crockford Base32 length."
        case .invalidCharacter(let ch): return "Invalid Crockford Base32 character '\(ch)'."
        case .nonZeroPaddingBits: return "Non-zero Crockford Base32 padding bits."
        }
    }
}

/// Crockford Base32 codec (uppercase, no padding, aliases O->0, I/L->1)
/// matching batonkey/cards/lib/crockford.js byte-for-byte.
public enum CrockfordBase32 {
    public static let alphabet: [Character] = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    private static let decodeMap: [UInt8: UInt8] = {
        var map: [UInt8: UInt8] = [:]
        for (i, ch) in alphabet.enumerated() {
            let ascii = ch.asciiValue!
            map[ascii] = UInt8(i)
            if ascii >= 65 && ascii <= 90 {
                map[ascii + 32] = UInt8(i)
            }
        }
        map[UInt8(ascii: "O")] = 0
        map[UInt8(ascii: "o")] = 0
        map[UInt8(ascii: "I")] = 1
        map[UInt8(ascii: "i")] = 1
        map[UInt8(ascii: "L")] = 1
        map[UInt8(ascii: "l")] = 1
        return map
    }()

    public static func encode(_ bytes: [UInt8]) -> String {
        var out = ""
        out.reserveCapacity((bytes.count * 8 + 4) / 5)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                let idx = Int((buffer >> bits) & 31)
                out.append(alphabet[idx])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 {
            let idx = Int((buffer << (5 - bits)) & 31)
            out.append(alphabet[idx])
        }
        return out
    }

    public static func decode(_ text: String) throws -> [UInt8] {
        let count = text.count
        let leftover = (count * 5) % 8
        if leftover >= 5 {
            throw CrockfordBase32Error.invalidLength
        }
        var out: [UInt8] = []
        out.reserveCapacity((count * 5) / 8)
        var buffer: UInt32 = 0
        var bits = 0
        for ch in text {
            guard let ascii = ch.asciiValue, let v = decodeMap[ascii] else {
                throw CrockfordBase32Error.invalidCharacter(ch)
            }
            buffer = (buffer << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xff))
            }
            buffer &= (1 << bits) - 1
        }
        if buffer != 0 {
            throw CrockfordBase32Error.nonZeroPaddingBits
        }
        return out
    }
}
