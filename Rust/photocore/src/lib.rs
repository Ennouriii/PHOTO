//! PHOTO's deliberately narrow Rust boundary.
//!
//! M1 proves only that Swift can call a small, batch-oriented C ABI in a
//! Rust static library. No production file walking, hashing, SQLite, or UI
//! work belongs here until the benchmark gate in docs/02-architecture-overview.md
//! has been satisfied and recorded.

use std::slice;

pub const ABI_VERSION: u32 = 1;

const FNV_OFFSET_BASIS: u64 = 0xcbf2_9ce4_8422_2325;
const FNV_PRIME: u64 = 0x0000_0100_0000_01b3;

fn fnv1a64<'a>(chunks: impl IntoIterator<Item = &'a [u8]>) -> u64 {
    let mut hash = FNV_OFFSET_BASIS;
    for chunk in chunks {
        for byte in chunk {
            hash ^= u64::from(*byte);
            hash = hash.wrapping_mul(FNV_PRIME);
        }
    }
    hash
}

/// Returns the current C ABI version.
#[no_mangle]
pub extern "C" fn photocore_abi_version() -> u32 {
    ABI_VERSION
}

/// Computes FNV-1a 64 over consecutive chunks of one contiguous buffer.
///
/// `chunk_lengths` describes successive slices of `data`; their sum must not
/// exceed `data_len`. A null `data` pointer is valid only when `data_len`
/// is zero, and a null `chunk_lengths` pointer is valid only when
/// `chunk_count` is zero. Invalid combinations return zero rather than
/// dereferencing invalid memory. Extra trailing bytes beyond the described
/// chunks are ignored.
#[no_mangle]
pub extern "C" fn photocore_batch_fnv1a64(
    data: *const u8,
    data_len: usize,
    chunk_lengths: *const usize,
    chunk_count: usize,
) -> u64 {
    if chunk_count == 0 {
        return FNV_OFFSET_BASIS;
    }
    if data_len == 0 || chunk_lengths.is_null() {
        // Zero-length chunks are valid even with no byte storage, but the
        // length array itself is required whenever chunks are described.
        if data_len == 0 && !chunk_lengths.is_null() {
            // SAFETY: by the caller contract, `chunk_lengths` points to
            // `chunk_count` valid usize values for the duration of the call.
            let lengths = unsafe { slice::from_raw_parts(chunk_lengths, chunk_count) };
            if lengths.iter().all(|&len| len == 0) {
                return FNV_OFFSET_BASIS;
            }
        }
        return 0;
    }
    if data.is_null() {
        return 0;
    }

    // SAFETY: by the caller contract, `data` points to `data_len`
    // initialized bytes and `chunk_lengths` points to `chunk_count` valid
    // usize values for the duration of the call.
    let bytes = unsafe { slice::from_raw_parts(data, data_len) };
    let lengths = unsafe { slice::from_raw_parts(chunk_lengths, chunk_count) };

    let mut offset = 0usize;
    let mut chunks = Vec::with_capacity(lengths.len());
    for &len in lengths {
        let Some(end) = offset.checked_add(len) else {
            return 0;
        };
        if end > bytes.len() {
            return 0;
        }
        chunks.push(&bytes[offset..end]);
        offset = end;
    }

    fnv1a64(chunks)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn abi_version_is_one() {
        assert_eq!(ABI_VERSION, 1);
        assert_eq!(photocore_abi_version(), 1);
    }

    #[test]
    fn empty_input_is_fnv_offset_basis() {
        assert_eq!(fnv1a64([] as [&[u8]; 0]), FNV_OFFSET_BASIS);
        assert_eq!(
            photocore_batch_fnv1a64(std::ptr::null(), 0, std::ptr::null(), 0),
            FNV_OFFSET_BASIS
        );
    }

    #[test]
    fn known_vectors_match() {
        assert_eq!(fnv1a64([b"a".as_slice()]), 0xaf63_dc4c_8601_ec8c);
        assert_eq!(fnv1a64([b"abc".as_slice()]), 0xe71f_a219_0541_574b);
        assert_eq!(fnv1a64([b"foobar".as_slice()]), 0x8594_4171_f739_67e8);
    }

    #[test]
    fn batching_concatenates_without_separators() {
        assert_eq!(
            fnv1a64([b"ab".as_slice(), b"c".as_slice()]),
            fnv1a64([b"abc".as_slice()])
        );

        let lengths = [2usize, 1usize];
        assert_eq!(
            photocore_batch_fnv1a64(b"abc".as_ptr(), 3, lengths.as_ptr(), lengths.len()),
            0xe71f_a219_0541_574b
        );
    }

    #[test]
    fn invalid_inputs_return_zero() {
        let lengths = [1usize];
        assert_eq!(
            photocore_batch_fnv1a64(std::ptr::null(), 1, lengths.as_ptr(), 1),
            0
        );
        assert_eq!(photocore_batch_fnv1a64(b"a".as_ptr(), 1, std::ptr::null(), 1), 0);
        assert_eq!(
            photocore_batch_fnv1a64(b"a".as_ptr(), 1, [2usize].as_ptr(), 1),
            0
        );
    }
}
