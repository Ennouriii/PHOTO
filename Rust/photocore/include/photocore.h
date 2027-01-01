#ifndef PHOTOCORE_H
#define PHOTOCORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Version of the hand-written Swift/Rust C ABI. Bump only for breaking changes.
uint32_t photocore_abi_version(void);

/// Computes a deterministic FNV-1a 64-bit checksum over consecutive chunks
/// in one contiguous byte buffer.
///
/// `chunk_lengths` describes successive slices of `data`; their sum must not
/// exceed `data_len`. This is a smoke-test/integrity helper for M1, not a
/// cryptographic hash; production checksum choices remain subject to the
/// benchmark and dependency gates in docs/02 and docs/08.
uint64_t photocore_batch_fnv1a64(
    const uint8_t *data,
    size_t data_len,
    const size_t *chunk_lengths,
    size_t chunk_count
);

#ifdef __cplusplus
}
#endif

#endif /* PHOTOCORE_H */
