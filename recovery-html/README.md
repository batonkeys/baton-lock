# Offline unlocking page (`batonkeys-offline-recovery.html`)

An HTML file you can save and open in a normal browser. With enough keys and a copy of the vault, it opens the vault without the internet. For a vault over 500 MB, use Baton Lock.

This directory has its complete source and a build script without dependencies. The result is **`batonkeys-offline-recovery.html`**, the same file published at [batonkeys.com/recovery](https://batonkeys.com/recovery).

Anyone can reproduce the exact file served on `batonkeys.com` locally using Node.js 22+ with zero npm dependencies:

```bash
cd recovery-html
node scripts/build-combine.js ../build/batonkeys-offline-recovery.html
shasum -a 256 ../build/batonkeys-offline-recovery.html
```

Compare the SHA-256 hash with the one published on [batonkeys.com/recovery](https://batonkeys.com/recovery), or verify the GitHub Actions SLSA build provenance attestation directly:

```bash
gh attestation verify batonkeys-offline-recovery.html --repo batonkeys/baton-lock
```

## Verification Tests

Run the tests (CSP hash pinning, zero external network references, and end-to-end `DMS4` post-quantum `mlkem768x25519` + legacy `DMS3` `X25519` key combination and decryption):

```bash
node --test recovery-html/test-combine.mjs
```

## License

[MIT](./LICENSE). The rest of this repository has a [different license](../README.md#license).

## Security Properties

- **Single self-contained HTML file:** Inlines all CSS and ES modules (including vendored `jsQR` and `shamir-secret-sharing` with their full MIT/Apache license notices).
- **Strict hash-pinned CSP:** Embeds a `<meta http-equiv="Content-Security-Policy">` allowing only the exact SHA-256 hashes of the inlined `<script>` and `<style>` blocks, with `default-src 'none'`, `connect-src 'none'`, and `form-action 'none'`.
- **Works from `file://` forever:** Zero network calls, zero external URLs, zero build-time server dependencies.
