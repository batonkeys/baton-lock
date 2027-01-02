import Foundation

public enum ZipReadError: Error, LocalizedError, Equatable {
    case notAZip
    case unsupportedFormat(String)
    case corrupted(String)
    case unsafePath(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notAZip:
            return "The contents of this vault can’t be read."
        case .unsupportedFormat(let reason):
            return "Baton Lock can’t open what’s inside this vault. (\(reason))"
        case .corrupted(let reason):
            return "What’s inside this vault is damaged. Try another copy of the vault. (\(reason))"
        case .unsafePath(let path):
            return "Stopped: this vault contains a file that tries to save itself somewhere else (\(path)). Nothing was opened."
        case .cancelled:
            return "Cancelled."
        }
    }
}

public struct ArchiveSummary: Sendable {
    public let url: URL
    public let archiveSize: UInt64
    public let fileCount: Int
    public let totalUncompressedBytes: UInt64
    public let allAES256: Bool
}

public struct ExtractProgress: Sendable {
    public let bytesExtracted: UInt64
    public let totalBytes: UInt64
    public let filesCompleted: Int
    public let totalFiles: Int
    public let currentFile: String

    public var fraction: Double {
        guard totalBytes > 0 else {
            return totalFiles > 0 ? Double(filesCompleted) / Double(totalFiles) : 0
        }
        return min(1.0, Double(bytesExtracted) / Double(totalBytes))
    }
}

public struct ExtractResult: Sendable {
    public let destinationURL: URL
    public let fileCount: Int
    public let totalBytes: UInt64
}

public struct InMemoryNote: Sendable, Equatable {
    public let filename: String
    public let text: String
    public let byteCount: Int

    public init(filename: String, text: String, byteCount: Int) {
        self.filename = filename
        self.text = text
        self.byteCount = byteCount
    }
}

/// Streaming WinZip AE-2 / AE-1 (AES-256) archive inspector, verifier, and
/// zip-slip-safe extractor.
public enum ZipArchiveReader {
    struct Entry {
        let name: String
        let flags: UInt16
        let method: UInt16
        let crc32: UInt32
        let compSize: UInt32
        let uncompSize: UInt32
        let localOffset: UInt32
        let aesVersion: UInt16?
        let aesStrength: UInt8?
        let aesMethod: UInt16?
        let isDirectory: Bool
    }

    /// Reads the archive's Central Directory without decrypting anything.
    public static func inspect(url: URL) throws -> ArchiveSummary {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()
        let entries = try parseDirectory(fh: fh, fileSize: fileSize)
        let files = entries.filter { !$0.isDirectory }
        let total = files.reduce(UInt64(0)) { $0 &+ UInt64($1.uncompSize) }
        let allAES = !files.isEmpty && files.allSatisfy { ($0.flags & 1) == 1 && $0.method == 99 && $0.aesStrength == 3 }
        return ArchiveSummary(
            url: url,
            archiveSize: fileSize,
            fileCount: files.count,
            totalUncompressedBytes: total,
            allAES256: allAES
        )
    }

    /// Extracts an AES-256 encrypted ZIP archive into `destinationURL`.
    /// Verifies PVV and the full 10-byte HMAC-SHA1-80 on EVERY file; if any
    /// password check or MAC fails, cleans up the destination folder so no
    /// unauthenticated or partial files remain.
    public static func extract(
        url: URL,
        password: String,
        to destinationURL: URL,
        onProgress: (@Sendable (ExtractProgress) -> Void)? = nil
    ) throws -> ExtractResult {
        guard !password.isEmpty else { throw WinZipAESError.emptyPassword }

        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()
        let entries = try parseDirectory(fh: fh, fileSize: fileSize)
        let fileEntries = entries.filter { !$0.isDirectory }
        guard !fileEntries.isEmpty else { throw ZipReadError.corrupted("No files inside.") }

        // Validate every path BEFORE touching the filesystem (zip-slip protection).
        let baseCanonical = destinationURL.standardizedFileURL.path
        for e in entries {
            try validateSafePath(e.name, under: baseCanonical)
        }

        // Fast-check password against the first encrypted entry before creating output dir.
        if let firstEnc = fileEntries.first(where: { ($0.flags & 1) == 1 && $0.method == 99 }) {
            let dataStart = try localDataOffset(fh: fh, entry: firstEnc, fileSize: fileSize)
            try fh.seek(toOffset: dataStart)
            let header = try readExact(fh: fh, count: WinZipAES.saltLength + WinZipAES.pvvLength)
            let salt = Array(header[0..<WinZipAES.saltLength])
            let pvv = Array(header[WinZipAES.saltLength..<(WinZipAES.saltLength + WinZipAES.pvvLength)])
            var keys = try WinZipAES.deriveKeys(password: password, salt: salt)
            defer { keys.zeroize() }
            guard WinZipAES.constantTimeEqual(keys.pvv, pvv) else {
                throw WinZipAESError.wrongPassword
            }
        }

        let fm = FileManager.default
        let createdDest = !fm.fileExists(atPath: destinationURL.path)
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        var completed = false
        defer {
            if !completed && createdDest {
                try? fm.removeItem(at: destinationURL)
            }
        }

        let totalBytes = fileEntries.reduce(UInt64(0)) { $0 &+ UInt64($1.uncompSize) }
        var extractedBytes: UInt64 = 0
        var filesDone = 0
        let chunkSize = 65_536

        for e in entries {
            if Task.isCancelled { throw ZipReadError.cancelled }

            let targetURL = try validatedTargetURL(e.name, under: destinationURL)
            if e.isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard isAES256(e) else {
                throw ZipReadError.unsupportedFormat("'\(e.name)' is not encrypted with WinZip AES-256.")
            }
            guard let actualMethod = e.aesMethod, actualMethod == 0 || actualMethod == 8 else {
                throw ZipReadError.unsupportedFormat("Unsupported compression method in '\(e.name)'.")
            }

            let minOverhead = WinZipAES.saltLength + WinZipAES.pvvLength + WinZipAES.macLength
            guard Int(e.compSize) >= minOverhead else {
                throw ZipReadError.corrupted("Entry '\(e.name)' is truncated.")
            }

            let dataStart = try localDataOffset(fh: fh, entry: e, fileSize: fileSize)
            let ciphertextLen = Int(e.compSize) - minOverhead
            guard dataStart + UInt64(e.compSize) <= fileSize else {
                throw ZipReadError.corrupted("Entry '\(e.name)' extends past end of file.")
            }

            try fh.seek(toOffset: dataStart)
            let saltAndPVV = try readExact(fh: fh, count: WinZipAES.saltLength + WinZipAES.pvvLength)
            let salt = Array(saltAndPVV[0..<WinZipAES.saltLength])
            let pvv = Array(saltAndPVV[WinZipAES.saltLength..<(WinZipAES.saltLength + WinZipAES.pvvLength)])

            var keys = try WinZipAES.deriveKeys(password: password, salt: salt)
            defer { keys.zeroize() }
            guard WinZipAES.constantTimeEqual(keys.pvv, pvv) else {
                throw WinZipAESError.wrongPassword
            }

            let ciphertextStart = dataStart + UInt64(WinZipAES.saltLength + WinZipAES.pvvLength)

            // Pass 1 (Authenticate-then-Decrypt): verify the 10-byte HMAC-SHA1-80
            // over the entire ciphertext BEFORE decrypting or inflating a single byte.
            let hmac = WinZipHMAC(key: keys.hmacKey)
            var remainingAuth = ciphertextLen
            while remainingAuth > 0 {
                if Task.isCancelled { throw ZipReadError.cancelled }
                let toRead = min(remainingAuth, chunkSize)
                let cipher = try readExact(fh: fh, count: toRead)
                hmac.update(cipher)
                remainingAuth -= toRead
            }
            let storedMAC = try readExact(fh: fh, count: WinZipAES.macLength)
            let computedMAC = hmac.finalize10Bytes()
            guard WinZipAES.constantTimeEqual(storedMAC, computedMAC) else {
                throw WinZipAESError.authenticationFailed
            }

            // Pass 2: MAC is verified — decrypt and inflate into a temporary file.
            try fh.seek(toOffset: ciphertextStart)
            let ctr = try WinZipAES256CTR(key: keys.encryptionKey)

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tempOutURL = targetURL.deletingLastPathComponent()
                .appendingPathComponent(".baton-extract-\(UUID().uuidString)")
            guard fm.createFile(atPath: tempOutURL.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
                throw ZipReadError.corrupted("Could not create output file for '\(e.name)'.")
            }
            var entryVerified = false
            defer {
                if !entryVerified { try? fm.removeItem(at: tempOutURL) }
            }

            let outHandle = try FileHandle(forWritingTo: tempOutURL)
            var outClosed = false
            defer { if !outClosed { try? outHandle.close() } }

            var remaining = ciphertextLen
            var writtenUncomp: UInt64 = 0
            var runningCRC: UInt32 = 0

            func writePlaintext(_ plain: [UInt8]) throws {
                guard !plain.isEmpty else { return }
                guard writtenUncomp &+ UInt64(plain.count) <= UInt64(e.uncompSize) else {
                    throw ZipReadError.corrupted("Entry '\(e.name)' exceeds declared size.")
                }
                try outHandle.write(contentsOf: plain)
                writtenUncomp &+= UInt64(plain.count)
                if e.aesVersion == 1 {
                    runningCRC = CRC32.update(runningCRC, bytes: plain)
                }
                extractedBytes &+= UInt64(plain.count)
                onProgress?(ExtractProgress(
                    bytesExtracted: extractedBytes,
                    totalBytes: totalBytes,
                    filesCompleted: filesDone,
                    totalFiles: fileEntries.count,
                    currentFile: e.name
                ))
            }

            let inflater: RawInflater? = (actualMethod == 8) ? try RawInflater() : nil
            while remaining > 0 {
                if Task.isCancelled { throw ZipReadError.cancelled }
                let toRead = min(remaining, chunkSize)
                var cipher = try readExact(fh: fh, count: toRead)
                try ctr.processInPlace(&cipher)
                if let inflater {
                    try inflater.feed(cipher, emit: writePlaintext)
                } else {
                    try writePlaintext(cipher)
                }
                remaining -= toRead
            }
            if let inflater {
                try inflater.finish()
            }

            if writtenUncomp != UInt64(e.uncompSize) {
                throw ZipReadError.corrupted("Extracted size mismatch for '\(e.name)'.")
            }
            if e.aesVersion == 1 && runningCRC != e.crc32 {
                throw ZipReadError.corrupted("CRC mismatch for '\(e.name)'.")
            }

            try outHandle.close()
            outClosed = true
            if fm.fileExists(atPath: targetURL.path) {
                throw ZipReadError.corrupted("Duplicate or colliding filename '\(e.name)' in archive.")
            }
            try fm.moveItem(at: tempOutURL, to: targetURL)
            entryVerified = true

            filesDone += 1
            onProgress?(ExtractProgress(
                bytesExtracted: extractedBytes,
                totalBytes: totalBytes,
                filesCompleted: filesDone,
                totalFiles: fileEntries.count,
                currentFile: e.name
            ))
        }

        completed = true
        return ExtractResult(destinationURL: destinationURL, fileCount: filesDone, totalBytes: totalBytes)
    }

    /// Zip-slip-safe extractor for standard unencrypted `.zip` archives
    /// (produced after decrypting an `age` v1 `.zip.age` vault). Verifies
    /// uncompressed size and CRC-32 on every entry.
    public static func extractPlain(
        url: URL,
        to destinationURL: URL,
        onProgress: (@Sendable (ExtractProgress) -> Void)? = nil
    ) throws -> ExtractResult {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let fileSize = try fh.seekToEnd()
        let entries = try parseDirectory(fh: fh, fileSize: fileSize)
        let fileEntries = entries.filter { !$0.isDirectory }
        guard !fileEntries.isEmpty else { throw ZipReadError.corrupted("No files inside.") }

        let baseCanonical = destinationURL.standardizedFileURL.path
        for e in entries {
            try validateSafePath(e.name, under: baseCanonical)
        }

        let fm = FileManager.default
        let createdDest = !fm.fileExists(atPath: destinationURL.path)
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        var completed = false
        defer {
            if !completed && createdDest {
                try? fm.removeItem(at: destinationURL)
            }
        }

        let totalBytes = fileEntries.reduce(UInt64(0)) { $0 &+ UInt64($1.uncompSize) }
        var extractedBytes: UInt64 = 0
        var filesDone = 0
        let chunkSize = 65_536

        for e in entries {
            if Task.isCancelled { throw ZipReadError.cancelled }
            let targetURL = try validatedTargetURL(e.name, under: destinationURL)
            if e.isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }
            guard (e.flags & 1) == 0 else {
                throw ZipReadError.unsupportedFormat("Entry '\(e.name)' is unexpectedly password-encrypted inside the age container.")
            }
            guard e.method == 0 || e.method == 8 else {
                throw ZipReadError.unsupportedFormat("Unsupported ZIP compression method (\(e.method)) in '\(e.name)'.")
            }

            let dataStart = try localDataOffset(fh: fh, entry: e, fileSize: fileSize)
            guard dataStart + UInt64(e.compSize) <= fileSize else {
                throw ZipReadError.corrupted("Entry '\(e.name)' extends past end of file.")
            }
            try fh.seek(toOffset: dataStart)

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tempOutURL = targetURL.deletingLastPathComponent()
                .appendingPathComponent(".baton-extract-\(UUID().uuidString)")
            guard fm.createFile(atPath: tempOutURL.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
                throw ZipReadError.corrupted("Could not create output file for '\(e.name)'.")
            }
            var entryVerified = false
            defer { if !entryVerified { try? fm.removeItem(at: tempOutURL) } }

            let outHandle = try FileHandle(forWritingTo: tempOutURL)
            var outClosed = false
            defer { if !outClosed { try? outHandle.close() } }

            var remaining = Int(e.compSize)
            var writtenUncomp: UInt64 = 0
            var runningCRC: UInt32 = 0

            func writePlaintext(_ plain: [UInt8]) throws {
                guard !plain.isEmpty else { return }
                guard writtenUncomp &+ UInt64(plain.count) <= UInt64(e.uncompSize) else {
                    throw ZipReadError.corrupted("Entry '\(e.name)' exceeds declared size.")
                }
                try outHandle.write(contentsOf: plain)
                writtenUncomp &+= UInt64(plain.count)
                runningCRC = CRC32.update(runningCRC, bytes: plain)
                extractedBytes &+= UInt64(plain.count)
                onProgress?(ExtractProgress(
                    bytesExtracted: extractedBytes,
                    totalBytes: totalBytes,
                    filesCompleted: filesDone,
                    totalFiles: fileEntries.count,
                    currentFile: e.name
                ))
            }

            let inflater: RawInflater? = (e.method == 8) ? try RawInflater() : nil
            while remaining > 0 {
                if Task.isCancelled { throw ZipReadError.cancelled }
                let toRead = min(remaining, chunkSize)
                let raw = try readExact(fh: fh, count: toRead)
                if let inflater {
                    try inflater.feed(raw, emit: writePlaintext)
                } else {
                    try writePlaintext(raw)
                }
                remaining -= toRead
            }
            if let inflater {
                try inflater.finish()
            }

            if writtenUncomp != UInt64(e.uncompSize) {
                throw ZipReadError.corrupted("Extracted size mismatch for '\(e.name)'.")
            }
            if runningCRC != e.crc32 {
                throw ZipReadError.corrupted("CRC mismatch for '\(e.name)'.")
            }

            try outHandle.close()
            outClosed = true
            if fm.fileExists(atPath: targetURL.path) {
                throw ZipReadError.corrupted("Duplicate or colliding filename '\(e.name)' in archive.")
            }
            try fm.moveItem(at: tempOutURL, to: targetURL)
            entryVerified = true

            filesDone += 1
            onProgress?(ExtractProgress(
                bytesExtracted: extractedBytes,
                totalBytes: totalBytes,
                filesCompleted: filesDone,
                totalFiles: fileEntries.count,
                currentFile: e.name
            ))
        }

        completed = true
        return ExtractResult(destinationURL: destinationURL, fileCount: filesDone, totalBytes: totalBytes)
    }

    /// Inspects an in-memory decrypted plain `.zip` buffer without touching disk.
    /// If the archive contains a single valid UTF-8 `.txt` file within strict safety
    /// bounds (zip-slip, zip-bomb, entry count, CRC-32), returns the note text;
    /// otherwise returns `nil` so callers fall back to normal folder extraction.
    public static func extractSingleTextNoteInMemory(
        from zipData: Data,
        maxEntries: Int = 10,
        maxUncompressedBytes: Int = 2 * 1024 * 1024,
        maxNoteBytes: Int = BatonZipLimits.maxPrivateNoteBytes
    ) throws -> InMemoryNote? {
        var bytes = Array(zipData)
        defer {
            bytes.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }
        let entries = try parseDirectoryInMemory(bytes)
        guard entries.count <= maxEntries else { return nil }

        // Validate every entry path (zip-slip guard) before doing anything else.
        let dummyBase = "/baton-mem-root"
        for e in entries {
            try validateSafePath(e.name, under: dummyBase)
        }

        let files = entries.filter { !$0.isDirectory }
        guard files.count == 1, let entry = files.first else { return nil }
        guard entry.name.lowercased().hasSuffix(".txt") else { return nil }
        guard (entry.flags & 1) == 0 else {
            throw ZipReadError.unsupportedFormat("Entry '\(entry.name)' is unexpectedly password-encrypted.")
        }
        guard entry.method == 0 || entry.method == 8 else { return nil }
        guard Int(entry.uncompSize) <= maxUncompressedBytes,
              Int(entry.uncompSize) <= maxNoteBytes else {
            return nil
        }

        let off = Int(entry.localOffset)
        guard off >= 0, off + 30 <= bytes.count, u32(bytes, off) == 0x04034b50 else {
            throw ZipReadError.corrupted("Bad local header signature.")
        }
        let nameLen = Int(u16(bytes, off + 26))
        let extraLen = Int(u16(bytes, off + 28))
        let dataStart = off + 30 + nameLen + extraLen
        let dataEnd = dataStart + Int(entry.compSize)
        guard dataStart >= 0, dataEnd <= bytes.count else {
            throw ZipReadError.corrupted("Local entry data past EOF.")
        }

        var compSlice = Array(bytes[dataStart..<dataEnd])
        defer {
            compSlice.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }
        var plainBytes: [UInt8] = []
        plainBytes.reserveCapacity(Int(entry.uncompSize))
        defer {
            plainBytes.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }

        var runningCRC: UInt32 = 0
        func appendPlain(_ chunk: [UInt8]) throws {
            guard plainBytes.count + chunk.count <= Int(entry.uncompSize),
                  plainBytes.count + chunk.count <= maxUncompressedBytes,
                  plainBytes.count + chunk.count <= maxNoteBytes else {
                throw ZipReadError.corrupted("Entry '\(entry.name)' exceeds declared size.")
            }
            runningCRC = CRC32.update(runningCRC, bytes: chunk)
            plainBytes.append(contentsOf: chunk)
        }

        if entry.method == 8 {
            let inflater = try RawInflater()
            try inflater.feed(compSlice, emit: appendPlain)
            try inflater.finish()
        } else {
            try appendPlain(compSlice)
        }

        guard plainBytes.count == Int(entry.uncompSize) else {
            throw ZipReadError.corrupted("Extracted size mismatch for '\(entry.name)'.")
        }
        guard runningCRC == entry.crc32 else {
            throw ZipReadError.corrupted("CRC mismatch for '\(entry.name)'.")
        }
        guard let text = String(bytes: plainBytes, encoding: .utf8) else {
            return nil
        }
        return InMemoryNote(filename: entry.name, text: text, byteCount: plainBytes.count)
    }

    private static func parseDirectoryInMemory(_ bytes: [UInt8]) throws -> [Entry] {
        guard bytes.count >= 22 else { throw ZipReadError.notAZip }
        let searchStart = max(0, bytes.count - 65_557)
        var eocdPos = -1
        for i in stride(from: bytes.count - 22, through: searchStart, by: -1) {
            if u32(bytes, i) == 0x06054b50 && i + 22 + Int(u16(bytes, i + 20)) == bytes.count {
                eocdPos = i
                break
            }
        }
        guard eocdPos >= 0 else { throw ZipReadError.notAZip }

        let count = Int(u16(bytes, eocdPos + 10))
        let cdSize = Int(u32(bytes, eocdPos + 12))
        let cdOffset = Int(u32(bytes, eocdPos + 16))
        if count == 0xffff || cdSize == Int(0xffffffff) || cdOffset == Int(0xffffffff) {
            throw ZipReadError.unsupportedFormat("Zip64 archives are not supported.")
        }
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize == eocdPos else {
            throw ZipReadError.corrupted("Archive directory offsets don't match.")
        }

        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var p = cdOffset
        let cdEnd = cdOffset + cdSize
        while p < cdEnd {
            guard p + 46 <= cdEnd, u32(bytes, p) == 0x02014b50 else {
                throw ZipReadError.corrupted("Invalid central directory entry.")
            }
            let flags = u16(bytes, p + 8)
            let method = u16(bytes, p + 10)
            let crc32 = u32(bytes, p + 16)
            let compSize = u32(bytes, p + 20)
            let uncompSize = u32(bytes, p + 24)
            let nameLen = Int(u16(bytes, p + 28))
            let extraLen = Int(u16(bytes, p + 30))
            let commentLen = Int(u16(bytes, p + 32))
            let localOffset = u32(bytes, p + 42)
            let next = p + 46 + nameLen + extraLen + commentLen
            guard next <= cdEnd else { throw ZipReadError.corrupted("Truncated directory entry.") }

            let nameSlice = Array(bytes[(p + 46)..<(p + 46 + nameLen)])
            guard let name = String(bytes: nameSlice, encoding: .utf8) else {
                throw ZipReadError.corrupted("Non-UTF-8 entry filename.")
            }
            let extra = Array(bytes[(p + 46 + nameLen)..<(p + 46 + nameLen + extraLen)])
            let aes = parseAESExtra(extra)
            let isDir = name.hasSuffix("/") && compSize == 0 && uncompSize == 0

            entries.append(Entry(
                name: name,
                flags: flags,
                method: method,
                crc32: crc32,
                compSize: compSize,
                uncompSize: uncompSize,
                localOffset: localOffset,
                aesVersion: aes?.version,
                aesStrength: aes?.strength,
                aesMethod: aes?.method,
                isDirectory: isDir
            ))
            p = next
        }
        guard entries.count == count else {
            throw ZipReadError.corrupted("Entry count mismatch.")
        }
        return entries
    }

    // MARK: - Internal parsing

    private static func isAES256(_ e: Entry) -> Bool {
        (e.flags & 1) == 1 && e.method == 99 && e.aesStrength == 3 && (e.aesVersion == 1 || e.aesVersion == 2)
    }

    private static func parseDirectory(fh: FileHandle, fileSize: UInt64) throws -> [Entry] {
        guard fileSize >= 22 else { throw ZipReadError.notAZip }
        let tailLen = Int(min(fileSize, 65_557))
        let tailStart = fileSize - UInt64(tailLen)
        try fh.seek(toOffset: tailStart)
        let tail = try readExact(fh: fh, count: tailLen)

        var eocdPos = -1
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if u32(tail, i) == 0x06054b50 && i + 22 + Int(u16(tail, i + 20)) == tail.count {
                eocdPos = i
                break
            }
        }
        guard eocdPos >= 0 else { throw ZipReadError.notAZip }

        let count = Int(u16(tail, eocdPos + 10))
        let cdSize = u32(tail, eocdPos + 12)
        let cdOffset = u32(tail, eocdPos + 16)
        if count == 0xffff || cdSize == 0xffffffff || cdOffset == 0xffffffff {
            throw ZipReadError.unsupportedFormat("Zip64 archives are not supported.")
        }
        guard UInt64(cdOffset) + UInt64(cdSize) == tailStart + UInt64(eocdPos) else {
            throw ZipReadError.corrupted("Archive directory offsets don't match.")
        }

        try fh.seek(toOffset: UInt64(cdOffset))
        let cd = try readExact(fh: fh, count: Int(cdSize))

        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var p = 0
        while p < cd.count {
            guard p + 46 <= cd.count, u32(cd, p) == 0x02014b50 else {
                throw ZipReadError.corrupted("Invalid central directory entry.")
            }
            let flags = u16(cd, p + 8)
            let method = u16(cd, p + 10)
            let crc32 = u32(cd, p + 16)
            let compSize = u32(cd, p + 20)
            let uncompSize = u32(cd, p + 24)
            let nameLen = Int(u16(cd, p + 28))
            let extraLen = Int(u16(cd, p + 30))
            let commentLen = Int(u16(cd, p + 32))
            let localOffset = u32(cd, p + 42)
            let next = p + 46 + nameLen + extraLen + commentLen
            guard next <= cd.count else { throw ZipReadError.corrupted("Truncated directory entry.") }

            let nameSlice = Array(cd[(p + 46)..<(p + 46 + nameLen)])
            guard let name = String(bytes: nameSlice, encoding: .utf8) else {
                throw ZipReadError.corrupted("Non-UTF-8 entry filename.")
            }
            let extra = Array(cd[(p + 46 + nameLen)..<(p + 46 + nameLen + extraLen)])
            let aes = parseAESExtra(extra)
            let isDir = name.hasSuffix("/") && compSize == 0 && uncompSize == 0

            entries.append(Entry(
                name: name,
                flags: flags,
                method: method,
                crc32: crc32,
                compSize: compSize,
                uncompSize: uncompSize,
                localOffset: localOffset,
                aesVersion: aes?.version,
                aesStrength: aes?.strength,
                aesMethod: aes?.method,
                isDirectory: isDir
            ))
            p = next
        }
        guard entries.count == count else {
            throw ZipReadError.corrupted("Entry count mismatch.")
        }
        return entries
    }

    private static func localDataOffset(fh: FileHandle, entry: Entry, fileSize: UInt64) throws -> UInt64 {
        let off = UInt64(entry.localOffset)
        guard off + 30 <= fileSize else { throw ZipReadError.corrupted("Local header past EOF.") }
        try fh.seek(toOffset: off)
        let lh = try readExact(fh: fh, count: 30)
        guard u32(lh, 0) == 0x04034b50 else { throw ZipReadError.corrupted("Bad local header signature.") }
        let nameLen = Int(u16(lh, 26))
        let extraLen = Int(u16(lh, 28))
        let dataStart = off + 30 + UInt64(nameLen) + UInt64(extraLen)
        guard dataStart <= fileSize else { throw ZipReadError.corrupted("Local entry data past EOF.") }
        return dataStart
    }

    private static func parseAESExtra(_ extra: [UInt8]) -> (version: UInt16, strength: UInt8, method: UInt16)? {
        var p = 0
        while p + 4 <= extra.count {
            let id = u16(extra, p)
            let len = Int(u16(extra, p + 2))
            guard p + 4 + len <= extra.count else { return nil }
            if id == 0x9901 && len == 7 && extra[p + 6] == 0x41 && extra[p + 7] == 0x45 {
                let ver = u16(extra, p + 4)
                let strength = extra[p + 8]
                let method = u16(extra, p + 9)
                return (ver, strength, method)
            }
            p += 4 + len
        }
        return nil
    }

    private static func validateSafePath(_ name: String, under baseCanonical: String) throws {
        if name.isEmpty || name.contains("\0") || name.hasPrefix("/") || name.hasPrefix("\\") {
            throw ZipReadError.unsafePath(name)
        }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part == ".." || part == "." || part.contains("\\") {
                throw ZipReadError.unsafePath(name)
            }
        }
        let resolved = URL(fileURLWithPath: baseCanonical).appendingPathComponent(name).standardizedFileURL.path
        if resolved != baseCanonical && !resolved.hasPrefix(baseCanonical + "/") {
            throw ZipReadError.unsafePath(name)
        }
    }

    private static func validatedTargetURL(_ name: String, under base: URL) throws -> URL {
        let baseCanonical = base.standardizedFileURL.path
        try validateSafePath(name, under: baseCanonical)
        return base.standardizedFileURL.appendingPathComponent(name)
    }

    private static func readExact(fh: FileHandle, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        let data = try fh.read(upToCount: count) ?? Data()
        guard data.count == count else {
            throw ZipReadError.corrupted("Unexpected end of file.")
        }
        return Array(data)
    }

    @inline(__always)
    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }

    @inline(__always)
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }
}
