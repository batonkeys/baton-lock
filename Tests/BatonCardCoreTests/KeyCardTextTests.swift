import Foundation
import PDFKit
import Testing
@testable import BatonCardCore

/// The words on the printed keys. A printed key can't be corrected later, so these pin what
/// every key must say, which words must stay away, and that long names still fit on the page.
@Suite("Printed key wording")
struct KeyCardTextTests {
    private struct Sample {
        let file: String
        let data: Data
        let payload: String
        let lastLine: String
    }

    private func inheritance(
        _ file: String, holder: String, owner: String?, backup: String?, email: String?, outer: Int = 2
    ) throws -> Sample {
        let kp = try AgeCrypto.generateKeypair()
        let people = [
            KeyHolder(id: 1, name: holder, circle: .family, email: email),
            KeyHolder(id: 2, name: "Ben Example", circle: .family, email: nil),
        ] + (0..<outer).map { KeyHolder(id: 10 + $0, name: "Outer \($0)", circle: .friend, email: nil) }
        let set = try BatonKeyGenerator.generateKeySet(
            secretBytes: kp.secretBytes, publicKey: kp.publicKey, setId: "4K7M9P2R",
            createdDate: "2027-01-02", holders: people
        )
        let key = set.keys[0]
        let data = try KeyCardPDF.render(
            holderName: holder, setId: "4K7M9P2R", createdDate: "2027-01-02", ownerName: owner,
            backupContactName: backup, payload: key.payload, holderCircle: .family, holderEmail: email
        )
        return Sample(file: file, data: data, payload: key.payload, lastLine: "batonkeys.com/key")
    }

    private func personal(_ file: String, vault: String, label: String, n: Int, m: Int) throws -> Sample {
        let kp = try AgeCrypto.generateKeypair()
        let set = try BatonKeyGenerator.generatePersonalKeySet(
            secretBytes: kp.secretBytes, publicKey: kp.publicKey, setId: "9K4M2P7Q",
            createdDate: "2027-01-02", vaultName: vault, threshold: n,
            keys: (1...m).map { PersonalKeySpec(index: $0, label: label) }
        )
        let data = try KeyCardPDF.renderPersonal(
            vaultName: vault, keyIndex: 1, totalKeys: m, threshold: n, keyLabel: label,
            setId: "9K4M2P7Q", createdDate: "2027-01-02", publicKey: kp.publicKey, payload: set.keys[0].payload
        )
        return Sample(file: file, data: data, payload: set.keys[0].payload, lastLine: "batonkeys.com/recovery ↗")
    }

    private func samples() throws -> [Sample] {
        let long = "Maximiliana-Alexandrina Featherstonehaugh-Cholmondeley of Wolfeschlegelstein"
        return [
            try inheritance("inheritance", holder: "Claire Vance", owner: "Elena Vance", backup: "Fay Example", email: "claire@example.com"),
            try inheritance("inheritance-long", holder: long, owner: long, backup: long, email: "maximiliana.featherstonehaugh@long-example-domain.example.com"),
            try inheritance("inheritance-many", holder: "Claire Vance", owner: "Elena Vance", backup: "Fay Example", email: "claire@example.com", outer: 8),
            try inheritance("inheritance-many-long", holder: long, owner: long, backup: long, email: "claire@example.com", outer: 10),
            try inheritance("inheritance-12", holder: "Claire Vance", owner: "Elena Vance", backup: "Fay Example", email: "claire@example.com", outer: 12),
            try personal("personal", vault: "Family papers", label: "Home safe", n: 2, m: 3),
            try personal("personal-long", vault: "Bitcoin Cold Storage and Every Other Important Paper We Keep", label: "My parents’ house, second drawer of the desk in the study", n: 12, m: 12),
        ]
    }

    private func flat(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    @Test("Every printed key fits on one page, keeps its QR code, and has nothing cut off")
    func fitsOnOnePage() throws {
        for s in try samples() {
            if let dir = ProcessInfo.processInfo.environment["BATON_KEY_PDF_SAMPLES"] {
                try s.data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(s.file).pdf"))
            }
            let doc = try #require(PDFDocument(data: s.data))
            #expect(doc.pageCount == 1, "\(s.file)")
            let page = try #require(doc.page(at: 0))
            let text = flat(page.string ?? "")
            let last = doc.findString(s.lastLine, withOptions: .literal).last
            #expect((last?.bounds(for: page).minY ?? 0) > 24, "\(s.file): the footer runs off the page")
            #expect(text.contains(flat(KeyCardText.howToUse)), "\(s.file)")
            #expect(text.contains("github.com/batonkeys/baton-lock."), "\(s.file)")
            #expect(text.contains("If batonkeys.com is gone"), "\(s.file)")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(s.file)-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try s.data.write(to: url)
            #expect(try KeyCardScanner.scanPDF(at: url) == [s.payload], "\(s.file)")
        }
    }

    @Test("Printed keys use the agreed names and no jargon")
    func plainWords() throws {
        for s in try samples() {
            let text = flat(PDFDocument(data: s.data)?.page(at: 0)?.string ?? "")
            for word in ["recovery file", "recovery HTML", "open-source", "open source", "MiB", "CLI", "post-quantum",
                         "quorum", "encryption", "iPhone", "iPad", "coming soon", "split-key"] {
                #expect(!text.localizedCaseInsensitiveContains(word), "\(s.file) says “\(word)”")
            }
            #expect(text.contains("offline unlocking page"), "\(s.file)")
            #expect(text.contains("copy of the vault"), "\(s.file)")
        }
    }
}
