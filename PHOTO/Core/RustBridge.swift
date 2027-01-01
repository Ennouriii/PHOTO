import Foundation

/// Safe Swift facade over the narrow, batch-oriented Rust C ABI.
///
/// Chunks are flattened into one contiguous byte array and described by
/// their lengths. The Rust call is made inside nested `withUnsafeBufferPointer`
/// scopes so every pointer handed across the boundary remains valid for the
/// whole call. Rust contains no catalog, UI, or platform-integration logic.
public enum RustBridge {
    public static var abiVersion: UInt32 {
        photocore_abi_version()
    }

    /// Computes the M1 FNV-1a smoke checksum over consecutive chunks.
    ///
    /// The result is intentionally identical to hashing the concatenated
    /// bytes. This is not a cryptographic digest and must not be used as a
    /// production file fingerprint.
    public static func batchChecksum(_ chunks: [Data]) -> UInt64 {
        let bytes: [UInt8] = chunks.flatMap { Array($0) }
        let chunkLengths: [Int] = chunks.map(\.count)

        return bytes.withUnsafeBufferPointer { bytePointer in
            chunkLengths.withUnsafeBufferPointer { lengthPointer in
                photocore_batch_fnv1a64(
                    bytePointer.baseAddress,
                    bytes.count,
                    lengthPointer.baseAddress,
                    chunkLengths.count
                )
            }
        }
    }
}
