import Foundation
import Testing
@testable import BatonZipCore

@Suite("BatonZipCore AES-256 ZIP Engine")
struct BatonZipCoreTests {
    private func makeTempDir(_ name: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatonZipCoreTests-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Round-trip lock & unlock across compressible, binary, empty, and Unicode files")
    func roundTripNestedFolder() throws {
        let work = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: work) }

        let src = work.appendingPathComponent("Family Vault", isDirectory: true)
        let sub = src.appendingPathComponent("Legal & Estate", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        // 1. Compressible text file (large enough to span multiple 64 KiB chunks)
        let textBody = String(repeating: "Baton Keys heirloom vault recovery instructions.\n", count: 4_000)
        let textURL = sub.appendingPathComponent("instructions.txt")
        try textBody.write(to: textURL, atomically: true, encoding: .utf8)

        // 2. Pre-compressed binary file (.png extension -> stored method 0 inside AE-2)
        var pseudoPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for i in 0..<20_000 {
            pseudoPNG.append(UInt8((i &* 73 &+ 19) & 0xff))
        }
        let pngURL = src.appendingPathComponent("passport-scan.png")
        try pseudoPNG.write(to: pngURL)

        // 3. Empty file
        let emptyURL = src.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)

        // 4. Unicode filename
        let unicodeURL = sub.appendingPathComponent("clé-héritage-日本語.md")
        let unicodeBody = "Héritage — 安全な保管庫"
        try unicodeBody.write(to: unicodeURL, atomically: true, encoding: .utf8)

        // 5. macOS / Windows clutter that MUST be skipped
        try Data("junk".utf8).write(to: src.appendingPathComponent(".DS_Store"))
        try Data("thumbs".utf8).write(to: sub.appendingPathComponent("Thumbs.db"))
        let macosxDir = src.appendingPathComponent("__MACOSX", isDirectory: true)
        try FileManager.default.createDirectory(at: macosxDir, withIntermediateDirectories: true)
        try Data("resfork".utf8).write(to: macosxDir.appendingPathComponent("ghost.txt"))

        let selection = try ZipArchiveWriter.prepare(urls: [src])
        #expect(selection.items.count == 4)
        #expect(selection.skippedSystemFiles == 3)
        #expect(selection.sourceLabel == "Family Vault")
        #expect(selection.suggestedArchiveName.hasPrefix("baton-vault-"))
        #expect(selection.suggestedArchiveName.hasSuffix(".zip.age"))

        let zipURL = work.appendingPathComponent("vault.zip")
        let password = "correct-horse-battery-staple-🔑"
        let writeRes = try ZipArchiveWriter.write(selection: selection, password: password, to: zipURL)
        #expect(writeRes.fileCount == 4)
        #expect(writeRes.archiveSize > 0)

        if let exportPath = ProcessInfo.processInfo.environment["BATON_LOCK_FIXTURE_OUT"] {
            let dest = URL(fileURLWithPath: exportPath)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: zipURL, to: dest)
        }

        // Inspect without password
        let summary = try ZipArchiveReader.inspect(url: zipURL)
        #expect(summary.fileCount == 4)
        #expect(summary.allAES256 == true)
        #expect(summary.totalUncompressedBytes == selection.totalBytes)

        // Extract with correct password
        let outDir = work.appendingPathComponent("Unlocked", isDirectory: true)
        let extRes = try ZipArchiveReader.extract(url: zipURL, password: password, to: outDir)
        #expect(extRes.fileCount == 4)
        #expect(extRes.totalBytes == selection.totalBytes)

        let gotText = try String(contentsOf: outDir.appendingPathComponent("Family Vault/Legal & Estate/instructions.txt"), encoding: .utf8)
        #expect(gotText == textBody)

        let gotPNG = try Data(contentsOf: outDir.appendingPathComponent("Family Vault/passport-scan.png"))
        #expect(gotPNG == pseudoPNG)

        let gotEmpty = try Data(contentsOf: outDir.appendingPathComponent("Family Vault/empty.txt"))
        #expect(gotEmpty.isEmpty)

        let gotUnicode = try String(contentsOf: outDir.appendingPathComponent("Family Vault/Legal & Estate/clé-héritage-日本語.md"), encoding: .utf8)
        #expect(gotUnicode == unicodeBody)

        // Clutter must not exist
        #expect(!FileManager.default.fileExists(atPath: outDir.appendingPathComponent("Family Vault/.DS_Store").path))
    }

    @Test("Wrong passphrase fails fast and leaves no extracted folder behind")
    func wrongPasswordRejected() throws {
        let work = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: work) }

        let fileURL = work.appendingPathComponent("secret.txt")
        try "Top secret notes".write(to: fileURL, atomically: true, encoding: .utf8)

        let selection = try ZipArchiveWriter.prepare(urls: [fileURL])
        let zipURL = work.appendingPathComponent("secret.zip")
        _ = try ZipArchiveWriter.write(selection: selection, password: "right-password", to: zipURL)

        let outDir = work.appendingPathComponent("ShouldNotExist", isDirectory: true)
        #expect(throws: WinZipAESError.wrongPassword) {
            _ = try ZipArchiveReader.extract(url: zipURL, password: "wrong-password", to: outDir)
        }
        #expect(!FileManager.default.fileExists(atPath: outDir.path))
    }

    @Test("Ciphertext tampering is caught by HMAC-SHA1-80 and leaves no output")
    func tamperedCiphertextRejected() throws {
        let work = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: work) }

        let fileURL = work.appendingPathComponent("will.txt")
        try String(repeating: "Original clause.\n", count: 50).write(to: fileURL, atomically: true, encoding: .utf8)

        let selection = try ZipArchiveWriter.prepare(urls: [fileURL])
        let zipURL = work.appendingPathComponent("will.zip")
        _ = try ZipArchiveWriter.write(selection: selection, password: "strong-passphrase", to: zipURL)

        // Flip a byte inside the encrypted ciphertext (local header is 30 + 8 name + 11 extra = 49 bytes,
        // followed by 16B salt + 2B PVV = offset 67 is first ciphertext byte).
        var raw = try Data(contentsOf: zipURL)
        raw[67] ^= 0x01
        try raw.write(to: zipURL)

        let outDir = work.appendingPathComponent("TamperedOut", isDirectory: true)
        #expect(throws: WinZipAESError.authenticationFailed) {
            _ = try ZipArchiveReader.extract(url: zipURL, password: "strong-passphrase", to: outDir)
        }
        #expect(!FileManager.default.fileExists(atPath: outDir.path))
    }

    @Test("Rejects empty selection and non-ZIP files cleanly")
    func errorHandling() throws {
        let work = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: work) }

        let emptyDir = work.appendingPathComponent("EmptyFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try Data("junk".utf8).write(to: emptyDir.appendingPathComponent(".DS_Store"))

        #expect(throws: ZipWriteError.self) {
            _ = try ZipArchiveWriter.prepare(urls: [emptyDir])
        }

        let notAZip = work.appendingPathComponent("plain.txt")
        try "hello world".write(to: notAZip, atomically: true, encoding: .utf8)
        #expect(throws: ZipReadError.notAZip) {
            _ = try ZipArchiveReader.inspect(url: notAZip)
        }
    }

    @Test("Rejects zip-slip path traversal entries")
    func rejectsZipSlip() throws {
        let work = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: work) }

        // Build a valid archive with a 9-char filename "safe1.txt" then patch filename to "../up.txt"
        // in both local header and central directory.
        let fileURL = work.appendingPathComponent("safe1.txt")
        try "payload".write(to: fileURL, atomically: true, encoding: .utf8)

        let selection = try ZipArchiveWriter.prepare(urls: [fileURL])
        let zipURL = work.appendingPathComponent("slip.zip")
        _ = try ZipArchiveWriter.write(selection: selection, password: "pw", to: zipURL)

        var raw = try Data(contentsOf: zipURL)
        let needle = Data("safe1.txt".utf8)
        let replacement = Data("../up.txt".utf8)
        var searchStart = raw.startIndex
        var replaced = 0
        while let range = raw.range(of: needle, in: searchStart..<raw.endIndex) {
            raw.replaceSubrange(range, with: replacement)
            searchStart = range.upperBound
            replaced += 1
        }
        #expect(replaced == 2)
        try raw.write(to: zipURL)

        let outDir = work.appendingPathComponent("SafeExtract", isDirectory: true)
        #expect(throws: ZipReadError.unsafePath("../up.txt")) {
            _ = try ZipArchiveReader.extract(url: zipURL, password: "pw", to: outDir)
        }
        #expect(!FileManager.default.fileExists(atPath: work.appendingPathComponent("up.txt").path))
    }

    @Test("Plain standard ZIP round-trip writePlain & extractPlain with CRC-32 verification")
    func plainZipRoundTrip() throws {
        let work = try makeTempDir("plain")
        defer { try? FileManager.default.removeItem(at: work) }

        let src = work.appendingPathComponent("My Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let text = String(repeating: "Standard ZIP inside age v1 container.\n", count: 500)
        try text.write(to: src.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let bin = Data((0..<12_000).map { UInt8(($0 &* 31 &+ 7) & 0xff) })
        try bin.write(to: src.appendingPathComponent("photo.jpg"))

        let sel = try ZipArchiveWriter.prepare(urls: [src])
        let zipURL = work.appendingPathComponent("plain.zip")
        let wr = try ZipArchiveWriter.writePlain(selection: sel, to: zipURL)
        #expect(wr.fileCount == 2)

        let outDir = work.appendingPathComponent("Out", isDirectory: true)
        let ex = try ZipArchiveReader.extractPlain(url: zipURL, to: outDir)
        #expect(ex.fileCount == 2)
        #expect(try String(contentsOf: outDir.appendingPathComponent("My Vault/notes.txt"), encoding: .utf8) == text)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("My Vault/photo.jpg")) == bin)
    }

    @Test("In-memory Private Note round-trip writes zero files to disk and enforces zip-slip & size bounds")
    func inMemoryPrivateNoteRoundTripAndGuards() throws {
        let seedNote = """
        abandon abandon abandon abandon abandon abandon
        abandon abandon abandon abandon abandon about
        passphrase: heirloom-test-phrase
        derivation: m/84'/0'/0'
        """
        let noteBytes = Data(seedNote.utf8)
        let zipData = try ZipArchiveWriter.writePlainInMemory(entries: [(name: "secret-note.txt", data: noteBytes)])
        #expect(!zipData.isEmpty)

        let extracted = try ZipArchiveReader.extractSingleTextNoteInMemory(from: zipData)
        #expect(extracted?.filename == "secret-note.txt")
        #expect(extracted?.text == seedNote)
        #expect(extracted?.byteCount == noteBytes.count)

        // Multi-file archive returns nil (falls back to normal folder extraction)
        let multiZip = try ZipArchiveWriter.writePlainInMemory(entries: [
            (name: "a.txt", data: Data("one".utf8)),
            (name: "b.txt", data: Data("two".utf8)),
        ])
        #expect(try ZipArchiveReader.extractSingleTextNoteInMemory(from: multiZip) == nil)

        // Note exceeding maxNoteBytes returns nil (does not extract in memory)
        #expect(try ZipArchiveReader.extractSingleTextNoteInMemory(from: zipData, maxNoteBytes: 10) == nil)

        // Zip-slip inside in-memory ZIP is rejected
        var poisoned = try ZipArchiveWriter.writePlainInMemory(entries: [(name: "safe1.txt", data: Data("hi".utf8))])
        let needle = Data("safe1.txt".utf8)
        let replacement = Data("../up.txt".utf8)
        var searchStart = poisoned.startIndex
        while let range = poisoned.range(of: needle, in: searchStart..<poisoned.endIndex) {
            poisoned.replaceSubrange(range, with: replacement)
            searchStart = range.upperBound
        }
        #expect(throws: ZipReadError.unsafePath("../up.txt")) {
            _ = try ZipArchiveReader.extractSingleTextNoteInMemory(from: poisoned)
        }
    }
}
