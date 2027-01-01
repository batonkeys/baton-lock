import CommonCrypto
import Foundation
import Security

/// WinZip AE-2 (AES-256) cryptographic primitives using only Apple's system
/// CommonCrypto and Security frameworks (zero third-party dependencies).
///
/// Spec reference: WinZip AES Encryption Information (AE-1 / AE-2).
/// - PBKDF2-HMAC-SHA1, 1000 iterations, 16-byte salt -> 32B AES key + 32B HMAC key + 2B PVV
/// - AES-256-CTR with 128-bit little-endian counter starting at 1
/// - HMAC-SHA1 over ciphertext, truncated to the first 10 bytes (80-bit auth code)
public enum WinZipAESError: Error, LocalizedError, Equatable {
    case randomGenerationFailed(OSStatus)
    case keyDerivationFailed(Int32)
    case cryptorInitFailed(Int32)
    case cryptorUpdateFailed(Int32)
    case emptyPassword
    case wrongPassword
    case authenticationFailed

    public var errorDescription: String? {
        switch self {
        case .randomGenerationFailed: return "Could not generate cryptographic random bytes."
        case .keyDerivationFailed: return "Could not derive encryption keys from passphrase."
        case .cryptorInitFailed, .cryptorUpdateFailed: return "AES-256 encryption failed."
        case .emptyPassword: return "Enter a passphrase first."
        case .wrongPassword: return "That passphrase doesn't match this archive."
        case .authenticationFailed: return "Archive verification failed. The passphrase may be wrong or the file may be damaged."
        }
    }
}

public enum WinZipAES {
    public static let saltLength = 16
    public static let keyLength = 32
    public static let pvvLength = 2
    public static let macLength = 10
    public static let pbkdf2Iterations: UInt32 = 1000

    public struct DerivedKeys {
        public var encryptionKey: [UInt8]
        public var hmacKey: [UInt8]
        public var pvv: [UInt8]

        public mutating func zeroize() {
            WinZipAES.zeroize(&encryptionKey)
            WinZipAES.zeroize(&hmacKey)
            WinZipAES.zeroize(&pvv)
        }
    }

    public static func randomSalt() throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: saltLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw WinZipAESError.randomGenerationFailed(status)
        }
        return bytes
    }

    public static func deriveKeys(password: String, salt: [UInt8]) throws -> DerivedKeys {
        var pwBytes = Array(password.utf8)
        defer { zeroize(&pwBytes) }
        guard !pwBytes.isEmpty else { throw WinZipAESError.emptyPassword }

        let total = keyLength * 2 + pvvLength
        var derived = [UInt8](repeating: 0, count: total)
        defer { zeroize(&derived) }

        let status: Int32 = pwBytes.withUnsafeBytes { pwPtr in
            salt.withUnsafeBytes { saltPtr in
                derived.withUnsafeMutableBytes { outPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwPtr.bindMemory(to: Int8.self).baseAddress,
                        pwBytes.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        pbkdf2Iterations,
                        outPtr.bindMemory(to: UInt8.self).baseAddress,
                        total
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw WinZipAESError.keyDerivationFailed(status)
        }

        return DerivedKeys(
            encryptionKey: Array(derived[0..<keyLength]),
            hmacKey: Array(derived[keyLength..<(keyLength * 2)]),
            pvv: Array(derived[(keyLength * 2)..<total])
        )
    }

    public static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    public static func zeroize(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                memset_s(base, ptr.count, 0, ptr.count)
            }
        }
    }
}

/// Streaming WinZip AES-256-CTR cipher (128-bit little-endian counter starting at 1).
/// Encryption and decryption are identical XOR keystream operations.
public final class WinZipAES256CTR {
    private var cryptor: CCCryptorRef?
    private var counter = [UInt8](repeating: 0, count: 16)
    private var keystream = [UInt8](repeating: 0, count: 16)
    private var keystreamOffset = 16 // forces generation on first byte

    public init(key: [UInt8]) throws {
        precondition(key.count == WinZipAES.keyLength)
        counter[0] = 1 // WinZip CTR starts at 1 (little-endian)
        var ref: CCCryptorRef?
        let status = key.withUnsafeBytes { ptr in
            CCCryptorCreate(
                CCOperation(kCCEncrypt),
                CCAlgorithm(kCCAlgorithmAES),
                CCOptions(kCCOptionECBMode),
                ptr.baseAddress,
                key.count,
                nil,
                &ref
            )
        }
        guard status == kCCSuccess, let created = ref else {
            throw WinZipAESError.cryptorInitFailed(status)
        }
        self.cryptor = created
    }

    deinit {
        if let ref = cryptor {
            CCCryptorRelease(ref)
        }
        WinZipAES.zeroize(&counter)
        WinZipAES.zeroize(&keystream)
    }

    /// Transforms `buffer` in place (encrypts or decrypts).
    public func processInPlace(_ buffer: inout [UInt8]) throws {
        guard !buffer.isEmpty, let cryptor else { return }
        var idx = 0
        let count = buffer.count

        // Consume any remaining bytes in the partial keystream block.
        while idx < count && keystreamOffset < 16 {
            buffer[idx] ^= keystream[keystreamOffset]
            idx += 1
            keystreamOffset += 1
        }

        // Batch-generate full 16-byte keystream blocks (up to 256 blocks = 4 KB per ECB call).
        let remainingFullBlocks = (count - idx) / 16
        if remainingFullBlocks > 0 {
            let maxBatchBlocks = 256
            var batchCounters = [UInt8](repeating: 0, count: min(remainingFullBlocks, maxBatchBlocks) * 16)
            var batchKeystream = [UInt8](repeating: 0, count: batchCounters.count)
            defer {
                WinZipAES.zeroize(&batchCounters)
                WinZipAES.zeroize(&batchKeystream)
            }

            var blocksLeft = remainingFullBlocks
            while blocksLeft > 0 {
                let n = min(blocksLeft, maxBatchBlocks)
                let byteLen = n * 16
                for b in 0..<n {
                    let base = b * 16
                    for k in 0..<16 { batchCounters[base + k] = counter[k] }
                    incrementCounter()
                }
                var outLen = 0
                let status = CCCryptorUpdate(cryptor, batchCounters, byteLen, &batchKeystream, byteLen, &outLen)
                guard status == kCCSuccess, outLen == byteLen else {
                    throw WinZipAESError.cryptorUpdateFailed(status)
                }
                for j in 0..<byteLen {
                    buffer[idx + j] ^= batchKeystream[j]
                }
                idx += byteLen
                blocksLeft -= n
            }
        }

        // Trailing partial block (< 16 bytes).
        if idx < count {
            var outLen = 0
            let status = CCCryptorUpdate(cryptor, counter, 16, &keystream, 16, &outLen)
            guard status == kCCSuccess, outLen == 16 else {
                throw WinZipAESError.cryptorUpdateFailed(status)
            }
            incrementCounter()
            keystreamOffset = 0
            while idx < count {
                buffer[idx] ^= keystream[keystreamOffset]
                idx += 1
                keystreamOffset += 1
            }
        }
    }

    @inline(__always)
    private func incrementCounter() {
        for i in 0..<16 {
            counter[i] &+= 1
            if counter[i] != 0 { break }
        }
    }
}

/// Streaming HMAC-SHA1-80 authenticator for WinZip AES ciphertext.
public final class WinZipHMAC {
    private var ctx = CCHmacContext()

    public init(key: [UInt8]) {
        key.withUnsafeBytes { ptr in
            CCHmacInit(&ctx, CCHmacAlgorithm(kCCHmacAlgSHA1), ptr.baseAddress, key.count)
        }
    }

    public func update(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes.withUnsafeBytes { ptr in
            CCHmacUpdate(&ctx, ptr.baseAddress, bytes.count)
        }
    }

    public func finalize10Bytes() -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmacFinal(&ctx, &digest)
        let code = Array(digest[0..<WinZipAES.macLength])
        WinZipAES.zeroize(&digest)
        return code
    }
}
