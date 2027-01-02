import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// Pure CoreGraphics + CoreText + CoreImage A4 heirloom recovery key PDF writer.
/// Zero AppKit/UIKit dependencies so it runs identically on macOS and iOS.
public enum KeyCardPDF {
    private static let pageW: CGFloat = 595.28 // A4 width in points
    private static let pageH: CGFloat = 841.89 // A4 height in points
    private static let margin: CGFloat = 46.0
    private static let qrSize: CGFloat = 186.0 // ~65.6 mm — generous print & phone-camera target

    private static let foldMap: [Character: String] = [
        "ß": "ss", "æ": "ae", "Æ": "ae", "œ": "oe", "Œ": "oe",
        "ø": "o", "Ø": "o", "ł": "l", "Ł": "l", "đ": "d", "Đ": "d",
        "ð": "d", "Ð": "d", "þ": "th", "Þ": "th", "ı": "i",
    ]

    /// Exact port of `nameSlug` in batonkey/cards/lib/key-pdf.js.
    public static func nameSlug(_ name: String) -> String {
        let folded = name.map { foldMap[$0] ?? String($0) }.joined()
        let decomposed = folded.decomposedStringWithCompatibilityMapping
        let stripped = decomposed.unicodeScalars.filter { !$0.properties.isDiacritic }
        var lowered = String(String.UnicodeScalarView(stripped)).lowercased()
        lowered = lowered.replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        lowered = lowered.replacingOccurrences(of: #"[^a-z0-9-]"#, with: "", options: .regularExpression)
        lowered = lowered.replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
        lowered = lowered.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return lowered.isEmpty ? "holder" : lowered
    }

    public static func filename(
        createdDate: String,
        setId: String,
        holderName: String,
        duplicateIndex: Int? = nil
    ) -> String {
        let cleanSet = setId.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let slug = nameSlug(holderName)
        let suffix = duplicateIndex.map { "-\($0)" } ?? ""
        if cleanSet.isEmpty {
            return "\(createdDate)-batonkeys-\(slug)\(suffix).pdf"
        }
        return "\(createdDate)-batonkeys-\(cleanSet)-\(slug)\(suffix).pdf"
    }

    /// Computes clean, collision-free PDF filenames for all holders in a set.
    /// Distinct names stay clean (`YYYY-MM-DD-batonkeys-SETID-mark.pdf`);
    /// only holders whose slugs collide receive a `-1`, `-2` suffix.
    public static func filenames(createdDate: String, setId: String, holders: [KeyHolder]) -> [Int: String] {
        var counts: [String: Int] = [:]
        for h in holders {
            counts[nameSlug(h.name), default: 0] += 1
        }
        var seen: [String: Int] = [:]
        var out: [Int: String] = [:]
        for h in holders {
            let slug = nameSlug(h.name)
            if (counts[slug] ?? 0) > 1 {
                let idx = (seen[slug] ?? 0) + 1
                seen[slug] = idx
                out[h.id] = filename(createdDate: createdDate, setId: setId, holderName: h.name, duplicateIndex: idx)
            } else {
                out[h.id] = filename(createdDate: createdDate, setId: setId, holderName: h.name)
            }
        }
        return out
    }

    public static func filename(createdDate: String, holderName: String) -> String {
        "\(createdDate)-batonkeys-\(nameSlug(holderName)).pdf"
    }

    /// Collision-free deterministic filename for a Personal Vault Key PDF:
    /// `YYYY-MM-DD-batonlock-<SETID>-key-<i>[-<label-slug>].pdf`.
    public static func personalFilename(
        createdDate: String,
        setId: String,
        keyIndex: Int,
        label: String? = nil
    ) -> String {
        let cleanSet = setId.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let labelPart = trimmedLabel.isEmpty ? "" : "-\(nameSlug(trimmedLabel))"
        if cleanSet.isEmpty {
            return "\(createdDate)-batonlock-key-\(keyIndex)\(labelPart).pdf"
        }
        return "\(createdDate)-batonlock-\(cleanSet)-key-\(keyIndex)\(labelPart).pdf"
    }

    private static let months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    public static func humanDate(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3,
              let m = Int(parts[1]), m >= 1, m <= 12,
              let d = Int(parts[2]) else { return iso }
        return "\(d) \(months[m - 1]) \(parts[0])"
    }

    public static func ownerFirstName(_ ownerName: String?) -> String {
        guard let raw = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let first = raw.split(whereSeparator: \.isWhitespace).first else {
            return "Owner"
        }
        return String(first)
    }

    /// Generates an A4 heirloom recovery key PDF as `Data`.
    public static func render(
        holderName: String,
        setId: String,
        createdDate: String,
        ownerName: String?,
        backupContactName: String?,
        payload: String,
        holderCircle: HolderCircle? = nil,
        holderEmail: String? = nil,
        linkedToBatonKeys: Bool = true
    ) throws -> Data {
        // Long names or a long key push the text down. Use the roomiest layout that fits the page,
        // and never hand out a key with something missing.
        for fit in PageFit.all where linkedToBatonKeys || !fit.showsAbout {
            let page = try renderPage(
                holderName: oneLine(holderName), setId: setId, createdDate: createdDate, ownerName: ownerName,
                backupContactName: backupContactName.map(oneLine), payload: payload, holderCircle: holderCircle,
                holderEmail: linkedToBatonKeys ? holderEmail : nil, linkedToBatonKeys: linkedToBatonKeys, fit: fit
            )
            if page.fits { return page.data }
        }
        throw CardError.badFormat("There are too many trustees for keys that fit on one page. Take out some outer-circle trustees and start again.")
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How much room the text below the key takes. Names are only shortened when nothing else fits.
    private struct PageFit {
        let bodySize: CGFloat
        let lineHeight: CGFloat
        let gap: CGFloat
        let showsAbout: Bool
        let nameLimit: Int
        let codeStep: CGFloat
        let codeSize: CGFloat

        static let all = [
            PageFit(bodySize: 9.8, lineHeight: 14.5, gap: 1, showsAbout: true, nameLimit: 200, codeStep: 16.5, codeSize: 9.5),
            PageFit(bodySize: 9.8, lineHeight: 13.5, gap: 0.7, showsAbout: false, nameLimit: 200, codeStep: 16.5, codeSize: 9.5),
            PageFit(bodySize: 9.0, lineHeight: 12, gap: 0.55, showsAbout: false, nameLimit: 200, codeStep: 14, codeSize: 9.5),
            PageFit(bodySize: 8.0, lineHeight: 10.4, gap: 0.4, showsAbout: false, nameLimit: 60, codeStep: 12, codeSize: 9),
            PageFit(bodySize: 7.5, lineHeight: 9.4, gap: 0.3, showsAbout: false, nameLimit: 40, codeStep: 10.5, codeSize: 8.5),
        ]

        static let personal = [
            PageFit(bodySize: 9.6, lineHeight: 14.2, gap: 1, showsAbout: false, nameLimit: 60, codeStep: 16.5, codeSize: 9.5),
            PageFit(bodySize: 9.0, lineHeight: 12, gap: 0.6, showsAbout: false, nameLimit: 60, codeStep: 15, codeSize: 9.5),
            PageFit(bodySize: 8.5, lineHeight: 11, gap: 0.5, showsAbout: false, nameLimit: 40, codeStep: 14, codeSize: 9.5),
        ]

        func clip(_ name: String) -> String {
            name.count <= nameLimit ? name : name.prefix(nameLimit - 1).trimmingCharacters(in: .whitespaces) + "…"
        }
    }

    private static func renderPage(
        holderName fullHolderName: String,
        setId: String,
        createdDate: String,
        ownerName: String?,
        backupContactName: String?,
        payload: String,
        holderCircle: HolderCircle?,
        holderEmail: String?,
        linkedToBatonKeys: Bool,
        fit: PageFit
    ) throws -> (data: Data, fits: Bool) {
        let holderName = fit.clip(fullHolderName)
        guard let qrCGImage = makeQRCodeImage(payload: payload) else {
            throw CardError.badFormat("Could not generate QR code for recovery key.")
        }

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CardError.badFormat("Could not initialize PDF context.")
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let white = CGColor(colorSpace: cs, components: [1, 1, 1, 1])!
        let ink = CGColor(colorSpace: cs, components: [0.090, 0.086, 0.078, 1])!
        let muted = CGColor(colorSpace: cs, components: [0.330, 0.320, 0.295, 1])!
        let subtle = CGColor(colorSpace: cs, components: [0.470, 0.455, 0.420, 1])!
        let emerald = CGColor(colorSpace: cs, components: [0.106, 0.329, 0.251, 1])!
        // Deeper print-safe brass so eyebrows stay legible on B&W laser printers too.
        let brass = CGColor(colorSpace: cs, components: [0.490, 0.376, 0.153, 1])!
        let hairline = CGColor(colorSpace: cs, components: [0.805, 0.785, 0.735, 1])!
        let softBox = CGColor(colorSpace: cs, components: [0.972, 0.966, 0.949, 1])!

        let emeraldSoft = CGColor(colorSpace: cs, components: [0.922, 0.961, 0.941, 1])!
        let emeraldLine = CGColor(colorSpace: cs, components: [0.710, 0.835, 0.776, 1])!
        let stoneSoft = CGColor(colorSpace: cs, components: [0.945, 0.937, 0.914, 1])!

        let who = fit.clip(ownerFirstName(ownerName))
        let textW = pageW - margin * 2

        ctx.beginPDFPage(nil)
        // Flip coordinate system to top-left origin for readable layout math.
        ctx.translateBy(x: 0, y: pageH)
        ctx.scaleBy(x: 1, y: -1)

        // Top forest-emerald heirloom accent bar
        ctx.setFillColor(emerald)
        ctx.fill(CGRect(x: 0, y: 0, width: pageW, height: 6))

        var y: CGFloat = 38

        // Header row: Baton Keys vector key mark + wordmark on left, Set + Date on right
        drawKeyMark(in: ctx, rect: CGRect(x: margin, y: y, width: 24, height: 24), emerald: emerald, white: white)

        drawText(
            "Baton Keys",
            in: ctx,
            rect: CGRect(x: margin + 32, y: y + 2, width: 170, height: 22),
            font: CTFontCreateWithName("Georgia-Bold" as CFString, 16, nil),
            color: emerald
        )

        let metaFont = CTFontCreateWithName("Helvetica" as CFString, 9.5, nil)
        let metaText = "Set \(setId)   ·   Made \(humanDate(createdDate))"
        drawText(
            metaText,
            in: ctx,
            rect: CGRect(x: margin + 200, y: y + 6, width: textW - 200, height: 16),
            font: metaFont,
            color: muted,
            alignment: .right
        )

        y += 38
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.9)
        ctx.move(to: CGPoint(x: margin, y: y))
        ctx.addLine(to: CGPoint(x: pageW - margin, y: y))
        ctx.strokePath()
        y += 20

        // Eyebrow, Heading, Recipient + Print-safe cue
        drawText(
            "A RECOVERY KEY",
            in: ctx,
            rect: CGRect(x: margin, y: y, width: textW, height: 14),
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            color: brass
        )
        y += 16

        drawText(
            "A key from \(who)",
            in: ctx,
            rect: CGRect(x: margin, y: y, width: textW, height: 34),
            font: CTFontCreateWithName("Georgia" as CFString, 27, nil),
            color: ink
        )
        y += 36

        let forResult = drawAttributedForLine(
            holderName: holderName,
            in: ctx,
            x: margin,
            y: y,
            width: textW * 0.52,
            ink: ink,
            muted: muted
        )
        if let circle = holderCircle {
            let pillText = circle.label
            let pillFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 8.5, nil)
            let pillW: CGFloat = circle == .family ? 68 : 70
            let pillH: CGFloat = 17
            let pillX = min(margin + forResult.width + 10, margin + textW * 0.55)
            let pillRect = CGRect(x: pillX, y: y + 1.5, width: pillW, height: pillH)
            ctx.setFillColor(circle == .family ? emeraldSoft : stoneSoft)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(circle == .family ? emeraldLine : hairline)
            ctx.setLineWidth(0.75)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
            ctx.strokePath()
            drawText(
                pillText,
                in: ctx,
                rect: CGRect(x: pillRect.minX, y: pillRect.minY + 3.2, width: pillRect.width, height: 12),
                font: pillFont,
                color: circle == .family ? emerald : muted,
                alignment: .center
            )
        }
        drawText(
            "Keep private · Safe to print",
            in: ctx,
            rect: CGRect(x: margin + textW * 0.62, y: y + 4, width: textW * 0.38, height: 16),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: subtle,
            alignment: .right
        )
        y += forResult.height

        if let cleanEmail = holderEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanEmail.isEmpty {
            drawText(
                "Baton Keys will write to \(cleanEmail)",
                in: ctx,
                rect: CGRect(x: margin, y: y + 1, width: textW, height: 15),
                font: CTFontCreateWithName("Helvetica" as CFString, 9.8, nil),
                color: muted
            )
            y += 17
        }
        y += 14

        // QR + Numbered Slashed-Zero Fallback Card
        let payloadLines = BatonCardPayload.groupPayload(payload)
        let qrPad: CGFloat = 16
        let lineStep = fit.codeStep
        let codeBlockH = CGFloat(payloadLines.count) * lineStep + 82
        let boxH = max(qrSize + qrPad * 2, codeBlockH + qrPad * 2)
        let boxRect = CGRect(x: margin, y: y, width: textW, height: boxH)

        ctx.setFillColor(softBox)
        ctx.addPath(CGPath(roundedRect: boxRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: boxRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()

        // White quiet-zone frame behind razor-sharp vector QR
        let qrOuter = CGRect(x: margin + qrPad, y: y + (boxH - qrSize) / 2, width: qrSize, height: qrSize)
        ctx.setFillColor(white)
        ctx.addPath(CGPath(roundedRect: qrOuter, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: qrOuter, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.strokePath()

        let innerQuiet: CGFloat = 10
        drawVectorQRCode(from: qrCGImage, in: ctx, rect: qrOuter.insetBy(dx: innerQuiet, dy: innerQuiet))

        // Right column: Scan guidance + numbered Menlo fallback lines (slashed zero) + format footer
        let wordsX = margin + qrPad + qrSize + 20
        let wordsW = pageW - margin - qrPad - wordsX
        var wy = y + qrPad + 2

        drawText(
            "TO USE THIS KEY",
            in: ctx,
            rect: CGRect(x: wordsX, y: wy, width: wordsW, height: 13),
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 8.5, nil),
            color: emerald
        )
        wy += 15

        let introH = drawWrappedText(
            KeyCardText.howToUse,
            in: ctx,
            x: wordsX,
            y: wy,
            width: wordsW,
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: muted,
            lineHeight: 13
        )
        wy += introH + 10

        let numFont = CTFontCreateWithName("Menlo-Regular" as CFString, 8.5, nil)
        let monoFont = CTFontCreateWithName("Menlo-Regular" as CFString, fit.codeSize, nil)
        for (idx, line) in payloadLines.enumerated() {
            drawText(
                "\(idx + 1)",
                in: ctx,
                rect: CGRect(x: wordsX, y: wy + 0.5, width: 14, height: 14),
                font: numFont,
                color: subtle
            )
            drawText(
                line,
                in: ctx,
                rect: CGRect(x: wordsX + 16, y: wy, width: wordsW - 16, height: 15),
                font: monoFont,
                color: ink
            )
            wy += lineStep
        }

        let keyFormatLabel = payload.uppercased().hasPrefix("DMS3/") ? "DMS3" : "DMS4"
        drawText(
            "Set \(setId) · Key format \(keyFormatLabel)",
            in: ctx,
            rect: CGRect(x: wordsX, y: boxRect.maxY - qrPad - 12, width: wordsW, height: 13),
            font: CTFontCreateWithName("Helvetica" as CFString, 8.5, nil),
            color: subtle
        )

        y += boxH + 26 * fit.gap

        // 2x2 Editorial Guidance Grid (canonical vault / trustees vocabulary, print-balanced)
        let colGap: CGFloat = 24
        let colW = (textW - colGap) / 2
        let col2X = margin + colW + colGap

        let sections = KeyCardText.inheritanceSections(
            who: who, backupContactName: backupContactName.map(fit.clip), linkedToBatonKeys: linkedToBatonKeys
        )

        let secTitleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 10.5, nil)
        let secBodyFont = CTFontCreateWithName("Helvetica" as CFString, fit.bodySize, nil)

        func drawSection(title: String, body: String, x: CGFloat, topY: CGFloat) -> CGFloat {
            drawText(title, in: ctx, rect: CGRect(x: x, y: topY, width: colW, height: 15), font: secTitleFont, color: ink)
            let bh = drawWrappedText(body, in: ctx, x: x, y: topY + 17, width: colW, font: secBodyFont, color: muted, lineHeight: fit.lineHeight)
            return 17 + bh
        }

        // Row 1
        let h1L = drawSection(
            title: sections[0].title,
            body: sections[0].body,
            x: margin,
            topY: y
        )
        let h1R = drawSection(
            title: sections[1].title,
            body: sections[1].body,
            x: col2X,
            topY: y
        )
        y += max(h1L, h1R) + 18 * fit.gap

        // Subtle horizontal hairline separating the two editorial rows
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: margin, y: y))
        ctx.addLine(to: CGPoint(x: pageW - margin, y: y))
        ctx.strokePath()
        y += 18 * fit.gap

        // Row 2
        let h2L = drawSection(
            title: sections[2].title,
            body: sections[2].body,
            x: margin,
            topY: y
        )
        let h2R = drawSection(
            title: sections[3].title,
            body: sections[3].body,
            x: col2X,
            topY: y
        )
        let contentBottom = y + max(h2L, h2R)

        // Dignified separated Colophon Footer ("About Baton Keys" + clickable batonkeys.com/key)
        let colophonH: CGFloat = fit.showsAbout ? 92 : 62
        let bottomMargin: CGFloat = fit.showsAbout ? margin : 30
        let colophonY = max(contentBottom + 20 * fit.gap, pageH - bottomMargin - colophonH)
        let fits = colophonY + colophonH <= pageH - 24
        let colophonRect = CGRect(x: margin, y: colophonY, width: textW, height: colophonH)

        ctx.setFillColor(softBox)
        ctx.addPath(CGPath(roundedRect: colophonRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.9)
        ctx.addPath(CGPath(roundedRect: colophonRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()

        let cPad: CGFloat = 15
        let cX = colophonRect.minX + cPad
        let cW = colophonRect.width - cPad * 2
        var cy = colophonRect.minY + 14

        drawKeyMark(in: ctx, rect: CGRect(x: cX, y: cy, width: 16, height: 16), emerald: emerald, white: white)
        drawText(
            "Baton Keys",
            in: ctx,
            rect: CGRect(x: cX + 22, y: cy + 0.5, width: 92, height: 16),
            font: CTFontCreateWithName("Georgia-Bold" as CFString, 11.5, nil),
            color: emerald
        )
        drawText(
            "·   Digital inheritance for your family",
            in: ctx,
            rect: CGRect(x: cX + 94, y: cy + 1.5, width: cW - 94, height: 15),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: muted
        )
        cy += 21

        if fit.showsAbout {
            _ = drawWrappedText(
                KeyCardText.aboutBatonKeys,
                in: ctx,
                x: cX,
                y: cy,
                width: cW,
                font: CTFontCreateWithName("Helvetica" as CFString, 9.2, nil),
                color: muted,
                lineHeight: 13
            )
            cy += 30
        }

        drawText(
            "Questions about this key?",
            in: ctx,
            rect: CGRect(x: cX, y: cy, width: cW - 135, height: 15),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.2, nil),
            color: subtle
        )

        let linkRectFlipped = CGRect(x: cX + cW - 132, y: cy - 1, width: 132, height: 16)
        drawText(
            "batonkeys.com/key ↗",
            in: ctx,
            rect: linkRectFlipped,
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.8, nil),
            color: emerald,
            alignment: .right
        )

        // Attach a real clickable PDF URI annotation (using current flipped CTM, which CGContext.setURL maps cleanly).
        if let keyURL = URL(string: "https://batonkeys.com/key") {
            ctx.setURL(keyURL as CFURL, for: linkRectFlipped)
        }

        ctx.endPDFPage()
        ctx.closePDF()

        return (pdfData as Data, fits)
    }

    /// Generates an A4 Heirloom Personal Vault Key PDF (strictly ONE QR code per page
    /// for 100% single-QR compatibility with jsQR / offline HTML and iOS Vision camera,
    /// plus selectable-text 128-bit `DMS4FP/...` update verification code).
    public static func renderPersonal(
        vaultName: String,
        keyIndex: Int,
        totalKeys: Int,
        threshold: Int,
        keyLabel: String?,
        setId: String,
        createdDate: String,
        publicKey: String,
        payload: String
    ) throws -> Data {
        for fit in PageFit.personal {
            let page = try renderPersonalPage(
                vaultName: oneLine(vaultName), keyIndex: keyIndex, totalKeys: totalKeys, threshold: threshold,
                keyLabel: keyLabel.map(oneLine), setId: setId, createdDate: createdDate, publicKey: publicKey,
                payload: payload, fit: fit
            )
            if page.fits { return page.data }
        }
        throw CardError.badFormat("The key doesn’t fit on one page. Use a shorter vault name or key label.")
    }

    private static func renderPersonalPage(
        vaultName: String,
        keyIndex: Int,
        totalKeys: Int,
        threshold: Int,
        keyLabel: String?,
        setId: String,
        createdDate: String,
        publicKey: String,
        payload: String,
        fit: PageFit
    ) throws -> (data: Data, fits: Bool) {
        guard let qrCGImage = makeQRCodeImage(payload: payload) else {
            throw CardError.badFormat("Could not generate QR code for recovery key.")
        }

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CardError.badFormat("Could not initialize PDF context.")
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let white = CGColor(colorSpace: cs, components: [1, 1, 1, 1])!
        let ink = CGColor(colorSpace: cs, components: [0.090, 0.086, 0.078, 1])!
        let muted = CGColor(colorSpace: cs, components: [0.330, 0.320, 0.295, 1])!
        let subtle = CGColor(colorSpace: cs, components: [0.470, 0.455, 0.420, 1])!
        let emerald = CGColor(colorSpace: cs, components: [0.106, 0.329, 0.251, 1])!
        let brass = CGColor(colorSpace: cs, components: [0.490, 0.376, 0.153, 1])!
        let hairline = CGColor(colorSpace: cs, components: [0.805, 0.785, 0.735, 1])!
        let softBox = CGColor(colorSpace: cs, components: [0.972, 0.966, 0.949, 1])!
        let emeraldSoft = CGColor(colorSpace: cs, components: [0.922, 0.961, 0.941, 1])!
        let emeraldLine = CGColor(colorSpace: cs, components: [0.710, 0.835, 0.776, 1])!

        let cleanVaultName: String = {
            let trimmed = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "Personal Vault" }
            return fit.clip(String(trimmed.prefix(60)))
        }()
        let cleanLabel = fit.clip(keyLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let textW = pageW - margin * 2

        ctx.beginPDFPage(nil)
        ctx.translateBy(x: 0, y: pageH)
        ctx.scaleBy(x: 1, y: -1)

        // Top emerald heirloom accent bar
        ctx.setFillColor(emerald)
        ctx.fill(CGRect(x: 0, y: 0, width: pageW, height: 6))

        var y: CGFloat = 38

        // Header row
        drawKeyMark(in: ctx, rect: CGRect(x: margin, y: y, width: 24, height: 24), emerald: emerald, white: white)
        drawText(
            "Baton Lock",
            in: ctx,
            rect: CGRect(x: margin + 32, y: y + 2, width: 170, height: 22),
            font: CTFontCreateWithName("Georgia-Bold" as CFString, 16, nil),
            color: emerald
        )
        drawText(
            "Set \(setId)   ·   Made \(humanDate(createdDate))",
            in: ctx,
            rect: CGRect(x: margin + 200, y: y + 6, width: textW - 200, height: 16),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: muted,
            alignment: .right
        )

        y += 38
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.9)
        ctx.move(to: CGPoint(x: margin, y: y))
        ctx.addLine(to: CGPoint(x: pageW - margin, y: y))
        ctx.strokePath()
        y += 20

        // Eyebrow & Vault title
        drawText(
            "PERSONAL VAULT KEY",
            in: ctx,
            rect: CGRect(x: margin, y: y, width: textW, height: 14),
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            color: brass
        )
        y += 16

        let titleH = drawWrappedText(
            cleanVaultName,
            in: ctx,
            x: margin,
            y: y,
            width: textW,
            font: CTFontCreateWithName("Georgia" as CFString, 25, nil),
            color: ink,
            lineHeight: 30
        )
        y += max(34, titleH + 2)

        // Subtitle row: Key i of m [· Label] + emerald quorum pill + print-safe cue
        let subtitlePrefix = cleanLabel.isEmpty
            ? "Key \(keyIndex) of \(totalKeys)"
            : "Key \(keyIndex) of \(totalKeys) · \(cleanLabel)"
        let subFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 13.5, nil)
        let subAttr = CFAttributedStringCreate(nil, subtitlePrefix as CFString, [
            kCTFontAttributeName: subFont,
            kCTForegroundColorAttributeName: ink,
        ] as CFDictionary)!
        let subFramesetter = CTFramesetterCreateWithAttributedString(subAttr)
        let subSize = CTFramesetterSuggestFrameSizeWithConstraints(
            subFramesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: textW * 0.56, height: 48), nil
        )
        let subH = max(20, ceil(subSize.height) + 4)
        drawText(
            subtitlePrefix,
            in: ctx,
            rect: CGRect(x: margin, y: y, width: textW * 0.56, height: subH),
            font: subFont,
            color: ink
        )

        let pillText = threshold == totalKeys
            ? "All \(totalKeys) keys needed"
            : "Any \(threshold) of \(totalKeys) open it"
        let pillFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 8.5, nil)
        let pillW: CGFloat = 98
        let pillH: CGFloat = 17
        let pillX = min(margin + ceil(subSize.width) + 10, margin + textW * 0.57)
        let pillRect = CGRect(x: pillX, y: y + 1, width: pillW, height: pillH)
        ctx.setFillColor(emeraldSoft)
        ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(emeraldLine)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
        ctx.strokePath()
        drawText(
            pillText,
            in: ctx,
            rect: CGRect(x: pillRect.minX, y: pillRect.minY + 3.2, width: pillRect.width, height: 12),
            font: pillFont,
            color: emerald,
            alignment: .center
        )

        drawText(
            "Keep private · Safe to print",
            in: ctx,
            rect: CGRect(x: margin + textW * 0.65, y: y + 3, width: textW * 0.35, height: 16),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.2, nil),
            color: subtle,
            alignment: .right
        )
        y += subH + 12

        // QR + Numbered Slashed-Zero Fallback Card (STRICTLY ONE QR CODE ON THE ENTIRE PAGE)
        let payloadLines = BatonCardPayload.groupPayload(payload)
        let qrPad: CGFloat = 16
        let lineStep = fit.codeStep
        let codeBlockH = CGFloat(payloadLines.count) * lineStep + 82
        let boxH = max(qrSize + qrPad * 2, codeBlockH + qrPad * 2)
        let boxRect = CGRect(x: margin, y: y, width: textW, height: boxH)

        ctx.setFillColor(softBox)
        ctx.addPath(CGPath(roundedRect: boxRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: boxRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()

        let qrOuter = CGRect(x: margin + qrPad, y: y + (boxH - qrSize) / 2, width: qrSize, height: qrSize)
        ctx.setFillColor(white)
        ctx.addPath(CGPath(roundedRect: qrOuter, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: qrOuter, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.strokePath()

        drawVectorQRCode(from: qrCGImage, in: ctx, rect: qrOuter.insetBy(dx: 10, dy: 10))

        let wordsX = margin + qrPad + qrSize + 20
        let wordsW = pageW - margin - qrPad - wordsX
        var wy = y + qrPad + 2

        drawText(
            "TO USE THIS KEY",
            in: ctx,
            rect: CGRect(x: wordsX, y: wy, width: wordsW, height: 13),
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 8.5, nil),
            color: emerald
        )
        wy += 15

        let introH = drawWrappedText(
            KeyCardText.howToUse,
            in: ctx,
            x: wordsX,
            y: wy,
            width: wordsW,
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: muted,
            lineHeight: 13
        )
        wy += introH + 10

        let numFont = CTFontCreateWithName("Menlo-Regular" as CFString, 8.5, nil)
        let monoFont = CTFontCreateWithName("Menlo-Regular" as CFString, 9.5, nil)
        for (idx, line) in payloadLines.enumerated() {
            drawText(
                "\(idx + 1)",
                in: ctx,
                rect: CGRect(x: wordsX, y: wy + 0.5, width: 14, height: 14),
                font: numFont,
                color: subtle
            )
            drawText(
                line,
                in: ctx,
                rect: CGRect(x: wordsX + 16, y: wy, width: wordsW - 16, height: 15),
                font: monoFont,
                color: ink
            )
            wy += lineStep
        }

        let keyFormatLabel = payload.uppercased().hasPrefix("DMS3/") ? "DMS3" : "DMS4"
        drawText(
            "Set \(setId) · Key format \(keyFormatLabel)",
            in: ctx,
            rect: CGRect(x: wordsX, y: boxRect.maxY - qrPad - 12, width: wordsW, height: 13),
            font: CTFontCreateWithName("Helvetica" as CFString, 8.5, nil),
            color: subtle
        )

        y += boxH + 12

        // Selectable-text 128-bit update verification code (NEVER a second QR code)
        let fpCode = BatonCardPayload.fingerprintCode(setId: setId, publicKey: publicKey)
        let fpBoxH: CGFloat = 32
        let fpRect = CGRect(x: margin, y: y, width: textW, height: fpBoxH)
        ctx.setFillColor(softBox)
        ctx.addPath(CGPath(roundedRect: fpRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: fpRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.strokePath()

        drawText(
            "UPDATE CHECK CODE",
            in: ctx,
            rect: CGRect(x: margin + 12, y: y + 10, width: 130, height: 14),
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 8.0, nil),
            color: brass
        )
        drawText(
            fpCode,
            in: ctx,
            rect: CGRect(x: margin + 144, y: y + 9, width: textW - 156, height: 15),
            font: CTFontCreateWithName("Menlo-Regular" as CFString, 8.6, nil),
            color: ink,
            alignment: .right
        )

        y += fpBoxH + 22

        // 2x2 Neutral Self-Custody Guidance Grid (zero death/heir/check-in copy)
        let colGap: CGFloat = 24
        let colW = (textW - colGap) / 2
        let col2X = margin + colW + colGap
        let secTitleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 10.5, nil)
        let secBodyFont = CTFontCreateWithName("Helvetica" as CFString, fit.bodySize, nil)

        func drawSection(title: String, body: String, x: CGFloat, topY: CGFloat) -> CGFloat {
            drawText(title, in: ctx, rect: CGRect(x: x, y: topY, width: colW, height: 15), font: secTitleFont, color: ink)
            let bh = drawWrappedText(body, in: ctx, x: x, y: topY + 17, width: colW, font: secBodyFont, color: muted, lineHeight: fit.lineHeight)
            return 17 + bh
        }

        let sections = KeyCardText.personalSections(
            vaultName: cleanVaultName, keyIndex: keyIndex, totalKeys: totalKeys, threshold: threshold, setId: setId
        )

        let h1L = drawSection(
            title: sections[0].title,
            body: sections[0].body,
            x: margin,
            topY: y
        )
        let h1R = drawSection(
            title: sections[1].title,
            body: sections[1].body,
            x: col2X,
            topY: y
        )
        y += max(h1L, h1R) + 16

        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: margin, y: y))
        ctx.addLine(to: CGPoint(x: pageW - margin, y: y))
        ctx.strokePath()
        y += 16

        let h2L = drawSection(
            title: sections[2].title,
            body: sections[2].body,
            x: margin,
            topY: y
        )
        let h2R = drawSection(
            title: sections[3].title,
            body: sections[3].body,
            x: col2X,
            topY: y
        )
        let contentBottom = y + max(h2L, h2R)

        // Calm recovery-only footer colophon (zero pricing or upsell copy per DESIGN.md)
        let colophonH: CGFloat = 68
        let colophonY = max(contentBottom + 18 * fit.gap, pageH - margin - colophonH)
        let fits = colophonY + colophonH <= pageH - 24
        let colophonRect = CGRect(x: margin, y: colophonY, width: textW, height: colophonH)

        ctx.setFillColor(softBox)
        ctx.addPath(CGPath(roundedRect: colophonRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(hairline)
        ctx.setLineWidth(0.9)
        ctx.addPath(CGPath(roundedRect: colophonRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()

        let cPad: CGFloat = 15
        let cX = colophonRect.minX + cPad
        let cW = colophonRect.width - cPad * 2
        var cy = colophonRect.minY + 13

        drawKeyMark(in: ctx, rect: CGRect(x: cX, y: cy, width: 16, height: 16), emerald: emerald, white: white)
        drawText(
            "Baton Lock",
            in: ctx,
            rect: CGRect(x: cX + 22, y: cy + 0.5, width: 92, height: 16),
            font: CTFontCreateWithName("Georgia-Bold" as CFString, 11.5, nil),
            color: emerald
        )
        drawText(
            "·   The free app that locks and opens this vault",
            in: ctx,
            rect: CGRect(x: cX + 94, y: cy + 1.5, width: cW - 94, height: 15),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            color: muted
        )
        cy += 22

        drawText(
            "Get Baton Lock or the offline unlocking page:",
            in: ctx,
            rect: CGRect(x: cX, y: cy, width: cW - 155, height: 15),
            font: CTFontCreateWithName("Helvetica" as CFString, 9.0, nil),
            color: subtle
        )

        let linkRectFlipped = CGRect(x: cX + cW - 152, y: cy - 1, width: 152, height: 16)
        drawText(
            "batonkeys.com/recovery ↗",
            in: ctx,
            rect: linkRectFlipped,
            font: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.6, nil),
            color: emerald,
            alignment: .right
        )
        if let recURL = URL(string: "https://batonkeys.com/recovery") {
            ctx.setURL(recURL as CFURL, for: linkRectFlipped)
        }

        ctx.endPDFPage()
        ctx.closePDF()

        return (pdfData as Data, fits)
    }

    // MARK: - Vector Key Mark

    /// Draws the canonical Baton Keys rounded emerald badge with a crisp white vector key.
    private static func drawKeyMark(in ctx: CGContext, rect: CGRect, emerald: CGColor, white: CGColor) {
        ctx.saveGState()
        let radius = rect.width * 0.24
        ctx.setFillColor(emerald)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()

        // Horizontal key centered inside badge: circular bow on left, shaft to right, two teeth downward.
        let s = rect.width / 24.0
        let cx = rect.minX + 8.5 * s
        let cy = rect.midY
        let bowR = 3.2 * s

        ctx.setStrokeColor(white)
        ctx.setLineWidth(1.9 * s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Key bow (ring)
        ctx.strokeEllipse(in: CGRect(x: cx - bowR, y: cy - bowR, width: bowR * 2, height: bowR * 2))

        // Key shaft + two teeth
        ctx.move(to: CGPoint(x: cx + bowR, y: cy))
        ctx.addLine(to: CGPoint(x: rect.minX + 19.0 * s, y: cy))
        ctx.move(to: CGPoint(x: rect.minX + 15.6 * s, y: cy))
        ctx.addLine(to: CGPoint(x: rect.minX + 15.6 * s, y: cy + 2.7 * s))
        ctx.move(to: CGPoint(x: rect.minX + 18.4 * s, y: cy))
        ctx.addLine(to: CGPoint(x: rect.minX + 18.4 * s, y: cy + 2.2 * s))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - QR & CoreText Helpers

    public static func makeQRCodeImage(payload: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = payload.data(using: .ascii) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("Q", forKey: "inputCorrectionLevel")
        guard let ciImg = filter.outputImage else { return nil }
        let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
        return ciCtx.createCGImage(ciImg, from: ciImg.extent)
    }

    /// Draws each dark QR module as a crisp PDF vector rectangle so the code
    /// stays razor-sharp at any zoom level or print DPI (never upscaled raster).
    private static func drawVectorQRCode(from image: CGImage, in ctx: CGContext, rect: CGRect) {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return }
        var pixels = [UInt8](repeating: 255, count: w * h)
        let gray = CGColorSpaceCreateDeviceGray()
        let drew: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let grayCtx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w,
                      space: gray,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            grayCtx.interpolationQuality = .none
            grayCtx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return }

        let modW = rect.width / CGFloat(w)
        let modH = rect.height / CGFloat(h)
        // Tiny sub-pixel overlap avoids hairline seams between adjacent dark modules.
        let pad: CGFloat = 0.05
        var darkRects: [CGRect] = []
        darkRects.reserveCapacity((w * h) / 2)
        for row in 0..<h {
            let yPos = rect.minY + CGFloat(row) * modH
            for col in 0..<w where pixels[row * w + col] < 128 {
                let xPos = rect.minX + CGFloat(col) * modW
                darkRects.append(CGRect(x: xPos, y: yPos, width: modW + pad, height: modH + pad))
            }
        }
        ctx.saveGState()
        ctx.setFillColor(CGColor(colorSpace: gray, components: [0, 1])!)
        ctx.fill(darkRects)
        ctx.restoreGState()
    }

    private static func drawText(
        _ text: String,
        in ctx: CGContext,
        rect: CGRect,
        font: CTFont,
        color: CGColor,
        alignment: CTTextAlignment = .left
    ) {
        var align = alignment
        let paraStyle: CTParagraphStyle = withUnsafePointer(to: &align) { ptr in
            var setting = CTParagraphStyleSetting(
                spec: .alignment,
                valueSize: MemoryLayout<CTTextAlignment>.size,
                value: ptr
            )
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paraStyle,
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        // Flip locally so CoreText renders right-side-up inside our top-left flipped PDF context.
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: rect.height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    private static func drawAttributedForLine(
        holderName: String,
        in ctx: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        ink: CGColor,
        muted: CGColor
    ) -> (width: CGFloat, height: CGFloat) {
        let regular = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let bold = CTFontCreateWithName("Helvetica-Bold" as CFString, 15, nil)
        let mut = NSMutableAttributedString(string: "For ", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): regular,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): muted,
        ])
        mut.append(NSAttributedString(string: holderName, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): bold,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
        ]))
        let framesetter = CTFramesetterCreateWithAttributedString(mut)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: width, height: 100), nil
        )
        let h = max(20, ceil(suggested.height) + 4)
        ctx.saveGState()
        ctx.translateBy(x: x, y: y + h)
        ctx.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: h), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
        return (width: ceil(suggested.width), height: h)
    }

    private static func drawWrappedText(
        _ text: String,
        in ctx: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        font: CTFont,
        color: CGColor,
        lineHeight: CGFloat
    ) -> CGFloat {
        var minLH = lineHeight
        var maxLH = lineHeight
        let paraStyle: CTParagraphStyle = withUnsafePointer(to: &minLH) { minPtr in
            withUnsafePointer(to: &maxLH) { maxPtr in
                let settings: [CTParagraphStyleSetting] = [
                    CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: minPtr),
                    CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: maxPtr),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paraStyle,
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: width, height: 400), nil
        )
        let h = ceil(suggested.height) + 4
        ctx.saveGState()
        ctx.translateBy(x: x, y: y + h)
        ctx.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: h), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
        return h
    }
}

/// The words printed on every Key PDF. A printed key can’t be corrected later, and a
/// family member may read it years from now, so keep them plain. The browser’s keys
/// (`cardLayout` in batonkey/cards/card-render.js) say the same: change both together.
enum KeyCardText {
    typealias Section = (title: String, body: String)

    static let howToUse = "Go to batonkeys.com/recovery and scan this code. If it won’t scan, type this text instead. Spaces don’t matter."

    static let stillWorks = "This key still works. With enough keys and a copy of the vault, the free Baton Lock app or the offline unlocking page opens it without the internet. For a vault over 500 MB, use the app. Both are also at github.com/batonkeys/baton-lock."

    static let aboutBatonKeys = "Baton Keys helps people pass on files and instructions to the people they trust. It stores the locked vault, but it has no keys and can’t open it."

    static func inheritanceSections(who: String, backupContactName: String?, linkedToBatonKeys: Bool = true) -> [Section] {
        let backup = backupContactName.map {
            " If you hear \(who) has died and no instructions arrive within six weeks, contact \($0)."
        } ?? ""
        let standaloneBackup = backupContactName.map { " \($0) can help." } ?? ""
        return [
            ("What this is",
             "One of several keys to \(who)’s vault: files and instructions that \(who) wants to pass on. This key can’t open the vault alone. It takes enough of the keys together, and a copy of the vault."),
            ("Keep it safe",
             "Keep it somewhere private where you’ll still find it in many years, such as a safe or a password manager. Don’t show it to anyone, send it by email or keep it with another key. Tell \(who) once you’ve saved it. If you have an earlier key from \(who), keep it until \(who) says you can destroy it."),
            ("If it’s ever needed", linkedToBatonKeys
                ? "Baton Keys asks \(who) to check in regularly. If the check-ins stop, you’ll get an email that explains what to do. Until then, just keep this key safe. We’ll never ask you to send it to us.\(backup)"
                : "This vault isn’t stored with Baton Keys, so you won’t get an email. Ask \(who) now where the locked vault is kept, and who has the other keys. If something happens to \(who), open it together.\(standaloneBackup)"),
            ("If batonkeys.com is gone", stillWorks),
        ]
    }

    static func personalSections(
        vaultName: String, keyIndex: Int, totalKeys: Int, threshold: Int, setId: String
    ) -> [Section] {
        let needsAll = threshold == totalKeys
        let rule = needsAll ? "all \(totalKeys) keys" : "any \(threshold) of the \(totalKeys) keys"
        return [
            ("What this is",
             "Key \(keyIndex) of \(totalKeys) for \(vaultName). This key can’t open the vault alone. It takes \(rule) from Set \(setId), and a copy of the locked vault file."),
            ("Keep it safe",
             "Keep each key in a different place, such as a safe at home, a bank box, or with someone you trust. "
                + (needsAll ? "Every key is needed, so don’t lose any of them." : "Then nobody who finds one key can open the vault.")
                + " Don’t send keys by email."),
            ("How to open the vault",
             "Go to batonkeys.com/recovery or use the free Baton Lock app. Add \(rule), then choose the locked vault file. Its name ends in .zip.age. The update check code above is only for changing what’s in the vault."),
            ("If batonkeys.com is gone", stillWorks),
        ]
    }
}
