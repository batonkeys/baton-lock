import Foundation
import zlib

public enum RawDeflateError: Error, LocalizedError {
    case initFailed(Int32)
    case streamFailed(Int32)
    case truncatedStream

    public var errorDescription: String? {
        switch self {
        case .initFailed, .streamFailed: return "Baton Lock couldn’t pack or unpack the files. Please try again."
        case .truncatedStream: return "This vault file isn’t complete. Download it again, or try another copy."
        }
    }
}

/// Streaming raw DEFLATE compressor (RFC 1951, windowBits = -15) backed by system libz.
public final class RawDeflater {
    private var stream = z_stream()
    private var active = false
    private let outBufSize = 65_536

    public init(level: Int32 = Z_DEFAULT_COMPRESSION) throws {
        let rc = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard rc == Z_OK else { throw RawDeflateError.initFailed(rc) }
        active = true
    }

    deinit {
        if active { deflateEnd(&stream) }
    }

    public func feed(_ input: [UInt8], finish: Bool = false, emit: ([UInt8]) throws -> Void) throws {
        var outBuf = [UInt8](repeating: 0, count: outBufSize)
        let flush = finish ? Z_FINISH : Z_NO_FLUSH

        try input.withUnsafeBufferPointer { inPtr in
            stream.next_in = UnsafeMutablePointer(mutating: inPtr.baseAddress)
            stream.avail_in = uInt(inPtr.count)

            while true {
                let produced: Int = try outBuf.withUnsafeMutableBufferPointer { outPtr in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(outPtr.count)
                    let rc = deflate(&stream, flush)
                    if rc != Z_OK && rc != Z_STREAM_END && rc != Z_BUF_ERROR {
                        throw RawDeflateError.streamFailed(rc)
                    }
                    return outPtr.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    try emit(Array(outBuf[0..<produced]))
                }
                if finish {
                    if stream.avail_out != 0 { break }
                } else {
                    if stream.avail_in == 0 && stream.avail_out != 0 { break }
                }
            }
        }
        if finish && active {
            deflateEnd(&stream)
            active = false
        }
    }
}

/// Streaming raw INFLATE decompressor (RFC 1951, windowBits = -15) backed by system libz.
public final class RawInflater {
    private var stream = z_stream()
    private var active = false
    private var reachedEnd = false
    private let outBufSize = 65_536

    public init() throws {
        let rc = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard rc == Z_OK else { throw RawDeflateError.initFailed(rc) }
        active = true
    }

    deinit {
        if active { inflateEnd(&stream) }
    }

    public func feed(_ input: [UInt8], emit: ([UInt8]) throws -> Void) throws {
        guard !input.isEmpty else { return }
        var outBuf = [UInt8](repeating: 0, count: outBufSize)

        try input.withUnsafeBufferPointer { inPtr in
            stream.next_in = UnsafeMutablePointer(mutating: inPtr.baseAddress)
            stream.avail_in = uInt(inPtr.count)

            while stream.avail_in > 0 && !reachedEnd {
                var rc: Int32 = Z_OK
                let produced: Int = outBuf.withUnsafeMutableBufferPointer { outPtr in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(outPtr.count)
                    rc = inflate(&stream, Z_NO_FLUSH)
                    return outPtr.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    try emit(Array(outBuf[0..<produced]))
                }
                if rc == Z_STREAM_END {
                    reachedEnd = true
                    break
                }
                if rc != Z_OK && rc != Z_BUF_ERROR {
                    throw RawDeflateError.streamFailed(rc)
                }
                if produced == 0 && rc == Z_BUF_ERROR { break }
            }
        }
    }

    public func finish() throws {
        defer {
            if active {
                inflateEnd(&stream)
                active = false
            }
        }
        guard reachedEnd else { throw RawDeflateError.truncatedStream }
    }
}

/// CRC-32 helper (used for AE-1 compatibility on extract).
public enum CRC32 {
    public static func update(_ crc: UInt32, bytes: [UInt8]) -> UInt32 {
        guard !bytes.isEmpty else { return crc }
        return bytes.withUnsafeBufferPointer { ptr in
            UInt32(zlib.crc32(uLong(crc), ptr.baseAddress, uInt(ptr.count)))
        }
    }
}
