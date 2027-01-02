import Foundation

/// Vault archive limits (4 GiB archive cap, 256 KiB Private Note cap).
public enum BatonZipLimits {
    public static let maxArchiveBytes: UInt64 = 4_294_967_296 // 4 GiB
    public static let maxEntries: Int = 65_534                // 0xFFFF is Zip64 marker
    public static let maxCentralDirectoryBytes: UInt64 = 32 * 1024 * 1024
    public static let maxPrivateNoteBytes: Int = 256 * 1024   // 256 KiB hard UTF-8 cap
}

public enum ZipWriteError: Error, LocalizedError {
    case noFiles
    case tooManyEntries(Int)
    case archiveTooLarge(UInt64)
    case cancelled
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .noFiles:
            return "There are no files in what you chose."
        case .tooManyEntries(let n):
            return "You chose \(n.formatted()) files. A vault can hold up to 65,534."
        case .archiveTooLarge:
            return "That’s too much for one vault. It can hold up to 4 GB. Take out some large files and try again."
        case .cancelled:
            return "Cancelled."
        case .ioError(let msg):
            return msg
        }
    }
}

public struct PreparedItem: Sendable {
    public let sourceURL: URL
    public let archivePath: String
    public let fileSize: UInt64
    public let modDate: Date
}

public struct PreparedSelection: Sendable {
    public let items: [PreparedItem]
    public let totalBytes: UInt64
    public let skippedSystemFiles: Int
    public let skippedSymlinks: Int
    public let sourceLabel: String
    public let suggestedArchiveName: String
}

public struct WriteProgress: Sendable {
    public let bytesProcessed: UInt64
    public let totalBytes: UInt64
    public let filesCompleted: Int
    public let totalFiles: Int
    public let currentFile: String

    public var fraction: Double {
        guard totalBytes > 0 else {
            return totalFiles > 0 ? Double(filesCompleted) / Double(totalFiles) : 0
        }
        return min(1.0, Double(bytesProcessed) / Double(totalBytes))
    }
}

public struct WriteResult: Sendable {
    public let archiveURL: URL
    public let archiveSize: UInt64
    public let fileCount: Int
}

/// Streaming WinZip AE-2 (AES-256) ZIP writer producing archives guaranteed to
/// pass Baton Keys' hosted gate (shared/zip-directory.js) and open in Keka,
/// 7-Zip, and Baton Lock.
public enum ZipArchiveWriter {
    // Already-compressed formats are stored (method 0 inside AE-2) for 10x speed.
    private static let precompressedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif",
        "mp4", "mov", "m4v", "mkv", "avi", "webm",
        "mp3", "m4a", "aac", "ogg", "opus", "flac",
        "zip", "gz", "bz2", "xz", "7z", "rar", "zst", "dmg",
    ]

    private static let ignoredNames: Set<String> = [
        ".DS_Store", "__MACOSX", ".Spotlight-V100", ".Trashes", ".fseventsd", "Thumbs.db",
    ]

    /// Runs `work` strictly inside an active `NSFileCoordinator` reading accessor
    /// so OS file providers (such as iCloud Drive) materialize cloud-only files
    /// before bytes are read and keep reads consistent.
    private static func withCoordinatedRead<T>(
        url: URL,
        options: NSFileCoordinator.ReadingOptions,
        _ work: (URL) throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: options, error: &coordErr) { coordinatedURL in
            do {
                result = .success(try work(coordinatedURL))
            } catch {
                result = .failure(error)
            }
        }
        if let coordErr { throw coordErr }
        switch result {
        case .success(let value): return value
        case .failure(let error): throw error
        case .none: throw ZipWriteError.ioError("Baton Lock couldn’t read those files. Choose them again.")
        }
    }

    /// Inspects dropped files/folders before locking, skipping macOS metadata
    /// clutter and enforcing Baton Keys' exact file count and size guardrails.
    public static func prepare(urls: [URL], coordinateReads: Bool = false) throws -> PreparedSelection {
        let fm = FileManager.default
        var items: [PreparedItem] = []
        var totalBytes: UInt64 = 0
        var skippedSystem = 0
        var skippedSymlinks = 0
        var usedPaths = Set<String>()

        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

        func uniquePath(_ raw: String) -> String {
            if !usedPaths.contains(raw) {
                usedPaths.insert(raw)
                return raw
            }
            let ns = raw as NSString
            let ext = ns.pathExtension
            let stem = ns.deletingPathExtension
            var idx = 2
            while true {
                let candidate = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
                if !usedPaths.contains(candidate) {
                    usedPaths.insert(candidate)
                    return candidate
                }
                idx += 1
            }
        }

        func inspectRoot(_ root: URL) throws {
            let rv = try root.resourceValues(forKeys: Set(keys))
            if rv.isSymbolicLink == true {
                skippedSymlinks += 1
                return
            }
            if rv.isRegularFile == true {
                let name = root.lastPathComponent
                if shouldIgnore(name) { skippedSystem += 1; return }
                let size = UInt64(max(0, rv.fileSize ?? 0))
                let path = uniquePath(name)
                items.append(PreparedItem(sourceURL: root, archivePath: path, fileSize: size, modDate: rv.contentModificationDate ?? Date()))
                totalBytes &+= size
            } else if rv.isDirectory == true {
                let rootName = root.lastPathComponent
                var enumError: Error?
                guard let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [],
                    errorHandler: { _, err in
                        enumError = err
                        return false
                    }
                ) else {
                    throw ZipWriteError.ioError("Baton Lock couldn’t read the folder “\(rootName)”. Choose it again.")
                }

                for case let child as URL in enumerator {
                    if Task.isCancelled { throw ZipWriteError.cancelled }
                    let name = child.lastPathComponent
                    let crv = try child.resourceValues(forKeys: Set(keys))
                    if shouldIgnore(name) {
                        skippedSystem += 1
                        if crv.isDirectory == true {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    if crv.isSymbolicLink == true {
                        skippedSymlinks += 1
                        continue
                    }
                    if crv.isRegularFile == true {
                        let rel = relativePath(from: root, to: child)
                        let fullPath = uniquePath("\(rootName)/\(rel)")
                        let size = UInt64(max(0, crv.fileSize ?? 0))
                        items.append(PreparedItem(sourceURL: child, archivePath: fullPath, fileSize: size, modDate: crv.contentModificationDate ?? Date()))
                        totalBytes &+= size
                    }
                }
                if let enumError { throw enumError }
            }
        }

        for root in urls {
            if Task.isCancelled { throw ZipWriteError.cancelled }
            if coordinateReads {
                try withCoordinatedRead(url: root, options: [.withoutChanges]) { coordinatedRoot in
                    try inspectRoot(coordinatedRoot)
                }
            } else {
                try inspectRoot(root)
            }
        }

        guard !items.isEmpty else { throw ZipWriteError.noFiles }
        guard items.count <= BatonZipLimits.maxEntries else { throw ZipWriteError.tooManyEntries(items.count) }
        guard totalBytes <= BatonZipLimits.maxArchiveBytes else { throw ZipWriteError.archiveTooLarge(totalBytes) }

        items.sort { $0.archivePath.localizedStandardCompare($1.archivePath) == .orderedAscending }

        let sourceLabel: String
        if urls.count == 1 {
            sourceLabel = urls[0].lastPathComponent
        } else {
            sourceLabel = "\(urls.count) items"
        }

        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let suggested = "baton-vault-\(df.string(from: Date())).zip.age"

        return PreparedSelection(
            items: items,
            totalBytes: totalBytes,
            skippedSystemFiles: skippedSystem,
            skippedSymlinks: skippedSymlinks,
            sourceLabel: sourceLabel,
            suggestedArchiveName: suggested
        )
    }

    /// Streams all prepared files into an encrypted WinZip AE-2 (AES-256) `.zip`
    /// directly at `destinationURL` (compatible with macOS App Sandbox `NSSavePanel`
    /// single-file grants; cleans up the incomplete file on error or cancel).
    public static func write(
        selection: PreparedSelection,
        password: String,
        to destinationURL: URL,
        onProgress: (@Sendable (WriteProgress) -> Void)? = nil
    ) throws -> WriteResult {
        guard !password.isEmpty else { throw WinZipAESError.emptyPassword }
        guard !selection.items.isEmpty else { throw ZipWriteError.noFiles }
        guard selection.items.count <= BatonZipLimits.maxEntries else {
            throw ZipWriteError.tooManyEntries(selection.items.count)
        }

        let fm = FileManager.default
        guard fm.createFile(atPath: destinationURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ZipWriteError.ioError("Baton Lock couldn’t save to \(destinationURL.path). Choose another folder.")
        }

        let out = try FileHandle(forWritingTo: destinationURL)
        var outClosed = false
        var succeeded = false
        defer {
            if !outClosed { try? out.close() }
            if !succeeded { try? fm.removeItem(at: destinationURL) }
        }

        struct CentralRecord {
            let nameBytes: [UInt8]
            let dosTime: UInt16
            let dosDate: UInt16
            let compSize: UInt32
            let uncompSize: UInt32
            let localHeaderOffset: UInt32
            let actualMethod: UInt16
        }

        var records: [CentralRecord] = []
        records.reserveCapacity(selection.items.count)
        var bytesProcessed: UInt64 = 0
        let chunkSize = 65_536

        for (index, item) in selection.items.enumerated() {
            if Task.isCancelled { throw ZipWriteError.cancelled }

            let headerOffset = try out.offset()
            guard headerOffset < UInt64(UInt32.max) else {
                throw ZipWriteError.archiveTooLarge(headerOffset)
            }

            let nameBytes = Array(item.archivePath.utf8)
            let (dosTime, dosDate) = dosDateTime(item.modDate)
            let ext = item.sourceURL.pathExtension.lowercased()
            let shouldStore = item.fileSize == 0 || precompressedExtensions.contains(ext)
            let actualMethod: UInt16 = shouldStore ? 0 : 8
            let extra = aesExtraRecord(actualMethod: actualMethod)

            // Write Local File Header with placeholder sizes (patched right after entry data).
            let localHeader = buildLocalHeader(
                nameBytes: nameBytes,
                extra: extra,
                dosTime: dosTime,
                dosDate: dosDate,
                compSize: 0,
                uncompSize: 0
            )
            try out.write(contentsOf: localHeader)

            let salt = try WinZipAES.randomSalt()
            var keys = try WinZipAES.deriveKeys(password: password, salt: salt)
            defer { keys.zeroize() }

            let ctr = try WinZipAES256CTR(key: keys.encryptionKey)
            let hmac = WinZipHMAC(key: keys.hmacKey)

            try out.write(contentsOf: salt)
            try out.write(contentsOf: keys.pvv)

            var ciphertextBytes: UInt64 = 0
            var uncompressedBytes: UInt64 = 0

            func encryptAndWrite(_ chunk: [UInt8]) throws {
                guard !chunk.isEmpty else { return }
                var buf = chunk
                try ctr.processInPlace(&buf)
                hmac.update(buf)
                try out.write(contentsOf: buf)
                ciphertextBytes &+= UInt64(buf.count)
            }

            let input = try FileHandle(forReadingFrom: item.sourceURL)
            defer { try? input.close() }

            if actualMethod == 8 {
                let deflater = try RawDeflater()
                while true {
                    if Task.isCancelled { throw ZipWriteError.cancelled }
                    let data = try input.read(upToCount: chunkSize) ?? Data()
                    if data.isEmpty { break }
                    let raw = Array(data)
                    uncompressedBytes &+= UInt64(raw.count)
                    try deflater.feed(raw, finish: false, emit: encryptAndWrite)
                    bytesProcessed &+= UInt64(raw.count)
                    onProgress?(WriteProgress(
                        bytesProcessed: bytesProcessed,
                        totalBytes: selection.totalBytes,
                        filesCompleted: index,
                        totalFiles: selection.items.count,
                        currentFile: item.archivePath
                    ))
                }
                try deflater.feed([], finish: true, emit: encryptAndWrite)
            } else {
                while true {
                    if Task.isCancelled { throw ZipWriteError.cancelled }
                    let data = try input.read(upToCount: chunkSize) ?? Data()
                    if data.isEmpty { break }
                    let raw = Array(data)
                    uncompressedBytes &+= UInt64(raw.count)
                    try encryptAndWrite(raw)
                    bytesProcessed &+= UInt64(raw.count)
                    onProgress?(WriteProgress(
                        bytesProcessed: bytesProcessed,
                        totalBytes: selection.totalBytes,
                        filesCompleted: index,
                        totalFiles: selection.items.count,
                        currentFile: item.archivePath
                    ))
                }
            }

            let authCode = hmac.finalize10Bytes()
            try out.write(contentsOf: authCode)

            let totalComp = UInt64(WinZipAES.saltLength + WinZipAES.pvvLength) + ciphertextBytes + UInt64(WinZipAES.macLength)
            guard totalComp < UInt64(UInt32.max), uncompressedBytes < UInt64(UInt32.max) else {
                throw ZipWriteError.archiveTooLarge(totalComp)
            }

            let entryEndOffset = try out.offset()
            guard entryEndOffset <= BatonZipLimits.maxArchiveBytes else {
                throw ZipWriteError.archiveTooLarge(entryEndOffset)
            }

            // Patch compSize and uncompSize in the Local File Header (bytes 18..<26).
            try out.seek(toOffset: headerOffset + 18)
            var sizePatch = Data(capacity: 8)
            appendU32(&sizePatch, UInt32(totalComp))
            appendU32(&sizePatch, UInt32(uncompressedBytes))
            try out.write(contentsOf: sizePatch)
            try out.seek(toOffset: entryEndOffset)

            records.append(CentralRecord(
                nameBytes: nameBytes,
                dosTime: dosTime,
                dosDate: dosDate,
                compSize: UInt32(totalComp),
                uncompSize: UInt32(uncompressedBytes),
                localHeaderOffset: UInt32(headerOffset),
                actualMethod: actualMethod
            ))

            onProgress?(WriteProgress(
                bytesProcessed: bytesProcessed,
                totalBytes: selection.totalBytes,
                filesCompleted: index + 1,
                totalFiles: selection.items.count,
                currentFile: item.archivePath
            ))
        }

        let cdOffset = try out.offset()
        guard cdOffset < UInt64(UInt32.max) else {
            throw ZipWriteError.archiveTooLarge(cdOffset)
        }

        var cdData = Data()
        for rec in records {
            let extra = aesExtraRecord(actualMethod: rec.actualMethod)
            appendU32(&cdData, 0x02014b50) // Central Directory signature
            appendU16(&cdData, 0x0333)     // Version made by: Unix (3) + spec 5.1 (51)
            appendU16(&cdData, 51)         // Version needed: 5.1 (WinZip AES)
            appendU16(&cdData, 0x0801)     // Flags: encrypted (bit 0) + UTF-8 (bit 11)
            appendU16(&cdData, 99)         // Compression method: 99 (WinZip AES)
            appendU16(&cdData, rec.dosTime)
            appendU16(&cdData, rec.dosDate)
            appendU32(&cdData, 0)          // CRC-32 = 0 for AE-2
            appendU32(&cdData, rec.compSize)
            appendU32(&cdData, rec.uncompSize)
            appendU16(&cdData, UInt16(rec.nameBytes.count))
            appendU16(&cdData, UInt16(extra.count))
            appendU16(&cdData, 0)          // Comment length
            appendU16(&cdData, 0)          // Disk number start
            appendU16(&cdData, 0)          // Internal attrs
            appendU32(&cdData, 0x81A4_0000) // External attrs: regular file 0644
            appendU32(&cdData, rec.localHeaderOffset)
            cdData.append(contentsOf: rec.nameBytes)
            cdData.append(extra)
        }

        guard UInt64(cdData.count) <= BatonZipLimits.maxCentralDirectoryBytes,
              cdOffset + UInt64(cdData.count) + 22 <= BatonZipLimits.maxArchiveBytes,
              cdOffset + UInt64(cdData.count) + 22 < UInt64(UInt32.max) else {
            throw ZipWriteError.archiveTooLarge(cdOffset + UInt64(cdData.count) + 22)
        }

        try out.write(contentsOf: cdData)

        var eocd = Data(capacity: 22)
        appendU32(&eocd, 0x06054b50)
        appendU16(&eocd, 0)
        appendU16(&eocd, 0)
        appendU16(&eocd, UInt16(records.count))
        appendU16(&eocd, UInt16(records.count))
        appendU32(&eocd, UInt32(cdData.count))
        appendU32(&eocd, UInt32(cdOffset))
        appendU16(&eocd, 0)
        try out.write(contentsOf: eocd)

        let finalSize = try out.offset()
        try out.synchronize()
        try out.close()
        outClosed = true
        succeeded = true

        return WriteResult(archiveURL: destinationURL, archiveSize: finalSize, fileCount: records.count)
    }

    /// Streams all prepared files into a standard unencrypted `.zip` archive
    /// (Store for already-compressed formats, raw Deflate for others, standard
    /// CRC-32). Intended to be wrapped inside an `age` v1 `.zip.age` container
    /// so decrypted vaults open natively in macOS Finder and Windows Explorer.
    public static func writePlain(
        selection: PreparedSelection,
        to destinationURL: URL,
        coordinateReads: Bool = false,
        onProgress: (@Sendable (WriteProgress) -> Void)? = nil
    ) throws -> WriteResult {
        guard !selection.items.isEmpty else { throw ZipWriteError.noFiles }
        guard selection.items.count <= BatonZipLimits.maxEntries else {
            throw ZipWriteError.tooManyEntries(selection.items.count)
        }

        let fm = FileManager.default
        guard fm.createFile(atPath: destinationURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ZipWriteError.ioError("Baton Lock couldn’t save a temporary file. Check that there’s enough free space.")
        }

        let out = try FileHandle(forWritingTo: destinationURL)
        var outClosed = false
        var succeeded = false
        defer {
            if !outClosed { try? out.close() }
            if !succeeded { try? fm.removeItem(at: destinationURL) }
        }

        struct PlainRecord {
            let nameBytes: [UInt8]
            let dosTime: UInt16
            let dosDate: UInt16
            let crc32: UInt32
            let compSize: UInt32
            let uncompSize: UInt32
            let localHeaderOffset: UInt32
            let method: UInt16
        }

        var records: [PlainRecord] = []
        records.reserveCapacity(selection.items.count)
        var bytesProcessed: UInt64 = 0
        let chunkSize = 65_536

        for (index, item) in selection.items.enumerated() {
            if Task.isCancelled { throw ZipWriteError.cancelled }

            let headerOffset = try out.offset()
            guard headerOffset < UInt64(UInt32.max) else {
                throw ZipWriteError.archiveTooLarge(headerOffset)
            }

            let nameBytes = Array(item.archivePath.utf8)
            let (dosTime, dosDate) = dosDateTime(item.modDate)
            let ext = item.sourceURL.pathExtension.lowercased()
            let shouldStore = item.fileSize == 0 || precompressedExtensions.contains(ext)
            let method: UInt16 = shouldStore ? 0 : 8

            var lh = Data(capacity: 30 + nameBytes.count)
            appendU32(&lh, 0x04034b50)
            appendU16(&lh, 20)     // Version needed: 2.0
            appendU16(&lh, 0x0800) // Flags: UTF-8 filename, unencrypted
            appendU16(&lh, method)
            appendU16(&lh, dosTime)
            appendU16(&lh, dosDate)
            appendU32(&lh, 0)      // CRC-32 placeholder
            appendU32(&lh, 0)      // compSize placeholder
            appendU32(&lh, 0)      // uncompSize placeholder
            appendU16(&lh, UInt16(nameBytes.count))
            appendU16(&lh, 0)
            lh.append(contentsOf: nameBytes)
            try out.write(contentsOf: lh)

            var compBytes: UInt64 = 0
            var uncompBytes: UInt64 = 0
            var crc: UInt32 = 0

            func writeCompressed(_ chunk: [UInt8]) throws {
                guard !chunk.isEmpty else { return }
                try out.write(contentsOf: chunk)
                compBytes &+= UInt64(chunk.count)
            }

            func streamItem(from fileURL: URL) throws {
                let input = try FileHandle(forReadingFrom: fileURL)
                defer { try? input.close() }

                if method == 8 {
                    let deflater = try RawDeflater()
                    while true {
                        if Task.isCancelled { throw ZipWriteError.cancelled }
                        let data = try input.read(upToCount: chunkSize) ?? Data()
                        if data.isEmpty { break }
                        let raw = Array(data)
                        crc = CRC32.update(crc, bytes: raw)
                        uncompBytes &+= UInt64(raw.count)
                        try deflater.feed(raw, finish: false, emit: writeCompressed)
                        bytesProcessed &+= UInt64(raw.count)
                        onProgress?(WriteProgress(
                            bytesProcessed: bytesProcessed,
                            totalBytes: selection.totalBytes,
                            filesCompleted: index,
                            totalFiles: selection.items.count,
                            currentFile: item.archivePath
                        ))
                    }
                    try deflater.feed([], finish: true, emit: writeCompressed)
                } else {
                    while true {
                        if Task.isCancelled { throw ZipWriteError.cancelled }
                        let data = try input.read(upToCount: chunkSize) ?? Data()
                        if data.isEmpty { break }
                        let raw = Array(data)
                        crc = CRC32.update(crc, bytes: raw)
                        uncompBytes &+= UInt64(raw.count)
                        try writeCompressed(raw)
                        bytesProcessed &+= UInt64(raw.count)
                        onProgress?(WriteProgress(
                            bytesProcessed: bytesProcessed,
                            totalBytes: selection.totalBytes,
                            filesCompleted: index,
                            totalFiles: selection.items.count,
                            currentFile: item.archivePath
                        ))
                    }
                }
            }

            if coordinateReads {
                try withCoordinatedRead(url: item.sourceURL, options: []) { coordinatedURL in
                    try streamItem(from: coordinatedURL)
                }
            } else {
                try streamItem(from: item.sourceURL)
            }

            guard compBytes < UInt64(UInt32.max), uncompBytes < UInt64(UInt32.max) else {
                throw ZipWriteError.archiveTooLarge(compBytes)
            }

            let entryEndOffset = try out.offset()
            guard entryEndOffset <= BatonZipLimits.maxArchiveBytes else {
                throw ZipWriteError.archiveTooLarge(entryEndOffset)
            }

            // Patch CRC-32, compSize, and uncompSize in Local File Header (bytes 14..<26).
            try out.seek(toOffset: headerOffset + 14)
            var patch = Data(capacity: 12)
            appendU32(&patch, crc)
            appendU32(&patch, UInt32(compBytes))
            appendU32(&patch, UInt32(uncompBytes))
            try out.write(contentsOf: patch)
            try out.seek(toOffset: entryEndOffset)

            records.append(PlainRecord(
                nameBytes: nameBytes,
                dosTime: dosTime,
                dosDate: dosDate,
                crc32: crc,
                compSize: UInt32(compBytes),
                uncompSize: UInt32(uncompBytes),
                localHeaderOffset: UInt32(headerOffset),
                method: method
            ))

            onProgress?(WriteProgress(
                bytesProcessed: bytesProcessed,
                totalBytes: selection.totalBytes,
                filesCompleted: index + 1,
                totalFiles: selection.items.count,
                currentFile: item.archivePath
            ))
        }

        let cdOffset = try out.offset()
        guard cdOffset < UInt64(UInt32.max) else {
            throw ZipWriteError.archiveTooLarge(cdOffset)
        }

        var cdData = Data()
        for rec in records {
            appendU32(&cdData, 0x02014b50)
            appendU16(&cdData, 0x0314) // Unix + spec 2.0
            appendU16(&cdData, 20)
            appendU16(&cdData, 0x0800) // UTF-8
            appendU16(&cdData, rec.method)
            appendU16(&cdData, rec.dosTime)
            appendU16(&cdData, rec.dosDate)
            appendU32(&cdData, rec.crc32)
            appendU32(&cdData, rec.compSize)
            appendU32(&cdData, rec.uncompSize)
            appendU16(&cdData, UInt16(rec.nameBytes.count))
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU32(&cdData, 0x81A4_0000)
            appendU32(&cdData, rec.localHeaderOffset)
            cdData.append(contentsOf: rec.nameBytes)
        }

        guard UInt64(cdData.count) <= BatonZipLimits.maxCentralDirectoryBytes,
              cdOffset + UInt64(cdData.count) + 22 <= BatonZipLimits.maxArchiveBytes,
              cdOffset + UInt64(cdData.count) + 22 < UInt64(UInt32.max) else {
            throw ZipWriteError.archiveTooLarge(cdOffset + UInt64(cdData.count) + 22)
        }

        try out.write(contentsOf: cdData)

        var eocd = Data(capacity: 22)
        appendU32(&eocd, 0x06054b50)
        appendU16(&eocd, 0)
        appendU16(&eocd, 0)
        appendU16(&eocd, UInt16(records.count))
        appendU16(&eocd, UInt16(records.count))
        appendU32(&eocd, UInt32(cdData.count))
        appendU32(&eocd, UInt32(cdOffset))
        appendU16(&eocd, 0)
        try out.write(contentsOf: eocd)

        let finalSize = try out.offset()
        try out.synchronize()
        try out.close()
        outClosed = true
        succeeded = true

        return WriteResult(archiveURL: destinationURL, archiveSize: finalSize, fileCount: records.count)
    }

    /// Packs small in-memory entries (such as a Private Note) into a standard
    /// unencrypted `.zip` archive entirely in RAM — zero temporary files written
    /// to disk. Intended for immediate in-memory `AgeCrypto.encrypt`.
    public static func writePlainInMemory(
        entries: [(name: String, data: Data)],
        modDate: Date = Date()
    ) throws -> Data {
        guard !entries.isEmpty else { throw ZipWriteError.noFiles }
        guard entries.count <= BatonZipLimits.maxEntries else {
            throw ZipWriteError.tooManyEntries(entries.count)
        }

        struct PlainMemRecord {
            let nameBytes: [UInt8]
            let dosTime: UInt16
            let dosDate: UInt16
            let crc32: UInt32
            let compSize: UInt32
            let uncompSize: UInt32
            let localHeaderOffset: UInt32
            let method: UInt16
        }

        let (dosTime, dosDate) = dosDateTime(modDate)
        var out = Data()
        var records: [PlainMemRecord] = []
        records.reserveCapacity(entries.count)

        for entry in entries {
            let cleanName = sanitizeInMemoryEntryName(entry.name)
            let nameBytes = Array(cleanName.utf8)
            var rawBytes = Array(entry.data)
            defer {
                rawBytes.withUnsafeMutableBytes { buf in
                    if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
                }
            }
            let crc = CRC32.update(0, bytes: rawBytes)
            let uncompCount = rawBytes.count

            let ext = (cleanName as NSString).pathExtension.lowercased()
            let shouldStore = rawBytes.isEmpty || precompressedExtensions.contains(ext)
            var method: UInt16 = shouldStore ? 0 : 8
            var payload = Data()
            if method == 8 {
                let deflater = try RawDeflater()
                try deflater.feed(rawBytes, finish: true) { chunk in
                    payload.append(contentsOf: chunk)
                }
                if payload.count >= rawBytes.count {
                    method = 0
                    payload = Data(rawBytes)
                }
            } else {
                payload = Data(rawBytes)
            }
            defer {
                payload.withUnsafeMutableBytes { buf in
                    if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
                }
            }

            let headerOffset = out.count
            guard headerOffset < Int(UInt32.max),
                  payload.count < Int(UInt32.max),
                  uncompCount < Int(UInt32.max) else {
                throw ZipWriteError.archiveTooLarge(UInt64(out.count + payload.count))
            }

            var lh = Data(capacity: 30 + nameBytes.count)
            appendU32(&lh, 0x04034b50)
            appendU16(&lh, 20)
            appendU16(&lh, 0x0800)
            appendU16(&lh, method)
            appendU16(&lh, dosTime)
            appendU16(&lh, dosDate)
            appendU32(&lh, crc)
            appendU32(&lh, UInt32(payload.count))
            appendU32(&lh, UInt32(uncompCount))
            appendU16(&lh, UInt16(nameBytes.count))
            appendU16(&lh, 0)
            lh.append(contentsOf: nameBytes)

            out.append(lh)
            out.append(payload)

            records.append(PlainMemRecord(
                nameBytes: nameBytes,
                dosTime: dosTime,
                dosDate: dosDate,
                crc32: crc,
                compSize: UInt32(payload.count),
                uncompSize: UInt32(uncompCount),
                localHeaderOffset: UInt32(headerOffset),
                method: method
            ))
        }

        let cdOffset = out.count
        var cdData = Data()
        for rec in records {
            appendU32(&cdData, 0x02014b50)
            appendU16(&cdData, 0x0314)
            appendU16(&cdData, 20)
            appendU16(&cdData, 0x0800)
            appendU16(&cdData, rec.method)
            appendU16(&cdData, rec.dosTime)
            appendU16(&cdData, rec.dosDate)
            appendU32(&cdData, rec.crc32)
            appendU32(&cdData, rec.compSize)
            appendU32(&cdData, rec.uncompSize)
            appendU16(&cdData, UInt16(rec.nameBytes.count))
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU16(&cdData, 0)
            appendU32(&cdData, 0x81A4_0000)
            appendU32(&cdData, rec.localHeaderOffset)
            cdData.append(contentsOf: rec.nameBytes)
        }

        guard UInt64(out.count + cdData.count + 22) <= BatonZipLimits.maxArchiveBytes else {
            throw ZipWriteError.archiveTooLarge(UInt64(out.count + cdData.count + 22))
        }
        out.append(cdData)

        var eocd = Data(capacity: 22)
        appendU32(&eocd, 0x06054b50)
        appendU16(&eocd, 0)
        appendU16(&eocd, 0)
        appendU16(&eocd, UInt16(records.count))
        appendU16(&eocd, UInt16(records.count))
        appendU32(&eocd, UInt32(cdData.count))
        appendU32(&eocd, UInt32(cdOffset))
        appendU16(&eocd, 0)
        out.append(eocd)
        return out
    }

    public static func sanitizeNoteFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = trimmed.unicodeScalars.filter {
            ($0.value >= 48 && $0.value <= 57) || // 0-9
            ($0.value >= 65 && $0.value <= 90) || // A-Z
            ($0.value >= 97 && $0.value <= 122) || // a-z
            $0 == "-" || $0 == "_" || $0 == "."
        }
        var name = String(String.UnicodeScalarView(allowed))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if name.isEmpty { name = "secret-note.txt" }
        if !name.lowercased().hasSuffix(".txt") {
            name += ".txt"
        }
        return name
    }

    private static func sanitizeInMemoryEntryName(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")
        return stripped.isEmpty ? "secret-note.txt" : stripped
    }

    // MARK: - Helpers

    private static func shouldIgnore(_ name: String) -> Bool {
        ignoredNames.contains(name) || name.hasPrefix("._")
    }

    private static func relativePath(from root: URL, to child: URL) -> String {
        let base = root.standardizedFileURL.path
        let full = child.standardizedFileURL.path
        if full.hasPrefix(base + "/") {
            return String(full.dropFirst(base.count + 1))
        }
        return child.lastPathComponent
    }

    private static func aesExtraRecord(actualMethod: UInt16) -> Data {
        var d = Data(capacity: 11)
        appendU16(&d, 0x9901) // WinZip AES header ID
        appendU16(&d, 7)      // Payload size
        appendU16(&d, 2)      // AE-2
        d.append(0x41)        // 'A'
        d.append(0x45)        // 'E'
        d.append(3)           // AES-256
        appendU16(&d, actualMethod)
        return d
    }

    private static func buildLocalHeader(
        nameBytes: [UInt8],
        extra: Data,
        dosTime: UInt16,
        dosDate: UInt16,
        compSize: UInt32,
        uncompSize: UInt32
    ) -> Data {
        var d = Data(capacity: 30 + nameBytes.count + extra.count)
        appendU32(&d, 0x04034b50) // Local File Header signature
        appendU16(&d, 51)         // Version needed: 5.1
        appendU16(&d, 0x0801)     // Encrypted + UTF-8, no data descriptor
        appendU16(&d, 99)         // Method 99 (WinZip AES)
        appendU16(&d, dosTime)
        appendU16(&d, dosDate)
        appendU32(&d, 0)          // CRC-32 = 0 (AE-2)
        appendU32(&d, compSize)
        appendU32(&d, uncompSize)
        appendU16(&d, UInt16(nameBytes.count))
        appendU16(&d, UInt16(extra.count))
        d.append(contentsOf: nameBytes)
        d.append(extra)
        return d
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 2026))
        let month = max(1, min(12, c.month ?? 1))
        let day = max(1, min(31, c.day ?? 1))
        let hour = max(0, min(23, c.hour ?? 0))
        let minute = max(0, min(59, c.minute ?? 0))
        let sec2 = max(0, min(29, (c.second ?? 0) / 2))
        let dosTime = UInt16((hour << 11) | (minute << 5) | sec2)
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    @inline(__always)
    private static func appendU16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xff))
        d.append(UInt8((v >> 8) & 0xff))
    }

    @inline(__always)
    private static func appendU32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xff))
        d.append(UInt8((v >> 8) & 0xff))
        d.append(UInt8((v >> 16) & 0xff))
        d.append(UInt8((v >> 24) & 0xff))
    }
}
