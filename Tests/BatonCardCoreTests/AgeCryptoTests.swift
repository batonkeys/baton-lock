import BatonCardCore
import Foundation
import Testing

@Suite("AgeCrypto v1.3 PQ (mlkem768x25519) & Legacy X25519 Interoperability")
struct AgeCryptoTests {
    @Test("Round-trips PQ and legacy X25519 in-memory and streaming files across chunk boundaries")
    func roundTripBoundaries() throws {
        let pqKp = try AgeCrypto.generateKeypair()
        #expect(pqKp.kind == .pq)
        #expect(pqKp.publicKey.hasPrefix("age1pq1"))
        #expect(pqKp.publicKey.count == 1959)
        #expect(pqKp.secretKey.hasPrefix("AGE-SECRET-KEY-PQ-1"))
        #expect(AgeCrypto.isValidPQPublicKey(pqKp.publicKey))
        #expect(AgeCrypto.isValidPublicKey(pqKp.publicKey))
        #expect(!AgeCrypto.isValidX25519PublicKey(pqKp.publicKey))
        #expect(AgeCrypto.isValidSecretKey(pqKp.secretKey))
        #expect(try AgeCrypto.publicKey(fromSecretBytes: pqKp.secretBytes) == pqKp.publicKey)

        let legacyKp = try AgeCrypto.generateX25519Keypair()
        #expect(legacyKp.kind == .x25519)
        #expect(legacyKp.publicKey.hasPrefix("age1"))
        #expect(legacyKp.publicKey.count == 62)
        #expect(legacyKp.secretKey.hasPrefix("AGE-SECRET-KEY-1"))
        #expect(AgeCrypto.isValidX25519PublicKey(legacyKp.publicKey))
        #expect(AgeCrypto.isValidPublicKey(legacyKp.publicKey))
        #expect(!AgeCrypto.isValidPQPublicKey(legacyKp.publicKey))
        #expect(try AgeCrypto.publicKey(fromSecretBytes: legacyKp.secretBytes, kind: .x25519) == legacyKp.publicKey)

        let sizes = [0, 1, 17, AgeCrypto.chunkSize, AgeCrypto.chunkSize + 1, AgeCrypto.chunkSize * 2 + 4321]
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("age-swift-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        for kp in [pqKp, legacyKp] {
            for size in sizes {
                var bytes = [UInt8](repeating: 0, count: size)
                for i in 0..<size { bytes[i] = UInt8((i * 31 + 7) & 0xff) }
                let plain = Data(bytes)

                let encMem = try AgeCrypto.encrypt(plain, recipientPublicKey: kp.publicKey)
                let decMem = try AgeCrypto.decrypt(encMem, secretBytes: kp.secretBytes)
                #expect(decMem == plain)

                let inURL = tmp.appendingPathComponent("in-\(kp.kind.rawValue)-\(size).bin")
                let ageURL = tmp.appendingPathComponent("out-\(kp.kind.rawValue)-\(size).age")
                let decURL = tmp.appendingPathComponent("dec-\(kp.kind.rawValue)-\(size).bin")
                try plain.write(to: inURL)
                try AgeCrypto.encryptFile(inputURL: inURL, outputURL: ageURL, recipientPublicKey: kp.publicKey)
                #expect(try AgeCrypto.inspectEncryptedHeader(at: ageURL))
                try AgeCrypto.decryptFile(inputURL: ageURL, outputURL: decURL, secretBytes: kp.secretBytes)
                #expect(try Data(contentsOf: decURL) == plain)
            }
        }
    }

    private static func findExecutable(_ name: String) -> URL? {
        let candidates = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let which = Process()
        let pipe = Pipe()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = [name]
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        try? which.run()
        which.waitUntilExit()
        if which.terminationStatus == 0,
           let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !out.isEmpty,
           FileManager.default.isExecutableFile(atPath: out) {
            return URL(fileURLWithPath: out)
        }
        return nil
    }

    @Test("Byte-for-byte interop with official age v1.3 CLI (PQ and legacy X25519)")
    func cliInterop() throws {
        let requireCLI = ProcessInfo.processInfo.environment["BATON_REQUIRE_AGE_CLI"] == "1"
        guard let ageBin = Self.findExecutable("age") else {
            if requireCLI {
                Issue.record("BATON_REQUIRE_AGE_CLI=1 is set, but `age` executable was not found")
            }
            return
        }
        guard let keygenBin = Self.findExecutable("age-keygen") else {
            if requireCLI {
                Issue.record("BATON_REQUIRE_AGE_CLI=1 is set, but `age-keygen` executable was not found")
            }
            return
        }

        // Log the exact external age CLI version in test output for auditability
        let verPipe = Pipe()
        let verProc = Process()
        verProc.executableURL = ageBin
        verProc.arguments = ["--version"]
        verProc.standardOutput = verPipe
        verProc.standardError = FileHandle.nullDevice
        try verProc.run()
        verProc.waitUntilExit()
        let ageVersion = String(data: verPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        print("[AgeCryptoTests] External age CLI: \(ageBin.path) (version: \(ageVersion))")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("age-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Verify age-keygen -pq public key derivation matches Swift byte-for-byte
        var supportsPQ = false
        let pipe = Pipe()
        let kg = Process()
        kg.executableURL = keygenBin
        kg.arguments = ["-pq"]
        kg.standardOutput = pipe
        kg.standardError = FileHandle.nullDevice
        try kg.run()
        kg.waitUntilExit()
        if kg.terminationStatus == 0,
           let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) {
            let lines = out.split(separator: "\n").map(String.init)
            if let pubLine = lines.first(where: { $0.contains("public key: age1pq1") }),
               let secLine = lines.first(where: { $0.hasPrefix("AGE-SECRET-KEY-PQ-1") }) {
                supportsPQ = true
                let pubCli = pubLine.components(separatedBy: "public key: ").last!.trimmingCharacters(in: .whitespaces)
                let seed = try AgeCrypto.decodePQSecretKey(secLine.trimmingCharacters(in: .whitespaces))
                let pubSwift = try AgeCrypto.publicKey(fromSecretBytes: seed, kind: .pq)
                #expect(pubSwift == pubCli)
                print("[AgeCryptoTests] Verified age-keygen -pq public key derivation matches Swift byte-for-byte")
            }
        }
        if requireCLI {
            #expect(supportsPQ, "BATON_REQUIRE_AGE_CLI=1 requires age v1.3+ with `age-keygen -pq` support (found \(ageVersion))")
        }

        let plain = Data((0..<(AgeCrypto.chunkSize + 512)).map { UInt8($0 & 0xff) })
        let inURL = tmp.appendingPathComponent("plain.bin")
        try plain.write(to: inURL)

        var keypairs: [AgeKeypair] = [try AgeCrypto.generateX25519Keypair()]
        if supportsPQ {
            keypairs.insert(try AgeCrypto.generateKeypair(), at: 0)
        }
        for kp in keypairs {
            let idURL = tmp.appendingPathComponent("id-\(kp.kind.rawValue).txt")
            try Data("\(kp.secretKey)\n".utf8).write(to: idURL)

            let swiftEncURL = tmp.appendingPathComponent("swift-\(kp.kind.rawValue).age")
            let cliDecURL = tmp.appendingPathComponent("cli-dec-\(kp.kind.rawValue).bin")
            let cliEncURL = tmp.appendingPathComponent("cli-\(kp.kind.rawValue).age")
            let swiftDecURL = tmp.appendingPathComponent("swift-dec-\(kp.kind.rawValue).bin")

            // Swift encrypt -> age CLI decrypt
            try AgeCrypto.encryptFile(inputURL: inURL, outputURL: swiftEncURL, recipientPublicKey: kp.publicKey)
            let p1 = Process()
            p1.executableURL = ageBin
            p1.arguments = ["-d", "-i", idURL.path, "-o", cliDecURL.path, swiftEncURL.path]
            try p1.run()
            p1.waitUntilExit()
            #expect(p1.terminationStatus == 0)
            #expect(try Data(contentsOf: cliDecURL) == plain)

            // age CLI encrypt -> Swift decrypt
            let p2 = Process()
            p2.executableURL = ageBin
            p2.arguments = ["-r", kp.publicKey, "-o", cliEncURL.path, inURL.path]
            try p2.run()
            p2.waitUntilExit()
            #expect(p2.terminationStatus == 0)
            try AgeCrypto.decryptFile(inputURL: cliEncURL, outputURL: swiftDecURL, secretBytes: kp.secretBytes)
            #expect(try Data(contentsOf: swiftDecURL) == plain)
            print("[AgeCryptoTests] Verified bidirectional interop (\(kp.kind.rawValue)): Swift -> age -d and age -r -> Swift (\(plain.count) bytes)")
        }
    }

    @Test("Swift combines real DMS4 cards and decrypts real mlkem768x25519 ciphertext generated by Baton Keys JS")
    func crossLanguageDMS4Parity() throws {
        let jsSetId = "PQ7K3M9X"
        let jsVerifier = "WYWQ1ZNR64"
        let jsPublicKey = "age1pq1ry54lwa8t8lzetn63wtts7yl55psstkgfkqwxxq0kx7c864df3jmax92erct5jt9826l036k7rdtkjmqpuw5v8gtkkffea4zssp6majn02atpwhf6dwwyydqa9xtf6x5thklx0yw7y4vww3r8m63nz03h8y2pqe62dmywva3k393guahsugxe9ev7ehnr6mv72rtws8y32k3rg0l67heva9s3hcfs72pz9umgvqudqj9geaw45syn8y5eeg9pw9tat9d60xxxsej4pd3dw8lwk3c8943xx9q6pr3a2gpqpzzr37j6zfahygfn3se4j72xr7ug77gmw2pu4kxe0yy2unjncz9npk2tzrnq64lkztku9zfw29xwc9vl3r52kdwlcu4krxqpnz4kg80xuffysf2pfzypluk22wu8tr0v5rzyxf5rdj4hheu5wyvzv79tsjsnav2c36tqpjvvlyzhght99g5rv796laypjuj4tp0cjjjetqn8y2ajjapvmxmnzw35s323ym6qv3xgfz6gerc59ztpyhlcz0ax570742f7z44t3tukcmhr3ptxcpxtdgz44gmdxujz693nynt796hkswf7mkvn9m842k5s6wj2f2ug4xtt72tc9sv3nec299jdkwqsjp2xy43tufm5gageqv9pf5me62ff2h3k0878xylsvus9ptuzrsnn2aqx9hfw5mszxcsvkjd5ca8gulvjzqe4vz6u94myee3k3r3wht4n2q5kmna9zfg2ag7xgr288kqnt3z4fh4tvxmvmxysz2ryzp8sg69vgqkka4j95n9qxtq7f99dny6gkw4tskzexfppqy8xlzmq43nkxrjtsmljstjz2d9jjf2kesw3guv7jma3wgasq5mm284vu2drrm0xu09zqmxk9vunhdmjr4j0re3gxgufdcpwxd3404n3fdwsfcr7rzkeqg887jq3ezmsawcq9su809n89jh4kg2s4h2twz6z5v8qdvmuxqlq9a50r6kgaq9zfrpkydetarn56j23kcupalzqzjghsrss9s74r9yd5ryfzl4dv2dmg98mz70qmnulgmz9hr524c47c4qxqxf49uf40nkn4vns9pf25efkspzc82n9thzpr8wcygxv5c7w9pay44pzlktjh4cj6yayv4xfy28dnakxap6c0zrvklsksnr04ew4xypjd42d74w0n8q0srsg9v3yevnq6t440yegj4lu95nnx2cuctjwvh5v5v2q83gsvrx2ggwen9g8vn85mrdxc029d3qd56p67gsuvhqyjuqy2ezg2atuwn4gyvzwnjkgjkenjfxvzp6qgew5pfrk7l3demstxsc42enlz6ckdartcdnpcdrxxwfuz9fv43v72q5ljzx9hn9jcymzyvspktky9cre4jxp3x6s3rh6yxz2eg0uzvxntftsr5l9vy325f8nffqzx5smdjfyrr3vnfu8z5gpkauphz97ray9tqncjh95f5n4tyq3mfr9yayyxnytfca7cjf85avsrjhak2uk4gtwzgy6dlv95nugrasyrkt2xu9fw6evpzrry3dp6qzgg6jvl6kw9kv6sgltaa80u4puq3qq02zf0dxfvmw0zart8srmga3kq4dhzq5wphx7u3pznch0rfx98vtz63avfjzs5rqjat63lmtnk4ghqey0wa3jcp0qc96mpnfqf6338fzxv0snqnd5vzefgwgf3x9w4cjsjgk4eq4jpdgvwlp9wyngkd3zpz97uzz9x5ttvd5q9xa22hey4yrgpcdf66h8d33ytg5s2jdkcydgcfnwk2q58eykf45gka70y9ar5mdw8kf4vd82zlp44mrv9gqkrff5rv6anz4wrkt6l08g99ztkt3ykccqtsyjjazsm6s87lp7lclqsc6d0va6uvcv3jfe2flfhee9vdl2egn"
        let jsSecretKey = "AGE-SECRET-KEY-PQ-1DSVD3PM6SW3WLQU9T5UC2A48F6D7N8K790A74YS2Z7JDL5XARVKSNNN0M4"
        let jsCards = [
            "DMS4/PQ7K3M9X/4/WYWQ1ZNR64/EYBCYHXKJG0KKH9FEV1N9ZTE0ZMTBSMPWDDSVET518PJJ1G443Z26.KWNS0CJDS16A6R72S3H1MH6Q2M2C437TTYQYG3HVWT0N04TX24XNM/GZDBKD",
            "DMS4/PQ7K3M9X/4/WYWQ1ZNR64/HZ6F1ASAQN066S8B6DDEZM2ZXA7Q8KEG38REVCMC43DHVAJ6CD5GT.R77TW9ED4N2YPXJ2F7DQ7S3TYRBTQXE4VH5CX5R6WWNKESVJ66SAG/HABN8A",
            "DMS4/PQ7K3M9X/4/WYWQ1ZNR64/TFN3V8M5R1N93HSH2KGM918FVCY0BNC8N15HEY3AMB1TEPDNHC89G/7EWQCA",
            "DMS4/PQ7K3M9X/4/WYWQ1ZNR64/BXNDPZ6CAQ0RNZCSTFR36SHW3SSBGKJKPXSQJC78SDFRK6BMDC6N2/TF7MPE",
        ]
        let jsCiphertext = Data(base64Encoded: "YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IG1sa2VtNzY4eDI1NTE5IFM3TWxDbk4wOGp0NmR5a1JSSExlcnBaOVdiK3lUVzhQWnRBWHB4T2VKdHdnREZZZURLMHdIS2ppeVNiblpnNmpzQ1Q5QS9mdjAzdENaWXQ5Q3ZZcFBHcmRjdThQNjZBSHNRNkVEN3lIQlFKcW5uT3A2SWhKMG84ekdiL0ptTTJYVHRwcWZ0ZVVZa005aVo0QzdBY0ZEa2hGZ0EyQUN6TnNOQm1Pb2Ria3M0UUpjcDRJSURuczVKWEYyRkJobXl4UDFtYTRDdHoySVAyY3pJOEtCeGg5QTlZOFdYcjBHT1lQUGtXMTZZZmN2T2QxaStkWU1SZXlnbWc5dG1MZXZRbDQ3emJmOVZUNW1GK2xVUEtoRzV0MzdkV1VEN0RwY2c3eCszZ01jMVZId3VsV29zTTRUa3NRVEN5RTFVcmE4S2ZlNkZIUVNNczJzNDloUlB1WEpPM0RMTTRwSm1xV0lRc2pDL2V5djdVak0zM0toMlBJVXV6ZGVoVURtZUl5STg2WVUwaWlOVk5VdExicUlMWWxqeTAxTUkwdGFEdGlDQ1FXTWdmekRFVmRrQkgvQkJseVpEcWY0Y2F5ak16dzg4NkpNRm1qaEYvUzcvMm54TlpDaFFlR1ZFYVFIVnVPZk04UDAzbHNCQ3daemlYdGtRRlI5Nks4VG9JR1ozZ2c4elg3TVd6S1NEVkUvK1VTS2pGU2dlSWZYd0lqbzRhQlczRXFXY25oQU1qMmk3TFRxRWxnQkQ2TGRKT2JQSlFmSlVBejZUWUhvSFZ3SitUWW96dzBHQTl5ald0VjJ4cE1udm5oODExdTRrRHBOOG5YTzBBUXJNeTk5RUpQMG1ISEJVZmUvblgvMWx4YkdJY3lQZ2cwWTRnY2hWV0I0V0N4R1JFSmU1UzBTWGcwZkVialNxazVRSGYyUVFFZHpqNjlFdERXQ1FSYlV6eURpUFAyRVp4VFJvSGNUemU1emc5NXBYbW92UG1xdUprcDJOektHK0E2eVljNWxkMTRhV2ZWbWg3NExWVnlNb3J5Wno5WjFUeS9JM1h5d2VzQ1NLbnpWMzR2MnNPcForZkkwZWRWNlNoZUswOCtOQzZNdkgwdkJjZlNQdThSZkFob3FQQkpKV1dsUFMxNUNHVG5WNjJNYzhEbE8rZ1NOWUt3NFIrUk1tK25lclZqNDhZTk9ZVGIvZkkxcFdPYlhzNExCTnVzcHhIc1dZQ3VrSzNDcXNOTFBkUUJ1U21mN0VuNlJwYmtNOTBWNkUxVm1XOXliS0JsRndHSG0wTXArRXo4UDZvK2xuMTVOcjF1UkxlcnJCWFNvQ1ZZUklzZXh1L3NHcjRTaGRhcXI4SGcrZzJUcTU3eUVYWVVoQmtSMWtNWVhBVFRLN3ZZT3ZSZkx5MU4rMUhucDQxbk55ODJQTVdWYUJXcXdBL29hSmNoQitJRE8renpkUzlFZkswSmc4Tk9md2wxNW9hRElYWCtlUjhvNk1PMHZjM3VCMFNiN1lVS0RZbVY3ak1jaVBzUmttL2YzUHdNY2VPM2tjYlI2bytaV1B4SXFvWXlSOWZFaXdsYXJ5cmlBRGJpOU12KzB3TllSNUxCUlJoeGN2YUVCSE5lcUJ3ZXNKYVpQY1hjdjFObWRab3FwSGtMTUswVHlLMW5wMzQvOTJOQkdMK3ZVblJtYlBnRlUwTkFVV0pHdlVYVThqOTVJZVVMTVFseTBiT1dEbkd2WkNTUUd3RTdvRElmRDk0QzF4V0hKczlKYVpWVnhiTTFXQ3RlczMvNHhqK0Z2MXZJRWlLak5rcmlRYUt6T1p6QTdnd29SZUZrOEVYUXJlVWw0T3hJRTRRYkZoZGRxL3pBUGJyejlBVytpa05TWTNWUVAzdG1UZ3FHem8rMnRMNmhjMmRXT292RXN6Qi9mMDhNQWpxbXhZRnkwak9lRjRWZDU0WG1vajRqa1o0bEtHV0NEK0VFOXBUMmM4Q1JHQmdRMTcvS3IrYXZaQQp6Rk9zQ2gxWDUvazYrOUIxejkzZDNqRmZpZ0ZUN3FqOWd4aEpJT2NicmhjCi0tLSBhYW1KOS9vZk9ERjJVWFVjeGtJUnpHMlNaelFuUVZCUnk1TFIyeWpLdWs4CqKnFu9fOE/J/e4Ei2MSPmIJYmj0+hc080qlvYlYelKp2zOg7JRFT6zgcuwUkmI1wfNyf3RsYa4BQ4RbpJOP0kUDXZKFdhGLPUJVdJ78c26ltvZySj/UL9gH6vUrRTxMvp3n3Io=")!

        #expect(AgeCrypto.isValidPQPublicKey(jsPublicKey))
        #expect(BatonCardPayload.cardVerifier(setId: jsSetId, publicKey: jsPublicKey) == jsVerifier)

        let combined = try BatonCardPayload.combineCards([jsCards[0], jsCards[1]])
        #expect(combined.version == "DMS4")
        #expect(combined.publicKey == jsPublicKey)
        #expect(combined.secretKey == jsSecretKey)

        let combinedMixed = try BatonCardPayload.combineCards([jsCards[0], jsCards[2], jsCards[3]])
        #expect(combinedMixed.secretKey == jsSecretKey)

        let decrypted = try AgeCrypto.decrypt(jsCiphertext, secretBytes: combined.secretBytes!)
        #expect(String(data: decrypted, encoding: .utf8) == "Post-quantum Baton Keys DMS4 + mlkem768x25519 cross-language vector!")
    }

    @Test("Rejects wrong key, tampered ciphertext, and invalid ML-KEM-768 modulus")
    func rejectsTampering() throws {
        for (kp1, kp2) in [
            (try AgeCrypto.generateKeypair(), try AgeCrypto.generateKeypair()),
            (try AgeCrypto.generateX25519Keypair(), try AgeCrypto.generateX25519Keypair()),
        ] {
            let enc = try AgeCrypto.encrypt(Data("vault".utf8), recipientPublicKey: kp1.publicKey)
            #expect(throws: AgeError.noMatchingIdentity) {
                _ = try AgeCrypto.decrypt(enc, secretBytes: kp2.secretBytes)
            }
            var bad = enc
            bad[bad.count - 1] ^= 0x01
            #expect(throws: AgeError.authenticationFailed) {
                _ = try AgeCrypto.decrypt(bad, secretBytes: kp1.secretBytes)
            }
        }

        // FIPS 203 §7.2 encapsulation key modulus check: coefficient >= 3329 rejected.
        let kp = try AgeCrypto.generateKeypair()
        var rawPk = try AgeCrypto.decodePQPublicKey(kp.publicKey)
        rawPk[0] = 0x01
        rawPk[1] = (rawPk[1] & 0xf0) | 0x0d // d0 = 3329
        let badRecipient = try AgeCrypto.encodePQPublicKey(rawPk)
        #expect(!AgeCrypto.isValidPQPublicKey(badRecipient))
        #expect(!AgeCrypto.isValidPublicKey(badRecipient))
        #expect(throws: Error.self) {
            _ = try AgeCrypto.encrypt(Data([1, 2, 3]), recipientPublicKey: badRecipient)
        }
    }

    @Test("BatonSetupManifest rejects invalid Crockford setId and duplicate holder IDs")
    func manifestValidation() throws {
        let badSetId = """
        {"version":2,"mode":"create","setId":"BAD!ID12","createdDate":"2026-12-27","ownerName":"Test","holders":[{"id":1,"name":"A","circle":"family"},{"id":2,"name":"B","circle":"family"}]}
        """
        let dupHolder = """
        {"version":2,"mode":"create","setId":"7K3QZ9MX","createdDate":"2026-12-27","ownerName":"Test","holders":[{"id":1,"name":"A","circle":"family"},{"id":1,"name":"B","circle":"family"}]}
        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("baton-man-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let u1 = tmp.appendingPathComponent("bad.batonsetup")
        let u2 = tmp.appendingPathComponent("dup.batonsetup")
        try Data(badSetId.utf8).write(to: u1)
        try Data(dupHolder.utf8).write(to: u2)
        #expect(throws: Error.self) { _ = try BatonSetupManifest.load(from: u1) }
        #expect(throws: Error.self) { _ = try BatonSetupManifest.load(from: u2) }
    }

    @Test("KeyCardScanner recovers DMS3 payload via PDF text fallback")
    func scanDMS3PDFTextFallback() throws {
        let kp = try AgeCrypto.generateKeypair()
        let holders = [
            KeyHolder(id: 1, name: "Ana", circle: .family),
            KeyHolder(id: 2, name: "Ben", circle: .family),
        ]
        let keySet = try BatonKeyGenerator.generateKeySet(
            secretBytes: kp.secretBytes,
            publicKey: kp.publicKey,
            setId: "7K3QZ9MX",
            createdDate: "2026-12-27",
            holders: holders
        )
        let pdfData = try KeyCardPDF.render(
            holderName: "Ana",
            setId: "7K3QZ9MX",
            createdDate: "2026-12-27",
            ownerName: "Matt",
            backupContactName: nil,
            payload: keySet.keys[0].payload
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dms3-\(UUID().uuidString).pdf")
        try pdfData.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let found = try KeyCardScanner.scanPDF(at: tmp)
        #expect(found == [keySet.keys[0].payload])

        // Verify text-only extraction directly with full surrounding instructions (no QR code).
        let grouped = stride(from: 0, to: keySet.keys[0].payload.count, by: 4).map { idx -> String in
            let s = keySet.keys[0].payload
            let start = s.index(s.startIndex, offsetBy: idx)
            let end = s.index(start, offsetBy: min(4, s.count - idx))
            return String(s[start..<end])
        }.joined(separator: " ")
        let pageText = """
        A RECOVERY KEY — For Ana
        If the code won't scan, type this instead. Spaces don't matter.
        \(grouped)
        What this is: One of several keys to Matt's private archive.
        Keep it safe. Made with Baton Keys · batonkeys.com
        """
        let extracted = KeyCardScanner.extractDMS3Candidates(from: pageText)
        #expect(extracted.count == 1)
        let decoded = try BatonCardPayload.decodeCard(extracted[0])
        #expect(decoded.setId == "7K3QZ9MX")
    }
}
