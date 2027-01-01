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

/// C representation shared with `photocore.h`.
#[repr(C)]
pub struct PhotocoreBuffer {
    pub data: *const u8,
    pub len: usize,
}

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

/// Computes FNV-1a 64 over the concatenation of `count` buffers.
///
/// A null `buffers` pointer is valid only when `count` is zero. Individual
/// null data pointers are treated as empty buffers when their length is
/// zero and make the whole call return zero when paired with a non-zero
/// length, rather than dereferencing invalid memory.
#[no_mangle]
pub extern "C" fn photocore_batch_fnv1a64(buffers: *const PhotocoreBuffer, count: usize) -> u64 {
    if count == 0 {
        return FNV_OFFSET_BASIS;
    }
    if buffers.is_null() {
        return 0;
    }

    // SAFETY: the caller promises that `buffers` points to `count` valid
    // PhotocoreBuffer values for the duration of this call. Each referenced
    // byte slice is validated for null-with-length before it is sliced.
    let buffers = unsafe { slice::from_raw_parts(buffers, count) };
    let mut chunks = Vec::with_capacity(buffers.len());
    for buffer in buffers {
        if buffer.len == 0 {
            chunks.push(&[][..]);
            continue;
        }
        if buffer.data.is_null() {
            return 0;
        }
        // SAFETY: by the caller contract above, `buffer.data` points to
        // `buffer.len` initialized bytes for the duration of the call.
        chunks.push(unsafe { slice::from_raw_parts(buffer.data, buffer.len) });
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
        assert_eq!(photocore_batch_fnv1a64(std::ptr::null(), 0), FNV_OFFSET_BASIS);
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

        let buffers = [
            PhotocoreBuffer {
                data: b"ab".as_ptr(),
                len: 2,
            },
            PhotocoreBuffer {
                data: b"c".as_ptr(),
                len: 1,
            },
        ];
        assert_eq!(
            photocore_batch_fnv1a64(buffers.as_ptr(), buffers.len()),
            0xe71f_a219_0541_574b
        );
    }

    #[test]
    fn null_buffer_with_length_returns_zero() {
        let buffer = PhotocoreBuffer {
            data: std::ptr::null(),
            len: 1,
        };
        assert_eq!(photocore_batch_fnv1a64(&buffer, 1), 0);
    }
}
