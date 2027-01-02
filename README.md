# Baton Lock

Baton Lock is a free Mac app that locks your files in a vault and makes the keys that open it. When enough keys come together, it opens the vault again. It never connects to the internet.

**[Download Baton Lock for Mac](https://github.com/batonkeys/baton-lock/releases/latest)** (macOS 14 or later, Apple silicon and Intel)

There are two kinds of vault:

- **Personal Vault:** just for you. You choose how many keys there are and how many it takes to open the vault, such as 2 of 3. You don’t need an account.
- **Inheritance Vault:** for the people you leave behind. You set it up with [Baton Keys](https://batonkeys.com). Your trustees hold the keys, and Baton Keys contacts them if you stop checking in.

What you can count on:

- **No single key opens a vault.** Each key is a PDF with a QR code that you can print.
- **Everything happens on your Mac.** Your files are locked there and the keys are made there. macOS itself blocks Baton Lock from going online.
- **You can change what’s in a vault later.** The keys stay the same.
- **It works without us.** With enough keys and a copy of the vault, Baton Lock opens it, even if batonkeys.com is gone. So does the offline unlocking page, an HTML file that opens in a normal browser, for vaults up to 500 MB. It’s included with every [release](https://github.com/batonkeys/baton-lock/releases/latest) as `batonkeys-offline-recovery.html`.

Do you have a key from someone? Start at [batonkeys.com/recovery](https://batonkeys.com/recovery).

Baton Lock for iPhone and iPad isn’t released yet. Its source code is here too.

---

## Technical details

### What’s in this repository

- **Mac app** (`Sources/BatonLockApp`): makes, updates and opens vaults.
- **iPhone and iPad app** (`iOS/BatonLock.xcodeproj`): scans keys and opens vaults, and makes new ones. Both apps share `BatonCardCore` and `BatonZipCore`.
- **Offline unlocking page** (`recovery-html/`): the full source and a build script without dependencies. It [reproduces the exact file](./recovery-html/README.md) served at batonkeys.com/recovery, with the same SHA-256.

### How it works

- **Making a vault:** Baton Lock packs your files into a standard `.zip` and generates a 256-bit post-quantum key in memory. It encrypts the `.zip` with [`age` v1.3](https://age-encryption.org/v1) (`mlkem768x25519`) into a `.zip.age` file, which also hides file names and sizes. It splits the key into shares, tests every smallest group that should open the vault and every largest group that shouldn’t, and makes the Key PDFs.
- **Inheritance Vaults:** batonkeys.com passes the setup to the app with a `batonlock://setup?data=…` link or a `.batonsetup` file. Neither contains a secret. The app gives you the Key PDFs one by one after the upload, and overwrites and deletes each one when you’ve sent it.
- **Updating a vault:** the app encrypts the new contents to the vault’s saved public key (`age1pq1…`, or `age1…` for earlier vaults), so the existing keys still open it. For a Personal Vault, the app checks that public key against the code printed on your keys, or against the keys themselves. For an Inheritance Vault it gets the public key from batonkeys.com and can’t tell by itself if it was swapped. If you saved a copy of the public key when you made the vault, compare it with the one the app shows.
- **Opening a vault:** add the vault and the Key PDFs or photos of them, or type the text on the keys (`DMS4/…` or `DMS3/…`). The app combines the keys in memory, checks the vault and unpacks the files. It can also show the decryption key, for use with the standard `age` command-line tool (1.3 or later for post-quantum vaults).
- **Compatibility:** vaults follow the official `age` format, and keys follow the same `DMS4` / `DMS3` format as batonkeys.com. Tests in `Tests/BatonCardCoreTests/` check both against the JavaScript version and the `age` tool.

### Check a download

You can check every release yourself:

```bash
# 1. Verify SHA-256 against the published .sha256 file on GitHub Releases
shasum -a 256 -c Baton-Lock-*.dmg.sha256

# 2. Verify Apple Developer ID signature, notarization, and Gatekeeper status
codesign -dv --verbose=4 "/Applications/Baton Lock.app"
spctl -a -vv "/Applications/Baton Lock.app"

# 3. Verify that the App Sandbox is on and there is no network entitlement
codesign -d --entitlements - --xml "/Applications/Baton Lock.app"

# 4. Verify GitHub Actions SLSA build provenance on the .dmg and the offline unlocking page
gh attestation verify Baton-Lock-*.dmg --repo batonkeys/baton-lock
gh attestation verify batonkeys-offline-recovery.html --repo batonkeys/baton-lock
```

Every push to `main` and every release tag (`v*`) installs the official `age` v1.3+ CLI in GitHub Actions, runs all Swift unit, cross-language `DMS4`/`DMS3`, and mandatory bidirectional `age` CLI interoperability tests (`BATON_REQUIRE_AGE_CLI=1`), builds and tests `batonkeys-offline-recovery.html`, builds a Universal (`arm64` + `x86_64`) binary, and signs Sigstore-backed **SLSA Build Provenance attestations** via `actions/attest-build-provenance`. On release tags (`v*`), GitHub Actions builds, Developer ID signs, Apple-notarizes, staples, Gatekeeper-verifies, and directly attests the customer `.dmg` installer and `batonkeys-offline-recovery.html`.

### How it protects your files

1. **No network access, enforced by macOS** — Baton Lock runs inside the macOS **App Sandbox** with only `com.apple.security.files.user-selected.read-write`. Neither `com.apple.security.network.client` nor `com.apple.security.network.server` is present, so macOS itself blocks any network call. Verify any built binary with:
   ```bash
   codesign -d --entitlements - --xml "Baton Lock.app"
   ```
2. **No third-party code** — Written in Swift using only Apple system frameworks (`CryptoKit`, `Security`, `PDFKit`, `Vision`, `zlib`, `SwiftUI`).
3. **Authenticated streaming decryption & zip safety** — When unlocking, Baton Lock verifies the `age` v1 HMAC-SHA256 header MAC in constant time, authenticates every 64 KiB ChaCha20-Poly1305 STREAM chunk (rejecting truncation, reordering, or tampering), enforces declared uncompressed-size limits (zip-bomb guard), and rejects zip-slip path traversal (`../`, absolute paths) before writing any output.
4. **Secrets don’t stay behind** — Raw private key seeds and Shamir shares are held in memory and zeroed after use. Temporary decrypted `.zip` files are overwritten and deleted when an operation finishes, fails, or is cancelled.
5. **No server needed to open a vault** — Baton Lock and the offline unlocking page run without the internet. With enough keys and a copy of the vault, trustees can open it without relying on `keys.batonkeys.com`.

### Vault and key format

- **Container format:** Standard [`age` v1 / v1.3](https://age-encryption.org/v1) (`age-encryption.org/v1`) wrapping a standard plain `.zip` (DEFLATE / Stored with CRC-32 verification).
- **Post-quantum hybrid recipient stanza (default for new vaults):** `mlkem768x25519` (`age1pq1…` Bech32 public key, `AGE-SECRET-KEY-PQ-1…` Bech32 32-byte seed), X-Wing hybrid KEM combining NIST FIPS 203 `ML-KEM-768` + `X25519` via `SHA3-256` (`SHAKE256` seed expansion), and RFC 9180 HPKE Base Mode (`HKDF-SHA-256` + `ChaCha20-Poly1305`) wrapping the 16-byte file key. Security holds as long as *either* `ML-KEM-768` or `X25519` remains unbroken.
- **Legacy recipient stanza (backward-compatible recovery):** `X25519` (`age1…` / `AGE-SECRET-KEY-1…`) remains fully supported for unlocking and updating earlier `DMS3` vaults.
- **Header authentication:** `HMAC-SHA-256` with `HKDF-SHA-256` (`info = "header"`) verified in constant time.
- **Payload encryption:** `age` STREAM (`HKDF-SHA-256` with 16-byte random nonce and `info = "payload"`, `ChaCha20-Poly1305` over 64 KiB chunks with 11-byte big-endian chunk counter and final-chunk flag — 256-bit symmetric key, quantum-resistant against Grover’s algorithm).
- **Key splitting (`DMS4`, with `DMS3` backward compatibility):** Weighted Shamir secret sharing over `GF(256)` (`x^8 + x^4 + x^3 + x + 1`, `0x11b`) splitting the raw 32-byte secret seed (information-theoretically secure against any computer, including quantum computers) across Inner Circle (`T − 2` shares) and Outer Circle (`1` share) trustees, encoded in Crockford Base32 (`DMS4/<SETID>/<T>/<V>/<SHARE>.<SHARE>…/<CHECK>`, where `V` is a 10-char verifier derived from the `age1pq1…` public key and `CHECK` is a 6-char SHA-256 checksum).

### Build it yourself

Requires macOS 14+ and Xcode / Swift 6+.

```bash
git clone https://github.com/batonkeys/baton-lock.git
cd baton-lock
./Scripts/build-app.sh
```

This runs all unit tests (`swift test`), compiles a release build, assembles `build/Baton Lock.app`, signs it with the sandbox entitlements (no network access), and verifies the entitlements automatically.

To sign with a Developer ID certificate for notarization:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build-app.sh
```

#### The iPhone and iPad app

Open `iOS/BatonLock.xcodeproj` in Xcode (iOS 17+, Swift 6+) or build for the simulator from the command line:

```bash
xcodebuild -project iOS/BatonLock.xcodeproj -scheme BatonLock -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## License

Two licenses apply:

- **Baton Lock apps and everything outside `recovery-html/`:** [PolyForm Shield 1.0.0](./LICENSE). You can read, build, use, change and share the code for any purpose except providing a product that competes with Baton Lock or Baton Keys. This is a source-available license, not an open-source one.
- **Offline unlocking page (`recovery-html/`):** [MIT](./recovery-html/LICENSE), so the way to open a vault never depends on us.

See [NOTICE](./NOTICE) for the copyright and third-party notices.
