import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

public enum KeyScanError: Error, LocalizedError {
    case unreadableFile(String)
    case noKeyFound(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let name):
            return "Baton Lock couldn’t read “\(name)”. Choose a Key PDF or a photo of a key."
        case .noKeyFound(let name):
            return "There’s no key in “\(name)” that Baton Lock can read. If it’s a photo, take a sharper one, or type the key."
        }
    }
}

/// Offline QR + embedded-text recovery key scanner for PDFs and images using
/// Apple Vision and PDFKit (works on both macOS and iOS).
public enum KeyCardScanner {
    /// Extracts one or more validated `DMS3/...` card payloads from a PDF or image file.
    public static func scanFile(at url: URL) throws -> [String] {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            return try scanPDF(at: url)
        }
        return try scanImage(at: url)
    }

    public static func scanPDF(at url: URL) throws -> [String] {
        guard let doc = PDFDocument(url: url) else {
            throw KeyScanError.unreadableFile(url.lastPathComponent)
        }
        var found: [String] = []
        var seen = Set<String>()

        func addIfValid(_ candidate: String) {
            let norm = BatonCardPayload.normalize(candidate)
            guard !seen.contains(norm), (try? BatonCardPayload.decodeCard(norm)) != nil else { return }
            seen.insert(norm)
            found.append(norm)
        }

        // 1. Render each page at 2.5x scale and run Apple Vision QR detection.
        for idx in 0..<doc.pageCount {
            guard let page = doc.page(at: idx) else { continue }
            if let img = renderPDFPage(page, scale: 2.5) {
                for qr in detectQRCodes(in: img) {
                    addIfValid(qr)
                }
            }
            // 2. Fallback: parse embedded DMS3 text directly from the PDF page.
            if let text = page.string {
                for candidate in extractDMS3Candidates(from: text) {
                    addIfValid(candidate)
                }
            }
        }

        guard !found.isEmpty else {
            throw KeyScanError.noKeyFound(url.lastPathComponent)
        }
        return found
    }

    public static func scanImage(at url: URL) throws -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw KeyScanError.unreadableFile(url.lastPathComponent)
        }
        let valid = detectQRCodes(in: cgImage).compactMap { raw -> String? in
            let norm = BatonCardPayload.normalize(raw)
            return (try? BatonCardPayload.decodeCard(norm)) != nil ? norm : nil
        }
        guard !valid.isEmpty else {
            throw KeyScanError.noKeyFound(url.lastPathComponent)
        }
        return valid
    }

    public static func detectQRCodes(in cgImage: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    private static func renderPDFPage(_ page: PDFPage, scale: CGFloat) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(ceil(bounds.width * scale))
        let height = Int(ceil(bounds.height * scale))
        guard width > 0, height > 0 else { return nil }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    /// Scans raw PDF/pasted text for grouped `DMS4/...` or legacy `DMS3/...` sequences
    /// (tolerating spaces/newlines) and stops cleanly at the 6-character Crockford Base32
    /// checksum so surrounding instructions on the page are never consumed.
    public static func extractKeyCandidates(from text: String) -> [String] {
        // Grammar: DMS[34] / <8 setId> / <threshold> / <10 verifier> / <shares with dots> / <6 checksum>
        // Allow arbitrary whitespace/hyphens anywhere (including before or after '/').
        let pattern = #"D[\s-]*M[\s-]*S[\s-]*[34][\s-]*/[\s-]*(?:[0-9A-Za-z][\s-]*){8}/[\s-]*(?:[0-9][\s-]*){1,3}/[\s-]*(?:[0-9A-Za-z][\s-]*){10}/[\s-]*[0-9A-Za-z.\s-]+?/[\s-]*(?:[0-9A-Za-z][\s-]*){5}[0-9A-Za-z]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.map { ns.substring(with: $0.range) }
    }

    public static func extractDMS3Candidates(from text: String) -> [String] {
        extractKeyCandidates(from: text)
    }

    /// Extracts selectable-text `DMS4FP/<SETID>/<26-CHAR-FP>` update verification codes
    /// printed on Personal Vault Key PDFs. Does not interfere with DMS4/DMS3 key scanning.
    public static func extractFingerprintCodes(from text: String) -> [(setId: String, fingerprint: String)] {
        let pattern = #"D[\s-]*M[\s-]*S[\s-]*4[\s-]*F[\s-]*P[\s-]*/[\s-]*(?:[0-9A-Za-z][\s-]*){8}/[\s-]*(?:[0-9A-Za-z][\s-]*){25}[0-9A-Za-z]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [(setId: String, fingerprint: String)] = []
        var seen = Set<String>()
        for m in matches {
            let raw = ns.substring(with: m.range)
            if let parsed = BatonCardPayload.parseFingerprintCode(raw),
               let sid = parsed.setId {
                let key = "\(sid)/\(parsed.fingerprint)"
                if seen.insert(key).inserted {
                    out.append((setId: sid, fingerprint: parsed.fingerprint))
                }
            }
        }
        return out
    }

    /// Reads the selectable-text 128-bit `DMS4FP/...` update verification code from a Personal Vault Key PDF.
    public static func scanFingerprintFromPDF(at url: URL) throws -> (setId: String, fingerprint: String) {
        guard let doc = PDFDocument(url: url) else {
            throw KeyScanError.unreadableFile(url.lastPathComponent)
        }
        for idx in 0..<doc.pageCount {
            guard let page = doc.page(at: idx), let text = page.string else { continue }
            if let first = extractFingerprintCodes(from: text).first {
                return first
            }
        }
        throw KeyScanError.noKeyFound(url.lastPathComponent)
    }
}
