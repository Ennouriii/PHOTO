import Foundation

/// Safe Swift facade over the narrow, batch-oriented Rust C ABI.
///
/// The Swift side retains all `Data` values for the duration of each call.
/// Rust contains no catalog, UI, or platform-integration logic.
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
        let buffers: [photocore_buffer] = chunks.map { chunk in
            chunk.withUnsafeBytes { rawBuffer in
                photocore_buffer(
                    data: rawBuffer.bindMemory(to: UInt8.self).baseAddress,
                    len: chunk.count
                )
            }
        }

        return buffers.withUnsafeBufferPointer { bufferPointer in
            photocore_batch_fnv1a64(bufferPointer.baseAddress, buffers.count)
        }
    }
}
