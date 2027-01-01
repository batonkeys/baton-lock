# Baton Lock

**Baton Lock** is a free, source-available, zero-network **macOS** and **iOS** companion app for creating, updating, and unlocking post-quantum hybrid **[`age` v1.3](https://age-encryption.org/v1)** (`mlkem768x25519` — NIST FIPS 203 `ML-KEM-768` + `X25519` / X-Wing + `ChaCha20-Poly1305`) `.zip.age` vaults and `DMS4` weighted Shamir recovery keys for [Baton Keys](https://batonkeys.com) (with full backward-compatible recovery for earlier `DMS3` / `X25519` vaults).

- **macOS (`Sources/BatonLockApp` — Baton Lock)**: Full offline vault studio—generate a fresh 256-bit post-quantum seed (`AGE-SECRET-KEY-PQ-1…` / `age1pq1…`), pack and encrypt a folder into `.zip.age` (hiding all filenames and file sizes), generate and self-test weighted A4 Key PDFs ephemerally, seal updated vaults using your saved `age1pq1…` public key without replacing trustees’ keys, or unlock existing `DMS4` and `DMS3` vaults offline.
- **iOS (`iOS/BatonLock.xcodeproj` — Baton Lock)**: Offline recovery key scanner and vault unlocker—scan printed or on-screen `DMS4` or `DMS3` QR codes with your camera, import Key PDFs/photos or type backup codes, reconstruct the `AGE-SECRET-KEY-PQ-1…` (or legacy `AGE-SECRET-KEY-1…`) decryption key (with optional 2-minute auto-clearing copy), and decrypt & preview `.zip.age` vaults directly on iPhone and iPad. Both platforms share the exact same `BatonCardCore` and `BatonZipCore` Swift libraries.
- **Offline Recovery HTML (`recovery-html/`)**: Complete client-side source and zero-dependency bundler for [`batonkeys-offline-recovery.html`](./recovery-html/README.md)—reproduces the exact SHA-256 file served at `batonkeys.com/recovery` so anyone can audit, rebuild, and verify it locally.

## Download

Download the signed, Apple-notarized Universal `.dmg` (Apple Silicon & Intel, macOS 14+) from [**Releases**](https://github.com/batonkeys/baton-lock/releases/latest).

You can verify the app’s sandbox and zero network entitlements after downloading:

```bash
codesign -d --entitlements - --xml "/Applications/Baton Lock.app"
```

## What Baton Lock does

- **Create Vault (4-step `batonkeys.com` ↔ Baton Lock handoff):** Arrive via one-click `batonlock://setup?data=…` (or drop a `.batonsetup` file) from `batonkeys.com`. Drop any folder onto Baton Lock to pack it into a plain `.zip`, generate a fresh 256-bit post-quantum seed in memory, seal the entire `.zip` into an `age` v1.3 (`mlkem768x25519`) `.zip.age` file (hiding all filenames and sizes), split the raw 32-byte seed into `DMS4` weighted Shamir shares, self-test every allowed quorum and forbidden group, and hold the A4 Key PDFs in an ephemeral non-synced sandbox temp folder. After uploading `.zip.age` on `batonkeys.com`, Baton Lock unlocks each Key PDF one by one to share—then overwrites with zeros and deletes permanently (bypassing Trash and never touching iCloud Drive).
- **Update Vault (no new keys needed):** Arrive via `batonlock://update?data=…` (or drop an update `.batonsetup` file) containing only your non-secret `age1pq1…` (or earlier `age1…`) public key. Confirm the displayed key matches your Vault page on `batonkeys.com`, drop your updated folder, and seal a fresh `.zip.age`—your trustees’ existing Key PDFs continue to unlock the updated vault automatically.
- **Open Vault (Recovery Keys):** Drop a `.zip.age` vault + drop Key PDFs / QR photos (or type `DMS4/…` or `DMS3/…` backup codes) to reconstruct the `AGE-SECRET-KEY-PQ-1…` (or legacy `AGE-SECRET-KEY-1…`) private key in memory, decrypt the `age` STREAM payload with constant memory, and extract the files natively—no extra zip apps required. Or combine keys standalone and reveal the decryption key for use with the standard `age` CLI (`v1.3+` for post-quantum vaults).
- **Zero auto-updater, zero telemetry, zero network:** No Sparkle or background network checks—macOS App Sandbox blocks all network access at the kernel level.
- **Guaranteed Baton Keys & `age` CLI compatibility:** Byte-for-byte compatible with the official [`age` v1.3 specification](https://age-encryption.org/v1) (`mlkem768x25519` and `X25519`) and Baton Keys’ `DMS4` / `DMS3` card format and weighting rule (verified with cross-language JS/Swift test vectors and live `age` CLI interop tests in `Tests/BatonCardCoreTests/`).
- **Standard format, zero lock-in:** Vaults decrypt with Baton Lock (Mac, iPhone and iPad), the open-source offline HTML recovery file (`batonkeys-offline-recovery.html`), `keys.batonkeys.com/combine.html`, or the standard `age -d` CLI (`age v1.3+` for post-quantum vaults) on any operating system—producing a plain `.zip` that macOS Finder and Windows Explorer open natively.

## Verifying Releases & Build Provenance

You can verify every downloaded release or CI build independently:

```bash
# 1. Verify SHA-256 against the published .sha256 file on GitHub Releases
shasum -a 256 -c Baton-Lock-*.dmg.sha256

# 2. Verify Apple Developer ID signature, notarization, and Gatekeeper status
codesign -dv --verbose=4 "/Applications/Baton Lock.app"
spctl -a -vv "/Applications/Baton Lock.app"

# 3. Verify App Sandbox is enabled and ZERO network entitlements exist
codesign -d --entitlements - --xml "/Applications/Baton Lock.app"

# 4. Verify GitHub Actions SLSA build provenance directly on the customer DMG and offline HTML
gh attestation verify Baton-Lock-*.dmg --repo batonkeys/baton-lock
gh attestation verify batonkeys-offline-recovery.html --repo batonkeys/baton-lock
```

Every push to `main` and every release tag (`v*`) installs the official `age` v1.3+ CLI in GitHub Actions, runs all Swift unit, cross-language `DMS4`/`DMS3`, and mandatory bidirectional `age` CLI interoperability tests (`BATON_REQUIRE_AGE_CLI=1`), builds and tests `batonkeys-offline-recovery.html`, builds a Universal (`arm64` + `x86_64`) binary, and signs Sigstore-backed **SLSA Build Provenance attestations** via `actions/attest-build-provenance`. On release tags (`v*`), GitHub Actions builds, Developer ID signs, Apple-notarizes, staples, Gatekeeper-verifies, and directly attests the customer `.dmg` installer and `batonkeys-offline-recovery.html`.

## Trust & Security Model

You don’t have to take our word for it:

1. **Zero network entitlements (kernel-enforced)** — Baton Lock runs inside the macOS **App Sandbox** with only `com.apple.security.files.user-selected.read-write`. Neither `com.apple.security.network.client` nor `com.apple.security.network.server` is present, so macOS itself blocks any network call. Verify any built binary with:
   ```bash
   codesign -d --entitlements - --xml "Baton Lock.app"
   ```
2. **Zero third-party dependencies** — Written in auditable Swift using only Apple system frameworks (`CryptoKit`, `Security`, `PDFKit`, `Vision`, `zlib`, `SwiftUI`).
3. **Authenticated streaming decryption & zip safety** — When unlocking, Baton Lock verifies the `age` v1 HMAC-SHA256 header MAC in constant time, authenticates every 64 KiB ChaCha20-Poly1305 STREAM chunk (rejecting truncation, reordering, or tampering), enforces declared uncompressed-size limits (zip-bomb guard), and rejects zip-slip path traversal (`../`, absolute paths) before writing any output.
4. **Ephemeral secrets** — Raw private key seeds, Shamir shares, and intermediate decrypted `.zip` temp files are zeroed and unlinked immediately after an operation finishes, fails, or is cancelled.
5. **Independent of live servers at recovery time** — Because Baton Lock (Mac, iPhone and iPad) and the offline HTML recovery file run locally without the internet, trustees can recover a vault without trusting `keys.batonkeys.com` at recovery time.

## Cryptographic Specification

- **Container format:** Standard [`age` v1 / v1.3](https://age-encryption.org/v1) (`age-encryption.org/v1`) wrapping a standard plain `.zip` (DEFLATE / Stored with CRC-32 verification).
- **Post-quantum hybrid recipient stanza (default for new vaults):** `mlkem768x25519` (`age1pq1…` Bech32 public key, `AGE-SECRET-KEY-PQ-1…` Bech32 32-byte seed), X-Wing hybrid KEM combining NIST FIPS 203 `ML-KEM-768` + `X25519` via `SHA3-256` (`SHAKE256` seed expansion), and RFC 9180 HPKE Base Mode (`HKDF-SHA-256` + `ChaCha20-Poly1305`) wrapping the 16-byte file key. Security holds as long as *either* `ML-KEM-768` or `X25519` remains unbroken.
- **Legacy recipient stanza (backward-compatible recovery):** `X25519` (`age1…` / `AGE-SECRET-KEY-1…`) remains fully supported for unlocking and updating earlier `DMS3` vaults.
- **Header authentication:** `HMAC-SHA-256` with `HKDF-SHA-256` (`info = "header"`) verified in constant time.
- **Payload encryption:** `age` STREAM (`HKDF-SHA-256` with 16-byte random nonce and `info = "payload"`, `ChaCha20-Poly1305` over 64 KiB chunks with 11-byte big-endian chunk counter and final-chunk flag — 256-bit symmetric key, quantum-resistant against Grover’s algorithm).
- **Key splitting (`DMS4`, with `DMS3` backward compatibility):** Weighted Shamir secret sharing over `GF(256)` (`x^8 + x^4 + x^3 + x + 1`, `0x11b`) splitting the raw 32-byte secret seed (information-theoretically secure against any computer, including quantum computers) across Inner Circle (`T − 2` shares) and Outer Circle (`1` share) trustees, encoded in Crockford Base32 (`DMS4/<SETID>/<T>/<V>/<SHARE>.<SHARE>…/<CHECK>`, where `V` is a 10-char verifier derived from the `age1pq1…` public key and `CHECK` is a 6-char SHA-256 checksum).

## Building from Source

Requires macOS 14+ and Xcode / Swift 6+.

```bash
git clone https://github.com/batonkeys/baton-lock.git
cd baton-lock
./Scripts/build-app.sh
```

This runs all unit tests (`swift test`), compiles a release build, assembles `build/Baton Lock.app`, signs it with the zero-network sandbox entitlements, and verifies the entitlements automatically.

To sign with a Developer ID certificate for notarization:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build-app.sh
```

### Building the iOS App

Open `iOS/BatonLock.xcodeproj` in Xcode (iOS 17+, Swift 6+) or build for the simulator from the command line:

```bash
xcodebuild -project iOS/BatonLock.xcodeproj -scheme BatonLock -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## License

Two licenses apply:

- **Baton Lock apps and everything outside `recovery-html/`:** [PolyForm Shield 1.0.0](./LICENSE). You can read, build, use, change and share the code for any purpose except providing a product that competes with Baton Lock or Baton Keys. This is a source-available license, not an open-source one.
- **Offline recovery page (`recovery-html/`):** [MIT](./recovery-html/LICENSE), so anyone can always open a vault, with or without us.

See [NOTICE](./NOTICE) for the copyright and third-party notices.
